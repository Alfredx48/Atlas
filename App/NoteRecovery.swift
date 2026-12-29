import SwiftUI

struct ArchivedMemo: Codable, Identifiable {
    let id: UUID
    let note: Memo
    let deleted: Date
    let audio: Bool
    var expires: Date { deleted.addingTimeInterval(30*86400) }
    static var root:URL { Memo.folder.appending(path:"RecentlyDeleted",directoryHint:.isDirectory) }
    var folder:URL { Self.root.appending(path:id.uuidString,directoryHint:.isDirectory) }

    static func archive(_ memo:Memo) throws {
        let copy=ArchivedMemo(id:UUID(),note:memo,deleted:Date(),audio:memo.hasAudio)
        let manager=FileManager.default
        try manager.createDirectory(at:copy.folder,withIntermediateDirectories:true)
        if copy.audio {try manager.copyItem(at:memo.audio,to:copy.folder.appending(path:"voice.m4a"))}
        try JSONEncoder().encode(copy).write(to:copy.folder.appending(path:"record"),options:[.completeFileProtection,.atomic])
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
            // Core erases synced deletions after 30 days by its own clock.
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
        var copy=Memo(text:note.text,modified:Date(),fromChat:note.isChat ? true : note.fromChat)
        if !FileManager.default.fileExists(atPath:note.file.path) && !note.hasAudio {copy.id=note.id}
        if audio {try FileManager.default.copyItem(at:folder.appending(path:"voice.m4a"),to:copy.audio)}
        try copy.save()
        try FileManager.default.removeItem(at:folder)
    } }
}

struct RecentNotes: View {
    @State private var entries:[ArchivedMemo]=[]
    @State private var error=""
    @ObservedObject private var sync=NoteSyncHub.shared
    var body: some View {
        List {
            if !error.isEmpty { Text(error) }
            if entries.isEmpty && error.isEmpty {Text("No notes deleted on this iPhone in the last 30 days.")}
            ForEach(entries) { item in
                VStack(alignment:.leading) {
                    Text(item.note.title).bold()
                    Text(item.synced ? "Erased 30 days after Atlas Core gets the deletion" : "Recover until "+item.expires.formatted()).font(.footnote)
                    OtherVersions(note:item.note.id)
                    Button("Restore") {
                        do {try item.restore();reload();sync.changed()} catch {self.error="Couldn’t restore this note. Unlock your phone and check storage."}
                    }
                }
            }
            if sync.on { ReplacedDeletions() }
        }.navigationTitle("Recently deleted").onAppear(perform:reload).onChange(of:sync.revision) {reload()}
    }
    private func reload(){
        do { entries=try ArchivedMemo.items();error="" }
        catch { self.error="Couldn’t read recently deleted notes." }
    }
}
