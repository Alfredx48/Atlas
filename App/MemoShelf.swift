import Foundation

// The Notebook folder as sync sees it. One lock covers sync, the editor and deletion,
// so none of them can replace text the others haven't seen.
final class MemoShelf: NoteShelf, @unchecked Sendable {
    static let shared=MemoShelf()
    static var syncFolder:URL { URL.applicationSupportDirectory.appending(path:"NoteSync",directoryHint:.isDirectory) }
    static var backupFolder:URL { URL.applicationSupportDirectory.appending(path:"NoteBackups",directoryHint:.isDirectory) }
    private let lock=NSRecursiveLock()
    private var opened=Set<UUID>()

    func locked<T>(_ work:() throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    // MARK: The editor

    // Reads the note again, because the list may be older than the last sync. Nil means it is gone.
    func open(_ id:UUID) throws -> Memo? {
        try locked {
            guard let memo=try memo(id) else { return nil }
            opened.insert(id)
            return memo
        }
    }
    func closeAll() { locked { opened=[] } }
    // False means the text changed after it was shown, so it needs another look.
    func delete(_ shown:Memo) throws -> Bool {
        try locked {
            guard let memo=try memo(shown.id) else { return true }
            guard NoteCode.same(memo.text,shown.text) else { return false }
            try ArchivedMemo.archive(memo)
            return true
        }
    }

    // MARK: Sync

    private func memo(_ id:UUID) throws -> Memo? {
        let url=Memo(id:id).file
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        return try JSONDecoder().decode(Memo.self,from:Data(contentsOf:url))
    }
    private func id(_ note:String) throws -> UUID {
        guard let id=NoteCode.uuid(note) else { throw NoteSyncProblem.unverified }
        return id
    }
    func ids() throws -> [String] {
        try FileManager.default.createDirectory(at:Memo.folder,withIntermediateDirectories:true)
        return try FileManager.default.contentsOfDirectory(at:Memo.folder,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString:$0.deletingPathExtension().lastPathComponent).map(NoteCode.note) }
    }
    func note(_ note:String) throws -> ShelfNote {
        let id=try id(note)
        return locked {
            do {
                guard let memo=try memo(id) else { return .missing }
                return .text(memo.text,updated:Int(max(0,memo.modified.timeIntervalSince1970)*1000),local:memo.isChat)
            } catch { return .unreadable }
        }
    }
    func archived(_ note:String) throws -> String? {
        let id=try id(note)
        return locked { ArchivedMemo.readable().filter { $0.note.id == id }.max { $0.deleted < $1.deleted }?.note.text }
    }
    func write(_ note:String,text:String,updated:Int,expected:String?) throws -> Bool {
        let id=try id(note)
        return try locked {
            guard !opened.contains(id) else { return false }
            let old=try memo(id)
            guard NoteCode.same(old?.text,expected),old?.isChat != true else { return false }
            var memo=old ?? Memo(id:id)
            memo.text=text
            memo.modified=Date(timeIntervalSince1970:Double(updated)/1000)
            memo.fromChat=false
            try memo.save()
            return true
        }
    }
    func remove(_ note:String,expected:String) throws -> Bool {
        let id=try id(note)
        return try locked {
            guard !opened.contains(id),let memo=try memo(id),NoteCode.same(memo.text,expected),!memo.isChat else { return false }
            try ArchivedMemo.archive(memo)
            return true
        }
    }
    func erase(_ note:String) throws {
        let id=try id(note)
        try locked {
            for item in ArchivedMemo.readable() where item.note.id == id { try FileManager.default.removeItem(at:item.folder) }
        }
    }
    func add(_ text:String) throws {
        try locked {
            var skipped=0
            guard try !Memo.read(skipped:&skipped).contains(where:{ NoteCode.same($0.text,text) }) else { return }
            try Memo(text:text,fromChat:false).save()
        }
    }

    // MARK: Backup

    // Exact bytes of every note file, even one Atlas can't read. A failed read stops the backup.
    func files() throws -> [String:Data] {
        try locked {
            try FileManager.default.createDirectory(at:Memo.folder,withIntermediateDirectories:true)
            var result=[String:Data]()
            for url in try FileManager.default.contentsOfDirectory(at:Memo.folder,includingPropertiesForKeys:nil) where url.pathExtension == "json" {
                result[url.lastPathComponent]=try Data(contentsOf:url)
            }
            return result
        }
    }
    // Adds what is missing. Never replaces a note.
    func restore(_ files:[String:Data]) throws -> Int {
        try locked {
            var skipped=0,count=0
            var known=try Memo.read(skipped:&skipped).map(\.text)
            for (_,data) in files.sorted(by:{ $0.key < $1.key }) {
                guard let old=try? JSONDecoder().decode(Memo.self,from:data),!old.trimmed.isEmpty,
                      !known.contains(where:{ NoteCode.same($0,old.text) }) else { continue }
                try Memo(text:old.text,modified:old.modified,fromChat:old.isChat).save()
                known.append(old.text)
                count += 1
            }
            return count
        }
    }
}
