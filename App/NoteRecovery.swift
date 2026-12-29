import SwiftUI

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
                    Text((item.synced ? "Recover until at least " : "Recover until ")+item.expires.formatted()).font(.footnote)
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
