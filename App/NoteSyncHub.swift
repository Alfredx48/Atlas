import SwiftUI
import Security
import LocalAuthentication

// Notebook keys stay in this phone's Keychain. They are never synced or backed up.
enum NoteVault {
    static func item(_ account:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"Atlas.Notes",kSecAttrAccount as String:account]
    }
    static func read(_ account:String) throws -> Data? {
        var query=item(account)
        query[kSecReturnData as String]=true
        var value:CFTypeRef?
        let result=SecItemCopyMatching(query as CFDictionary,&value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess,let data=value as? Data else { throw NoteSyncProblem.later("Unlock this iPhone to use the notebook key.") }
        return data
    }
    static func save(_ data:Data,_ account:String) throws {
        let values=[kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String:Any]
        var result=SecItemUpdate(item(account) as CFDictionary,values as CFDictionary)
        if result == errSecItemNotFound { result=SecItemAdd(item(account).merging(values) { $1 } as CFDictionary,nil) }
        guard result == errSecSuccess,try read(account) == data else { throw NoteSyncProblem.later("The Keychain couldn’t save the notebook key.") }
    }
    static func delete(_ account:String) throws {
        let result=SecItemDelete(item(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw NoteSyncProblem.later("The Keychain couldn’t remove the notebook key.") }
    }
}

@MainActor final class NoteSyncHub: ObservableObject {
    static let shared=NoteSyncHub()
    @Published private(set) var on=NoteSync.active(MemoShelf.syncFolder)
    @Published private(set) var busy=false
    @Published private(set) var message=""
    @Published private(set) var problems=[String:String]()
    @Published private(set) var conflicts=[NoteConflict]()
    @Published private(set) var others=[String:[NotePayload.Copy]]()
    @Published private(set) var last:Date?
    @Published private(set) var revision=0
    @Published private(set) var status:NoteSyncReply?
    private let engine:NoteSync
    private var loop,edit:Task<Void,Never>?
    private var again=false
    private var wait=15.0
    private static var route=HomeRoute()

    private init() {
        engine=NoteSync(folder:MemoShelf.syncFolder,shelf:MemoShelf.shared,device:UIDevice.current.name,send:Self.send)
    }

    private static func send(_ request:NoteSyncRequest) async throws -> NoteSyncReply {
        guard let host=DesktopClient.coreHost,let key=DesktopClient.savedKey(for:host) else { throw NoteSyncProblem.later("Pair Atlas Core to sync notes.") }
        let state=try await DesktopClient.send(.init(action:"notesSync",notes:request),host:host,key:key,allowFallback:false,route:route)
        guard state.isCore,let reply=state.notes else { throw NoteSyncProblem.unsupported }
        return reply
    }
    // One question outside the engine, such as status before joining.
    @discardableResult private func ask(_ request:NoteSyncRequest) async throws -> NoteSyncReply {
        let reply:NoteSyncReply
        if !busy { Self.route=HomeRoute() }
        do { reply=try await Self.send(request) }
        catch let problem as NoteSyncProblem { throw problem }
        catch { throw NoteSyncProblem.later("Atlas Core did not reply. Try again soon.") }
        guard reply.ok else { throw NoteSyncProblem.refused(reply.error ?? "unavailable",reply.message) }
        return reply
    }
    private static func text(_ error:Error) -> String {
        (error as? NoteSyncProblem)?.errorDescription ?? "Notes couldn’t be read or saved. Unlock the phone, check storage and retry."
    }
    private func keys() throws -> NoteKeys {
        guard let secret=try NoteVault.read("notebook") else { throw NoteSyncProblem.refused("key","Enter the notebook key again to keep syncing.") }
        return try NoteKeys(secret:secret)
    }

    // Keys of notebooks that were reset, newest last. They open Core's old copy, not this notebook.
    nonisolated private static func retired() throws -> [RetiredKey] {
        guard let data=try NoteVault.read("retired") else { return [] }
        return RetiredKey.current(try JSONDecoder().decode([RetiredKey].self,from:data))
    }
    // Call before the saved key is replaced or deleted.
    nonisolated private static func retire(replacing next:Data?=nil) throws {
        guard let secret=try NoteVault.read("notebook"),secret != next else { return }
        try NoteVault.save(JSONEncoder().encode(RetiredKey.adding(secret,to:retired())),"retired")
    }
    var oldKeys:[RetiredKey] {
        let now=try? NoteVault.read("notebook")
        // After a reset elsewhere, the saved key is the old one.
        let stale=status.map { status in !on && status.notebook != now.flatMap { try? NoteKeys(secret:$0).notebook } } ?? false
        return ((try? Self.retired()) ?? []).filter { stale || $0.secret != now }
    }

    // MARK: When to sync

    func active(_ now:Bool) {
        loop?.cancel()
        loop=nil
        guard now else { return }
        loop=Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await sync()
                do { try await Task.sleep(for:.seconds(message.isEmpty ? 240 : wait)) } catch { return }
            }
        }
    }
    // Waits until typing settles.
    func changed() {
        guard on else { return }
        edit?.cancel()
        edit=Task { [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            // More typing restarts this wait, not a sync already under way.
            Task { await self?.sync() }
        }
    }
    func sync() async {
        guard on else { return }
        guard !busy else { again=true;return }
        busy=true
        defer { busy=false }
        repeat {
            again=false
            Self.route=HomeRoute()
            do {
                problems=try await engine.sync(keys())
                message="";last=Date();wait=15
            }
            catch is CancellationError { break }
            catch NoteSyncProblem.off(let reason) {
                do {
                    // Another device may have reset the notebook, so this key could be the last copy.
                    try? Self.retire()
                    try await engine.stop()
                    on=false;status=nil;problems=[:]
                    message=reason+" Sync is off. Every note is still on this iPhone."
                } catch { message=Self.text(error) }
            }
            catch { message=Self.text(error);wait=min(wait*2,240) }
            await refresh()
        } while again && message.isEmpty && !Task.isCancelled
    }
    private func refresh() async {
        conflicts=(try? await engine.conflicts()) ?? conflicts
        others=(try? await engine.others()) ?? others
        revision += 1
    }

    // MARK: Setup

    // Says what this Core has, so the screen can ask for the right thing.
    func check() async {
        do { status=try await ask(.init(op:"status"));if !on { message="" } }
        catch { status=nil;message=Self.text(error) }
    }
    var hasKey:Bool {
        guard let secret=try? NoteVault.read("notebook"),let keys=try? NoteKeys(secret:secret) else { return false }
        return status?.notebook == nil || keys.notebook == status?.notebook
    }
    func turnOn(_ typed:String) async -> Bool {
        guard !busy else { return false }
        busy=true
        defer { busy=false }
        Self.route=HomeRoute()
        do {
            let now=try await ask(.init(op:"status"))
            status=now
            let next:NoteKeys
            if let notebook=now.notebook {
                if !typed.isEmpty { next=try NoteKeys(text:typed) }
                else if let secret=try NoteVault.read("notebook") { next=try NoteKeys(secret:secret) }
                else { throw NoteSyncProblem.key }
                guard next.notebook == notebook else { throw NoteSyncProblem.refused("proof","That key is for a different notebook.") }
            } else {
                guard typed.isEmpty else { throw NoteSyncProblem.refused("missing","Atlas Core has no notebook yet. Leave the key empty to create one.") }
                guard now.role == "admin" else { throw NoteSyncProblem.forbidden }
                // Always a new key. An older one may have been reset because it leaked.
                next=try NoteKeys(secret:NoteCode.random(32))
            }
            if on {
                // Only the key was missing here.
                guard try await engine.notebook == next.notebook else { throw NoteSyncProblem.key }
                try Self.retire(replacing:next.secret)
                try NoteVault.save(next.secret,"notebook")
            } else {
                try await engine.start(next,create:now.notebook == nil) {
                    try Self.backup()
                    try Self.retire(replacing:next.secret)
                    try NoteVault.save(next.secret,"notebook")
                }
                on=true
            }
            message=""
        } catch { message=Self.text(error);return false }
        Task { await sync() }
        return true
    }
    func turnOff() async {
        do {
            let notebook=try await engine.notebook
            try await engine.stop()
            on=false;problems=[:];message=""
            await refresh()
            guard let notebook else { return }
            do { status=try await ask(.init(op:"leave",notebook:notebook)) }
            catch { message="Sync is off here. Atlas Core didn’t hear it, so another device may still list this iPhone." }
        } catch { message=Self.text(error) }
    }
    func forget(_ device:String) async {
        do { status=try await ask(.init(op:"forget",notebook:engine.notebook,device:device));message="" }
        catch { message=Self.text(error) }
    }
    func reset() async {
        do {
            // Saved first, so an interruption can't lose the only copy.
            try Self.retire()
            let next=try await ask(.init(op:"reset",confirm:"reset"))
            try await engine.stop()
            on=false;status=next;problems=[:]
            try NoteVault.delete("notebook")
            message="Notebook reset. Turn sync on to start with a new key."
            await refresh()
        } catch { message=Self.text(error) }
    }
    // The key appears only after Face ID or the passcode, when the phone has one.
    func reveal(_ old:RetiredKey?=nil) async -> String? {
        let context=LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) {
            guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Show the notebook key")) == true else { return nil }
        }
        do { return try old.map { try NoteKeys(secret:$0.secret).text } ?? keys().text } catch { message=Self.text(error);return nil }
    }

    // MARK: Choices and recovery

    func resolve(_ conflict:NoteConflict,text:String,delete:Bool=false,separate:Bool=false) async -> String? {
        do {
            try await engine.resolve(conflict,text:text,delete:delete,separate:separate,keys())
            await refresh()
            Task { await sync() }
            return nil
        } catch NoteSyncProblem.tooLong { return "Together these versions are too long. Keep them as separate notes instead." }
        catch { await refresh();return Self.text(error) }
    }
    func replaced() async throws -> [NoteVersion]? {
        while busy { try await Task.sleep(for:.milliseconds(300)) }
        busy=true
        defer { busy=false }
        Self.route=HomeRoute()
        return try await engine.replaced(keys())
    }

    nonisolated private static func backup() throws {
        let key=try NoteVault.read("backup") ?? NoteCode.random(32)
        try NoteVault.save(key,"backup")
        _=try NoteBackup.make(MemoShelf.shared.files(),in:MemoShelf.backupFolder,key:key) {
            guard let saved=try NoteVault.read("backup") else { throw NoteSyncProblem.damaged }
            return saved
        }
    }
    var backups:[URL] {
        ((try? FileManager.default.contentsOfDirectory(at:MemoShelf.backupFolder,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "atlasnotes" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func restore(_ backup:URL) -> String {
        do {
            guard let key=try NoteVault.read("backup") else { return "This iPhone no longer has the key for this backup." }
            let count=try MemoShelf.shared.restore(NoteBackup.open(backup,key:key))
            revision += 1
            changed()
            return count == 0 ? "Every note in this backup is already here." : count == 1 ? "Added one missing note." : "Added \(count) missing notes."
        } catch { return "This backup couldn’t be opened. Your notes are unchanged." }
    }
}
