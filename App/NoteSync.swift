import Foundation
import CryptoKit

// Encrypted text notes between this iPhone and the owner's other devices.
// Atlas Core relays ciphertext. Chats and recordings never enter this file.

struct NoteSyncRequest: Encodable {
    var op:String
    var notebook,proof:String?
    var create,backup:Bool?
    var device,confirm,epoch:String?
    var after:After?
    var note,version:String?
    var offset:Int?
    var head:NoteHead?
    var index:Int?
    var data:String?
    // A place in the list, or the last note id when asking for replaced deletions.
    enum After: Encodable {
        case change(Int),note(String)
        func encode(to encoder:Encoder) throws {
            var value=encoder.singleValueContainer()
            switch self {
            case .change(let number): try value.encode(number)
            case .note(let id): try value.encode(id)
            }
        }
    }
}

struct NoteSyncReply: Decodable {
    struct Device:Decodable, Identifiable { let id,seen:String; let behind:Int }
    struct Item:Decodable { let note:String; var heads,versions:[NoteHead]? }
    let ok:Bool
    let error:String?
    let message:String
    var role,notebook,member,epoch:String?
    var joined:Bool?
    var seq,used,limit,count:Int?
    var devices:[Device]?
    var items:[Item]?
    var cursor:Int?
    var after:String?
    var more:Bool?
    var offset,size:Int?
    var data:String?
    var next:Int?
    var done:Bool?
    var item:Item?
}

struct NoteHead: Codable, Equatable {
    var version,author,kind:String
    var vector:[String:Int]
    var size:Int
    var hash,seal:String
    // Added by Core to replies. Requests must leave these out.
    var received,eraseAfter:String?
    var erased:Bool?

    var isDelete:Bool { kind == "delete" }
    var isErased:Bool { erased == true }
    var wire:NoteHead {
        var copy=self
        copy.received=nil;copy.eraseAfter=nil;copy.erased=nil
        return copy
    }
    var valid:Bool {
        NoteCode.hex(version,32) && NoteCode.hex(author,16) && ["edit","delete"].contains(kind) &&
        (1...64).contains(vector.count) && vector.allSatisfy { NoteCode.hex($0.key,16) && (1...2147483647).contains($0.value) } &&
        vector[author] != nil && (29...NoteCode.sealed).contains(size) && NoteCode.hex(hash,64) && NoteCode.hex(seal,64)
    }
}

struct NotePayload: Codable, Equatable {
    struct Copy: Codable, Equatable {
        var text:String
        var updated:Int
        var from:String
    }
    var text:String
    var updated:Int
    var from:String
    var others:[Copy] = []
}

enum NoteSyncProblem: LocalizedError, Equatable {
    case later(String), off(String), refused(String,String), unverified, damaged, changed, tooLong, crowded, key, forbidden, unsupported
    var errorDescription:String? {
        switch self {
        case .later(let text), .off(let text), .refused(_,let text): return text
        case .unverified: return "A note from Atlas Core could not be verified. Nothing on this iPhone changed."
        case .damaged: return "Sync records can’t be read. Unlock the phone and retry."
        case .changed: return "This note just changed. Review it again."
        case .tooLong: return "This note is too long to sync. It stays on this iPhone."
        case .crowded: return "This note was edited on too many devices to sync. Copy its text into a new note."
        case .key: return "Check the notebook key."
        case .forbidden: return "Create the notebook from a device with its own admin key. See Atlas Watch in More."
        case .unsupported: return "Update Atlas Core to sync notes."
        }
    }
}

enum NoteCode {
    static let chunk=2560, sealed=262144
    static let salt="atlas-notes-v1"

    static func hex(_ value:String,_ count:Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func text<T:Sequence>(_ bytes:T) -> String where T.Element == UInt8 {
        bytes.map { let digits=String($0,radix:16);return digits.count == 1 ? "0"+digits : digits }.joined()
    }
    static func bytes(_ value:String) -> Data? {
        guard value.utf8.count%2 == 0,hex(value,value.utf8.count) else { return nil }
        let digits=Array(value.utf8).map { $0 < 58 ? $0-48 : $0-87 }
        return Data(stride(from:0,to:digits.count,by:2).map { digits[$0]*16+digits[$0+1] })
    }
    static func random(_ count:Int) -> Data {
        var system=SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in:.min ... .max,using:&system) })
    }
    static func id(_ count:Int) -> String { text(random(count)) }
    static func encode(_ data:Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func decode(_ value:String) -> Data? {
        let plain=value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        return Data(base64Encoded:plain+String(repeating:"=",count:(4-plain.utf8.count%4)%4))
    }
    // Swift treats differently composed accents as equal. Other devices may not.
    static func same(_ a:String?,_ b:String?) -> Bool {
        guard let a,let b else { return a == nil && b == nil }
        return a.utf8.elementsEqual(b.utf8)
    }
    static func note(_ id:UUID) -> String { id.uuidString.lowercased().replacingOccurrences(of:"-",with:"") }
    static func uuid(_ note:String) -> UUID? {
        guard hex(note,32) else { return nil }
        var parts=[Substring](),rest=Substring(note)
        for count in [8,4,4,4,12] { parts.append(rest.prefix(count));rest=rest.dropFirst(count) }
        return UUID(uuidString:parts.joined(separator:"-"))
    }

    enum Order { case equal,after,before,concurrent }
    static func compare(_ a:[String:Int],_ b:[String:Int]) -> Order {
        var more=false,less=false
        for id in Set(a.keys).union(b.keys) {
            let x=a[id] ?? 0,y=b[id] ?? 0
            if x > y { more=true }
            if x < y { less=true }
        }
        return more ? (less ? .concurrent : .after) : (less ? .before : .equal)
    }
}

struct NoteKeys {
    let secret:Data
    let notebook,proof:String
    private let encryption,sealing:SymmetricKey

    init(secret:Data) throws {
        guard secret.count == 32 else { throw NoteSyncProblem.key }
        self.secret=secret
        func part(_ info:String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:secret),salt:Data(NoteCode.salt.utf8),info:Data(info.utf8),outputByteCount:32)
        }
        notebook=NoteCode.text(part("notebook").withUnsafeBytes { Array($0.prefix(16)) })
        proof=NoteCode.text(part("proof").withUnsafeBytes { Array($0) })
        encryption=part("encryption")
        sealing=part("seal")
    }

    private static func checksum(_ secret:Data) -> String {
        NoteCode.text(SHA256.hash(data:Data((NoteCode.salt+" key").utf8)+secret).prefix(4))
    }
    var text:String {
        let digits=Array((NoteCode.text(secret)+Self.checksum(secret)).uppercased())
        return stride(from:0,to:digits.count,by:8).map { String(digits[$0..<min($0+8,digits.count)]) }.joined(separator:"-")
    }
    init(text:String) throws {
        let digits=text.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        guard NoteCode.hex(digits,72),let secret=NoteCode.bytes(String(digits.prefix(64))),
              Self.checksum(secret) == digits.suffix(8) else { throw NoteSyncProblem.key }
        try self.init(secret:secret)
    }

    func binding(_ note:String,_ head:NoteHead) -> String {
        [NoteCode.salt,notebook,note,head.version,head.author,head.kind,
         head.vector.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator:",")].joined(separator:"\n")
    }
    private func signed(_ note:String,_ head:NoteHead) -> Data { Data((binding(note,head)+"\n\(head.size)\n"+head.hash).utf8) }

    static func plaintext(_ payload:NotePayload) throws -> Data {
        var body=try JSONEncoder().encode(payload)
        body.append(Data(repeating:32,count:(512-body.count%512)%512))
        return body
    }
    func seal(_ note:String,version:String,author:String,kind:String,vector:[String:Int],plaintext:Data,nonce:Data=NoteCode.random(12)) throws -> (NoteHead,Data) {
        guard plaintext.count+28 <= NoteCode.sealed else { throw NoteSyncProblem.tooLong }
        var head=NoteHead(version:version,author:author,kind:kind,vector:vector,size:plaintext.count+28,hash:"",seal:"")
        let box=try AES.GCM.seal(plaintext,using:encryption,nonce:AES.GCM.Nonce(data:nonce),authenticating:Data(binding(note,head).utf8))
        guard let data=box.combined else { throw NoteSyncProblem.unverified }
        head.hash=NoteCode.text(SHA256.hash(data:data))
        head.seal=NoteCode.text(HMAC<SHA256>.authenticationCode(for:signed(note,head),using:sealing))
        return (head,data)
    }
    // Check before trusting any head, including one whose content was erased.
    func verify(_ note:String,_ head:NoteHead) -> Bool {
        guard NoteCode.hex(note,32),head.valid,!head.isErased || head.isDelete,let seal=NoteCode.bytes(head.seal) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(seal,authenticating:signed(note,head),using:sealing)
    }
    func open(_ note:String,_ head:NoteHead,_ data:Data) throws -> NotePayload {
        guard verify(note,head),data.count == head.size,NoteCode.text(SHA256.hash(data:data)) == head.hash,
              let plain=try? AES.GCM.open(AES.GCM.SealedBox(combined:data),using:encryption,authenticating:Data(binding(note,head).utf8)),
              let payload=try? JSONDecoder().decode(NotePayload.self,from:plain),payload.updated >= 0 else { throw NoteSyncProblem.unverified }
        return payload
    }
}

// A separate encrypted copy made before the first sync. Kept until the owner deletes it.
enum NoteBackup {
    private static let label=Data("atlas-notes-backup-v1".utf8)
    static func make(_ files:[String:Data],in folder:URL,key:Data,saved:() throws -> Data) throws -> URL {
        try NoteSync.prepare(folder)
        let box=try AES.GCM.seal(JSONEncoder().encode(files),using:SymmetricKey(data:key),authenticating:label)
        guard let data=box.combined else { throw NoteSyncProblem.damaged }
        let url=folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(NoteCode.id(4)).atlasnotes")
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        do { guard try open(url,key:saved()) == files else { throw NoteSyncProblem.damaged } }
        catch { try? FileManager.default.removeItem(at:url);throw error }
        return url
    }
    static func open(_ url:URL,key:Data) throws -> [String:Data] {
        let plain=try AES.GCM.open(AES.GCM.SealedBox(combined:Data(contentsOf:url)),using:SymmetricKey(data:key),authenticating:label)
        return try JSONDecoder().decode([String:Data].self,from:plain)
    }
}

enum ShelfNote {
    case text(String,updated:Int,local:Bool)
    case missing
    case unreadable
}
// The notes people see. Writes succeed only if the note still holds what sync last saw
// and nobody has it open.
protocol NoteShelf {
    func ids() throws -> [String]
    func note(_ id:String) throws -> ShelfNote
    func archived(_ id:String) throws -> String?
    func write(_ id:String,text:String,updated:Int,expected:String?) throws -> Bool
    func remove(_ id:String,expected:String) throws -> Bool
    // The newest text of every note in Recently Deleted.
    func trashed() throws -> [String:String]
    // Each deleted copy lasts 30 days from its own date here, whatever Core has erased.
    // The newest copy of a note in `keeping` stays longer.
    func expire(keeping:Set<String>) throws
    func add(_ text:String) throws
    // Straight to Recently Deleted, unless this phone already has the text.
    func discard(_ texts:[String]) throws
}

// The key of a notebook that was reset. Core keeps that notebook's ciphertext for 30 days.
struct RetiredKey: Codable, Equatable {
    let secret:Data
    let until:Date
    static func current(_ list:[RetiredKey],now:Date=Date()) -> [RetiredKey] { list.filter { $0.until > now } }
    static func adding(_ secret:Data,to list:[RetiredKey],now:Date=Date()) -> [RetiredKey] {
        current(list,now:now).filter { $0.secret != secret }+[RetiredKey(secret:secret,until:now.addingTimeInterval(30*86400))]
    }
}

struct NoteVersion: Codable {
    var head:NoteHead
    var payload:NotePayload?
    var data:Data?          // Exact sealed bytes, only until Core has them.
}

struct NoteRecord: Codable {
    var heads=[NoteVersion]()
    var outgoing=[NoteVersion]()
    var shown:String?       // What sync last saw in the note. Anything else is an edit.
    var base=[NoteHead]()   // The versions that text includes.
    var used=[String:Int]() // Highest count per author made here.
    var retired=false       // Core no longer lists it. Move it to Recently Deleted for review.
    var gone:String?        // The deleted text sync has dealt with. Another one was deleted since.

    var tops:[NoteVersion] {
        let all=heads+outgoing
        return all.filter { x in !all.contains { NoteCode.compare(x.head.vector,$0.head.vector) == .before } }
    }
}

struct NoteConflict: Identifiable {
    let id:String
    let versions:[NoteVersion]
    var edits:[NoteVersion] {
        var result=[NoteVersion]()
        for item in versions where !item.head.isDelete {
            if !result.contains(where:{ NoteCode.same($0.payload?.text,item.payload?.text) }) { result.append(item) }
        }
        return result
    }
    var deleted:Bool { versions.contains { $0.head.isDelete } }
}

actor NoteSync {
    typealias Send=@Sendable (NoteSyncRequest) async throws -> NoteSyncReply
    struct State: Codable {
        struct Check: Codable { var lost:Bool; var seen=Set<String>() }
        var notebook,member,epoch,author:String
        var cursor=0
        var check:Check?
    }
    private let folder:URL
    private let shelf:any NoteShelf
    private let send:Send
    private let device:String
    private var state:State?
    private var records=[String:NoteRecord]()
    private var loaded=false
    private var session=0
    private var running=false

    init(folder:URL,shelf:any NoteShelf,device:String,send:@escaping Send) {
        self.folder=folder;self.shelf=shelf;self.send=send
        var name=device
        while name.utf16.count > 40 { name.removeLast() }
        self.device=name
    }

    // MARK: Files

    static func prepare(_ folder:URL) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        #if os(iOS)
        // An older copy restored from a phone backup would confuse sync. Joining again is safe.
        var url=folder
        var values=URLResourceValues()
        values.isExcludedFromBackup=true
        try url.setResourceValues(values)
        #endif
    }
    static func active(_ folder:URL) -> Bool { FileManager.default.fileExists(atPath:folder.appendingPathComponent("state.json").path) }
    static func holds(_ note:String,in folder:URL) -> Bool {
        active(folder) && FileManager.default.fileExists(atPath:folder.appendingPathComponent("notes/"+note+".json").path)
    }
    private var stateFile:URL { folder.appendingPathComponent("state.json") }
    private var notes:URL { folder.appendingPathComponent("notes") }

    private func save(_ next:State) throws {
        try JSONEncoder().encode(next).write(to:stateFile,options:[.atomic,.completeFileProtection])
        state=next
    }
    private func save(_ id:String,_ record:NoteRecord) throws {
        try JSONEncoder().encode(record).write(to:notes.appendingPathComponent(id+".json"),options:[.atomic,.completeFileProtection])
        records[id]=record
    }
    private func load() throws {
        guard !loaded else { return }
        guard Self.active(folder) else { loaded=true;return }
        let manager=FileManager.default
        var next=try JSONDecoder().decode(State.self,from:Data(contentsOf:stateFile))
        let (all,damaged)=try readRecords()
        if !damaged.isEmpty {
            // List everything again. Text in the note itself becomes a version beside Core's.
            next.cursor=0
            try save(next)
            for url in damaged { try manager.removeItem(at:url) }
        }
        records=all;state=next;loaded=true
    }

    private func readRecords() throws -> ([String:NoteRecord],[URL]) {
        var all=[String:NoteRecord](),damaged=[URL]()
        guard FileManager.default.fileExists(atPath:notes.path) else { return (all,damaged) }
        for url in try FileManager.default.contentsOfDirectory(at:notes,includingPropertiesForKeys:nil) where url.pathExtension == "json" {
            let data=try Data(contentsOf:url) // A locked phone throws here, which is not damage.
            if let record=try? JSONDecoder().decode(NoteRecord.self,from:data) { all[url.deletingPathExtension().lastPathComponent]=record }
            else { damaged.append(url) }
        }
        return (all,damaged)
    }

    // MARK: Requests

    private func call(_ request:NoteSyncRequest) async throws -> NoteSyncReply {
        let current=session
        let reply:NoteSyncReply
        do { reply=try await send(request) }
        catch let problem as NoteSyncProblem { throw problem }
        catch is CancellationError { throw CancellationError() }
        catch { throw NoteSyncProblem.later("Atlas Core did not reply. Notes will sync later.") }
        try Task.checkCancellation()
        guard current == session else { throw CancellationError() }
        guard !reply.ok else { return reply }
        let code=reply.error ?? "unavailable"
        switch code {
        case "busy","unavailable","storage": throw NoteSyncProblem.later(reply.message)
        case "notebook","notJoined": throw NoteSyncProblem.off(reply.message)
        default: throw NoteSyncProblem.refused(code,reply.message)
        }
    }

    // MARK: Turning on and off

    var on:Bool { get throws { try load();return state != nil } }
    var notebook:String? { get throws { try load();return state?.notebook } }

    func start(_ keys:NoteKeys,create:Bool,backup:@Sendable () throws -> Void) async throws {
        try load()
        guard state == nil,!running else { throw NoteSyncProblem.changed }
        running=true
        defer { running=false }
        try backup()
        let reply=try await call(.init(op:"join",notebook:keys.notebook,proof:keys.proof,create:create,backup:true))
        guard reply.joined == true,reply.notebook == keys.notebook,let member=reply.member,let epoch=reply.epoch else { throw NoteSyncProblem.unsupported }
        if FileManager.default.fileExists(atPath:notes.path) { try FileManager.default.removeItem(at:notes) }
        try Self.prepare(folder)
        try FileManager.default.createDirectory(at:notes,withIntermediateDirectories:true)
        records=[:]
        try save(State(notebook:keys.notebook,member:member,epoch:epoch,author:NoteCode.id(8)))
    }

    // Sync ends here. Versions that are only in the sync records become ordinary notes first.
    func stop() throws {
        // A damaged state file can't hold anyone in. A locked phone can wait.
        do { try load() } catch is DecodingError { records=try readRecords().0;loaded=true }
        var buried=[String]()
        for id in records.keys.sorted() {
            _=try settle(id,keys:nil)
            guard let record=records[id] else { continue }
            for top in record.tops where !top.head.isDelete && !record.base.contains(where:{ $0.version == top.head.version }) {
                if let text=top.payload?.text,!NoteCode.same(text,record.shown) { try shelf.add(text) }
            }
            // Texts nobody picked may exist only here. Those of a deleted note stay deleted.
            for top in record.tops {
                guard let payload=top.payload else { continue }
                let others=payload.others.map(\.text)
                if top.head.isDelete { buried += [payload.text]+others } else { for text in others { try shelf.add(text) } }
            }
        }
        try shelf.discard(buried)
        if Self.active(folder) { try FileManager.default.removeItem(at:stateFile) }
        session += 1
        state=nil;records=[:]
        try? FileManager.default.removeItem(at:notes)
    }

    // MARK: Sync

    // Always pull, then push. Returns notes that need attention.
    func sync(_ keys:NoteKeys) async throws -> [String:String] {
        try load()
        guard !running,let state else { return [:] }
        guard state.notebook == keys.notebook else { throw NoteSyncProblem.key }
        running=true
        defer { running=false }
        try await pull(keys)
        for (id,text) in try shelf.trashed() { try bury(id,text,keys) }
        var problems=[String:String](),again=false,full=false
        for id in Set(try shelf.ids()).union(records.keys).sorted() {
            if full && records[id]?.heads.isEmpty != false { continue }
            do {
                // Someone still typing can't hold up the other notes.
                var turn=0
                while try settle(id,keys:turn < 2 ? keys : nil),let next=records[id]?.outgoing.first {
                    if try await !upload(id,next,keys) { again=true }
                    turn += 1
                }
            }
            catch let problem as NoteSyncProblem where problem == .tooLong || problem == .crowded { problems[id]=problem.errorDescription }
            catch NoteSyncProblem.refused(let code,let message) where ["heads","retained","limit","invalid"].contains(code) {
                problems[id]=message
                if code == "limit" { full=true }
            }
        }
        if again {
            try await pull(keys)
            for id in records.keys.sorted() { _=try settle(id,keys:nil) }
        }
        try shelf.expire(keeping:waiting())
        return problems
    }

    // Deleted notes whose deletion Core doesn't have yet, or still keeps.
    private func waiting() throws -> Set<String> {
        let live=Set(try shelf.ids())
        return Set(records.filter { id,record in
            !live.contains(id) && (record.shown != nil || !record.tops.allSatisfy(\.head.isErased))
        }.keys)
    }

    // A note restored, edited and deleted again between syncs never showed up as a change.
    // Its newest text gets a deletion of its own, with its own 30 days.
    private func bury(_ id:String,_ text:String,_ keys:NoteKeys) throws {
        guard var record=records[id],record.shown == nil,let gone=record.gone,!NoteCode.same(text,gone),
              record.outgoing.isEmpty,!record.tops.isEmpty,record.tops.allSatisfy(\.head.isDelete),
              case .missing=try shelf.note(id) else { return }
        let known=record.tops.compactMap(\.payload)
        do {
            let updated=Int(Date().timeIntervalSince1970*1000)
            record.base=[try seal(id,kind:"delete",payload:NotePayload(text:text,updated:updated,from:device,others:Self.leftovers(known,without:text)),
                                  base:record.tops.map(\.head),in:&record,keys)]
        }
        catch let problem as NoteSyncProblem where problem == .tooLong || problem == .crowded {} // It stays in Recently Deleted here.
        record.gone=text
        try save(id,record)
    }

    private func pull(_ keys:NoteKeys) async throws {
        var tries=0
        func retry() throws {
            tries += 1
            if tries > 4 { throw NoteSyncProblem.later("Notes are changing on another device. Sync will try again.") }
        }
        while var now=state {
            let reply:NoteSyncReply
            do { reply=try await call(.init(op:"list",notebook:now.notebook,epoch:now.epoch,after:.change(now.cursor))) }
            catch NoteSyncProblem.refused("resync",_) { try retry();try await recheck();continue }
            catch NoteSyncProblem.refused("missing",let message) { throw NoteSyncProblem.off(message) }
            guard let items=reply.items,let cursor=reply.cursor,let more=reply.more,cursor >= now.cursor,!more || cursor > now.cursor else { throw NoteSyncProblem.unsupported }
            // Verify the whole page before changing anything.
            var page=[(String,[NoteVersion])]()
            do { for item in items { page.append((item.note,try await fetch(item,keys))) } }
            catch NoteSyncProblem.refused("missing",_) { try retry();continue }
            for (id,heads) in page { try store(id,heads,keys) }
            guard let latest=state else { throw CancellationError() }
            now=latest
            now.check?.seen.formUnion(page.map(\.0))
            now.cursor=cursor
            try save(now)
            if !more { break }
        }
        guard var now=state,let check=now.check else { return }
        for (id,record) in records where !record.heads.isEmpty && !check.seen.contains(id) {
            var next=record
            next.heads=[]
            if check.lost { for old in record.heads { try resend(id,old,in:&next,keys) } }
            else { next.retired=true }
            try save(id,next)
        }
        now.check=nil
        try save(now)
    }

    private func recheck() async throws {
        let reply=try await call(.init(op:"status"))
        guard var now=state else { throw CancellationError() }
        guard reply.notebook == now.notebook,reply.joined == true,let member=reply.member,let epoch=reply.epoch else {
            throw NoteSyncProblem.off(reply.notebook == nil || reply.notebook == now.notebook ? "This iPhone is no longer joined to notes sync. Your notes are unchanged." : "Atlas Core has a different notebook. Your notes are unchanged.")
        }
        now.check=State.Check(lost:member == now.member && (epoch != now.epoch || now.check?.lost == true))
        now.member=member;now.epoch=epoch;now.cursor=0
        try save(now)
    }

    private func fetch(_ item:NoteSyncReply.Item,_ keys:NoteKeys) async throws -> [NoteVersion] {
        guard let heads=item.heads,NoteCode.hex(item.note,32),(1...8).contains(heads.count),Set(heads.map(\.version)).count == heads.count else { throw NoteSyncProblem.unverified }
        var result=[NoteVersion]()
        for head in heads {
            guard keys.verify(item.note,head) else { throw NoteSyncProblem.unverified }
            if head.isErased { result.append(NoteVersion(head:head));continue }
            let mine=records[item.note]
            if let known=((mine?.heads ?? [])+(mine?.outgoing ?? [])).first(where:{ $0.head.wire == head.wire }),let payload=known.payload {
                result.append(NoteVersion(head:head,payload:payload))
                continue
            }
            result.append(NoteVersion(head:head,payload:try await download(item.note,head,keys)))
        }
        return result
    }
    private func download(_ note:String,_ head:NoteHead,_ keys:NoteKeys) async throws -> NotePayload {
        guard keys.verify(note,head) else { throw NoteSyncProblem.unverified }
        var data=Data()
        while data.count < head.size {
            let reply=try await call(.init(op:"get",notebook:keys.notebook,note:note,version:head.version,offset:data.count))
            guard reply.offset == data.count,reply.size == head.size,let part=reply.data.flatMap(NoteCode.decode),!part.isEmpty,
                  data.count+part.count <= head.size else { throw NoteSyncProblem.unverified }
            data.append(part)
        }
        return try keys.open(note,head,data)
    }

    // Core's list is the full set for a note. The note itself changes only in settle.
    private func store(_ id:String,_ heads:[NoteVersion],_ keys:NoteKeys) throws {
        guard var now=state else { throw CancellationError() }
        var record=records[id] ?? NoteRecord()
        let old=record.heads
        record.heads=heads
        record.retired=false
        record.outgoing.removeAll { mine in heads.contains { $0.head.version == mine.head.version } }
        // Core never drops a version without a newer one. If it did, it lost data: send ours again.
        for gone in old where !heads.contains(where:{ $0.head.version == gone.head.version }) {
            let covered=heads.contains {
                let order=NoteCode.compare(gone.head.vector,$0.head.vector)
                return order == .before || (order == .equal && NoteCode.same(gone.payload?.text,$0.payload?.text))
            }
            if !covered { try resend(id,gone,in:&record,keys) }
        }
        // A count this phone never made means its data came from an older copy.
        if (heads.compactMap { $0.head.vector[now.author] }.max() ?? 0) > record.used[now.author] ?? 0 {
            now.author=NoteCode.id(8)
            try save(now)
        }
        try save(id,record)
    }

    private func resend(_ id:String,_ version:NoteVersion,in record:inout NoteRecord,_ keys:NoteKeys) throws {
        guard let payload=version.payload else { return }
        let (head,data)=try keys.seal(id,version:NoteCode.id(16),author:version.head.author,kind:version.head.kind,vector:version.head.vector,plaintext:NoteKeys.plaintext(payload))
        record.outgoing.append(NoteVersion(head:head,payload:payload,data:data))
        // The text on screen includes the same version under its new name.
        if record.base.contains(where:{ $0.version == version.head.version }) { record.base.append(head) }
    }

    private func seal(_ id:String,kind:String,payload:NotePayload,base:[NoteHead],in record:inout NoteRecord,_ keys:NoteKeys) throws -> NoteHead {
        guard let author=state?.author else { throw CancellationError() }
        var vector=[String:Int]()
        for head in base { vector.merge(head.vector,uniquingKeysWith:max) }
        let seen=(record.base+(record.heads+record.outgoing).map(\.head)).compactMap { $0.vector[author] }.max() ?? 0
        let count=max(seen,record.used[author] ?? 0,vector[author] ?? 0)+1
        vector[author]=count
        guard vector.count <= 64 else { throw NoteSyncProblem.crowded }
        let (head,data)=try keys.seal(id,version:NoteCode.id(16),author:author,kind:kind,vector:vector,plaintext:NoteKeys.plaintext(payload))
        record.used[author]=count
        record.outgoing.append(NoteVersion(head:head,payload:payload,data:data))
        return head
    }

    // Brings one note and its record together. An edit is sealed, never overwritten.
    // Without keys, edits wait. Returns true while something is ready to upload.
    @discardableResult private func settle(_ id:String,keys:NoteKeys?,queue:Bool=false) throws -> Bool {
        var record=records[id] ?? NoteRecord()
        let edits=record.tops.filter { !$0.head.isDelete }
        switch try shelf.note(id) {
        case .unreadable: return false
        case .text(_,_,let local) where local: return false
        case .text(let text,let updated,_):
            guard !NoteCode.same(text,record.shown) else { break }
            let match=edits.filter { NoteCode.same($0.payload?.text,text) }
            if !match.isEmpty {
                record.shown=text;record.base=match.map(\.head)
                try save(id,record)
            } else {
                if !record.outgoing.isEmpty && !queue { return true }
                guard let keys,record.shown != nil || !record.base.isEmpty || !text.allSatisfy(\.isWhitespace) else { return false }
                let head=try seal(id,kind:"edit",payload:NotePayload(text:text,updated:max(0,updated),from:device),base:record.base,in:&record,keys)
                record.shown=text;record.base=[head];record.retired=false
                try save(id,record)
                return true
            }
        case .missing:
            guard record.shown != nil else { break }
            if !record.tops.isEmpty,edits.isEmpty { break }
            // Only a note in Recently Deleted was deleted. A lost file is written again.
            if !record.retired,let text=try shelf.archived(id) {
                if !record.outgoing.isEmpty { return true }
                guard let keys,!record.base.isEmpty else { return false }
                let known=record.tops.filter { top in record.base.contains { $0.version == top.head.version } }.compactMap(\.payload)
                let updated=known.first { NoteCode.same($0.text,record.shown) }?.updated ?? 0
                // The deletion carries every text these versions held, including typing that never synced.
                let others=Self.leftovers(known,without:text)
                do { record.base=[try seal(id,kind:"delete",payload:NotePayload(text:text,updated:updated,from:device,others:others),base:record.base,in:&record,keys)] }
                catch NoteSyncProblem.tooLong {
                    // The whole text stays in Recently Deleted here. The rest becomes ordinary notes.
                    for copy in others where !NoteCode.same(copy.text,record.shown) { try shelf.add(copy.text) }
                    record.base=[try seal(id,kind:"delete",payload:NotePayload(text:record.shown ?? "",updated:updated,from:device),base:record.base,in:&record,keys)]
                }
                record.gone=text
            }
            record.shown=nil
            try save(id,record)
        }
        return try project(id,record)
    }

    private func project(_ id:String,_ old:NoteRecord) throws -> Bool {
        var record=old
        let tops=record.tops,edits=tops.filter { !$0.head.isDelete }
        if let first=edits.min(by:{ $0.head.version < $1.head.version }) {
            if !edits.contains(where:{ NoteCode.same($0.payload?.text,record.shown) }) {
                guard let payload=first.payload,try shelf.write(id,text:payload.text,updated:payload.updated,expected:record.shown) else { return !record.outgoing.isEmpty }
                record.shown=payload.text
            }
            record.base=edits.filter { NoteCode.same($0.payload?.text,record.shown) }.map(\.head)
        } else if !tops.isEmpty || record.retired {
            if let shown=record.shown,case .text=try shelf.note(id) {
                guard try shelf.remove(id,expected:shown) else { return !record.outgoing.isEmpty }
            }
            if let shown=record.shown { record.gone=shown }
            record.shown=nil;record.retired=false
            if !tops.isEmpty { record.base=tops.map(\.head) }
        }
        if record.base != old.base || record.retired != old.retired || !NoteCode.same(record.shown,old.shown) { try save(id,record) }
        return !record.outgoing.isEmpty
    }

    // False means another version already includes this one, so pull again.
    private func upload(_ id:String,_ version:NoteVersion,_ keys:NoteKeys) async throws -> Bool {
        guard let data=version.data else { throw NoteSyncProblem.damaged }
        for _ in 0..<4 {
            do {
                var reply=try await call(.init(op:"begin",notebook:keys.notebook,note:id,head:version.head.wire))
                while reply.done != true {
                    guard let next=reply.next,next >= 0,next*NoteCode.chunk < data.count else { throw NoteSyncProblem.unsupported }
                    let start=next*NoteCode.chunk
                    let part=data.subdata(in:start..<min(start+NoteCode.chunk,data.count))
                    reply=try await call(.init(op:"chunk",notebook:keys.notebook,version:version.head.version,index:next,data:NoteCode.encode(part)))
                    guard reply.done == true || (reply.next ?? 0) > next else { throw NoteSyncProblem.unsupported }
                }
                guard let item=reply.item,item.note == id,item.heads?.contains(where:{ $0.version == version.head.version }) == true else { throw NoteSyncProblem.unsupported }
                try store(id,try await fetch(item,keys),keys)
                return true
            }
            catch NoteSyncProblem.refused("missing",_) { continue }
            catch NoteSyncProblem.refused("superseded",_) {
                guard var record=records[id] else { return false }
                record.outgoing.removeAll { $0.head.version == version.head.version }
                try save(id,record)
                return false
            }
        }
        throw NoteSyncProblem.later("Atlas Core was interrupted. Notes will sync later.")
    }

    // MARK: Choices

    func conflicts() throws -> [NoteConflict] {
        try load()
        return records.keys.sorted().compactMap { id in
            guard let tops=records[id]?.tops,tops.count > 1 else { return nil }
            let conflict=NoteConflict(id:id,versions:tops.sorted { $0.head.version < $1.head.version })
            return conflict.edits.count > 1 || (conflict.deleted && !conflict.edits.isEmpty) ? conflict : nil
        }
    }

    // Texts someone did not pick when they resolved a conflict.
    func others() throws -> [String:[NotePayload.Copy]] {
        try load()
        return records.compactMapValues { record in
            let copies=record.tops.flatMap { $0.payload?.others ?? [] }
            return copies.isEmpty ? nil : copies
        }
    }

    private static func leftovers(_ payloads:[NotePayload],without text:String) -> [NotePayload.Copy] {
        var others=[NotePayload.Copy]()
        for copy in payloads.map({ NotePayload.Copy(text:$0.text,updated:$0.updated,from:$0.from) })+payloads.flatMap(\.others)
        where !NoteCode.same(copy.text,text) && !others.contains(where:{ NoteCode.same($0.text,copy.text) }) { others.append(copy) }
        return others
    }

    // Deleted texts that a later edit replaced. Core keeps them for their own 30 days.
    // They stay apart from the note's versions. Nil when this Core can't list them.
    func replaced(_ keys:NoteKeys) async throws -> [NoteVersion]? {
        try load()
        guard state?.notebook == keys.notebook else { throw NoteSyncProblem.changed }
        guard !running else { throw NoteSyncProblem.later("Notes are syncing. Try again in a moment.") }
        running=true
        defer { running=false }
        for _ in 0..<3 {
            var found=[NoteVersion](),after=""
            do {
                while true {
                    let reply:NoteSyncReply
                    do { reply=try await call(.init(op:"deleted",notebook:keys.notebook,after:.note(after))) }
                    catch NoteSyncProblem.refused("invalid",_) { return nil }
                    guard let items=reply.items,let next=reply.after,let more=reply.more,!more || next > after else { throw NoteSyncProblem.unsupported }
                    for item in items {
                        for head in item.versions ?? [] {
                            guard head.isDelete,!head.isErased else { throw NoteSyncProblem.unverified }
                            found.append(NoteVersion(head:head,payload:try await download(item.note,head,keys)))
                        }
                    }
                    if !more { return found }
                    after=next
                }
            }
            catch NoteSyncProblem.refused("missing",_) { continue } // Just erased. Ask again.
        }
        throw NoteSyncProblem.later("Earlier deletions are changing. Try again in a moment.")
    }

    // Works offline. `separate` keeps every other text as its own note first.
    func resolve(_ conflict:NoteConflict,text:String,delete:Bool=false,separate:Bool=false,_ keys:NoteKeys) throws {
        try load()
        guard state?.notebook == keys.notebook else { throw NoteSyncProblem.changed }
        try settle(conflict.id,keys:keys,queue:true)
        guard var record=records[conflict.id],Set(record.tops.map(\.head.version)) == Set(conflict.versions.map(\.head.version)) else { throw NoteSyncProblem.changed }
        guard case .text(let current,_,_)=try shelf.note(conflict.id),NoteCode.same(current,record.shown) else { throw NoteSyncProblem.changed }
        let others=Self.leftovers(record.tops.compactMap(\.payload),without:text)
        let updated=Int(Date().timeIntervalSince1970*1000)
        if separate { for copy in others { try shelf.add(copy.text) } }
        _=try seal(conflict.id,kind:delete ? "delete" : "edit",payload:NotePayload(text:text,updated:updated,from:device,others:separate ? [] : others),
                   base:record.tops.map(\.head),in:&record,keys)
        try save(conflict.id,record)
        try settle(conflict.id,keys:nil)
    }
}
