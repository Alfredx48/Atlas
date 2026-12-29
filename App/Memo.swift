import Foundation

struct Memo: Codable, Identifiable, Hashable {
    var id = UUID()
    var text = ""
    var modified = Date()
    // True for notes saved from a chat, which never sync. False for notes made in the editor or written by sync.
    var fromChat: Bool?
    // Transcripts saved before that mark existed carry the model's name on its own line.
    // "iPhone" can also be an ordinary line, so the owner can say it isn't a chat.
    var maybeChat: Bool { fromChat == nil && text.range(of:"\n\n(iPhone|Desktop · Qwen [^\n]+|Pi · (Qwen|SmolLM2) [^\n]+)\n",options:.regularExpression) != nil }
    var isChat: Bool { fromChat ?? maybeChat }
    var trimmed: String { text.trimmingCharacters(in:.whitespacesAndNewlines) }
    var title: String { trimmed.isEmpty ? (hasAudio ? "Voice note" : "Untitled") : String(trimmed.prefix(64).prefix(while: { !$0.isNewline })) }
    static var home = URL.applicationSupportDirectory // Tests use a temporary folder.
    static var folder: URL { home.appending(path:"Notebook",directoryHint:.isDirectory) }
    var file: URL { Self.folder.appending(path:id.uuidString+".json") }
    var audio: URL { Self.folder.appending(path:id.uuidString+".m4a") }
    var hasAudio: Bool { FileManager.default.fileExists(atPath:audio.path) }
    func save() throws {
        try FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(self).write(to:file,options:[.atomic,.completeFileProtection])
    }
    static func read(skipped: inout Int) throws -> [Memo] {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> Memo? in
                guard let note = try? JSONDecoder().decode(Self.self,from:Data(contentsOf:url)), note.file.lastPathComponent == url.lastPathComponent else {
                    skipped += 1
                    return nil
                }
                return note
            }
            .sorted { $0.modified > $1.modified }
    }
}

struct ArchivedMemo: Codable, Identifiable {
    let id: UUID
    let note: Memo
    let deleted: Date
    let audio: Bool
    var expires: Date { deleted.addingTimeInterval(30*86400) }
    static var root:URL { Memo.folder.appending(path:"RecentlyDeleted",directoryHint:.isDirectory) }
    var folder:URL { Self.root.appending(path:id.uuidString,directoryHint:.isDirectory) }

    // Saves a deleted copy without touching the note itself.
    @discardableResult static func keep(_ memo:Memo,deleted:Date=Date()) throws -> ArchivedMemo {
        let copy=ArchivedMemo(id:UUID(),note:memo,deleted:deleted,audio:memo.hasAudio)
        let manager=FileManager.default
        try manager.createDirectory(at:copy.folder,withIntermediateDirectories:true)
        if copy.audio {try manager.copyItem(at:memo.audio,to:copy.folder.appending(path:"voice.m4a"))}
        try JSONEncoder().encode(copy).write(to:copy.folder.appending(path:"record"),options:[.completeFileProtection,.atomic])
        return copy
    }
    static func archive(_ memo:Memo) throws {
        let copy=try keep(memo)
        let manager=FileManager.default
        try manager.removeItem(at:memo.file)
        if copy.audio {try manager.removeItem(at:memo.audio)}
    }

    static func items() throws -> [Self] {
        let manager=FileManager.default
        try manager.createDirectory(at:root,withIntermediateDirectories:true)
        var result=[Self]()
        for url in try manager.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) {
            let record=url.appending(path:"record")
            guard manager.fileExists(atPath:record.path) else {continue}
            let item=try JSONDecoder().decode(Self.self,from:Data(contentsOf:record))
            guard item.id.uuidString==url.lastPathComponent else {throw CocoaError(.fileReadCorruptFile)}
            // Sync removes copies of synced notes, once Core has the deletion.
            if item.expires<=Date() && !item.synced { try manager.removeItem(at:url) }
            else { result.append(item) }
        }
        return result.sorted {$0.deleted>$1.deleted}
    }

    var synced:Bool { NoteSync.holds(NoteCode.note(note.id),in:MemoShelf.syncFolder) }
    // Skips records that can't be read instead of stopping sync.
    static func readable() -> [Self] {
        let folders=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return folders.compactMap { url in
            guard let data=try? Data(contentsOf:url.appending(path:"record")),let item=try? JSONDecoder().decode(Self.self,from:data),
                  item.id.uuidString==url.lastPathComponent else {return nil}
            return item
        }
    }

    // The same note comes back when its place is free, so other devices restore it too.
    func restore() throws { try MemoShelf.shared.locked {
        var copy=Memo(text:note.text,modified:Date(),fromChat:note.fromChat)
        if !FileManager.default.fileExists(atPath:note.file.path) && !note.hasAudio {copy.id=note.id}
        if audio {try FileManager.default.copyItem(at:folder.appending(path:"voice.m4a"),to:copy.audio)}
        try copy.save()
        try FileManager.default.removeItem(at:folder)
    } }
}
