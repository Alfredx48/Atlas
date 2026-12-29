import SwiftUI
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

struct NoteSyncDesk: View {
    @ObservedObject private var sync=NoteSyncHub.shared
    @Environment(\.scenePhase) private var phase
    @State private var typed=""
    @State private var working=false
    @State private var secret:String?
    @State private var oldSecret:String?
    @State private var copied=false
    @State private var leaving=false
    @State private var resetting=false
    @State private var removing:NoteSyncReply.Device?
    @State private var backups=[URL]()
    @State private var deleting:URL?
    @State private var notice=""

    private var askRemove:Binding<Bool> { Binding(get:{ removing != nil },set:{ if !$0 { removing=nil } }) }
    private var askDelete:Binding<Bool> { Binding(get:{ deleting != nil },set:{ if !$0 { deleting=nil } }) }
    private var existing:Bool { sync.status?.notebook != nil }

    var body: some View {
        List {
            Group {
                if sync.on { running } else { setup }
                if let status=sync.status,status.role == "admin",status.joined == true,sync.on { devices(status) }
                if !sync.oldKeys.isEmpty { oldKeys }
                if !backups.isEmpty { saved }
            }.listRowBackground(Color.ink)
        }.scrollContentBackground(.hidden).background(Color.midnight)
        .navigationTitle("Notes sync")
        .task { backups=sync.backups;await sync.check() }
        .onChange(of:phase) { if phase != .active { secret=nil;oldSecret=nil } }
        .onDisappear { secret=nil;oldSecret=nil }
        .confirmationDialog("Turn off notes sync?",isPresented:$leaving,titleVisibility:.visible) {
            Button("Turn off sync",role:.destructive) { run { await sync.turnOff() } }
        } message: { Text("Every note stays on this iPhone. If a note has other versions, they become notes too.") }
        .confirmationDialog("Reset the notebook on every device?",isPresented:$resetting,titleVisibility:.visible) {
            Button("Reset notebook",role:.destructive) { run { await sync.reset() } }
        } message: { Text("Use this if a device or the key was lost. Sync turns off everywhere. Notes on your devices stay. The old key stays on this iPhone for 30 days.") }
        .confirmationDialog("Stop waiting for this device?",isPresented:askRemove,titleVisibility:.visible,presenting:removing) { device in
            Button("Remove from sync",role:.destructive) { run { await sync.forget(device.id) } }
        } message: { _ in Text("Remove its key in Atlas Watch first. It keeps the notes it already has.") }
        .confirmationDialog("Delete this backup?",isPresented:askDelete,titleVisibility:.visible,presenting:deleting) { url in
            Button("Delete backup",role:.destructive) {
                do { try FileManager.default.removeItem(at:url);notice="Backup deleted." } catch { notice="Couldn’t delete this backup." }
                backups=sync.backups
            }
        }
    }

    @ViewBuilder private var setup: some View {
        Section {
            Text("Keep text notes the same on your devices. They are encrypted before they leave this iPhone, and Atlas Core can’t read them.")
            Text("Recordings and notes saved from chats stay on this iPhone.")
            if !sync.message.isEmpty { Text(sync.message).foregroundStyle(.orange) }
        }
        if let status=sync.status {
            Section {
                if existing {
                    TextField(sync.hasKey ? "Key saved on this iPhone" : "Notebook key",text:$typed,axis:.vertical)
                        .font(.body.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled().privacySensitive()
                }
                Button(existing ? "Back up and join" : "Back up and create notebook") {
                    run { if await sync.turnOn(typed) { typed="" };backups=sync.backups }
                }.frame(minHeight:44).disabled(working || (existing && typed.isEmpty && !sync.hasKey) || (!existing && status.role != "admin"))
                if working { ProgressView("Making a backup and contacting Core") }
            } footer: {
                if existing { Text("Find the key in Notes sync on a device that already syncs.") }
                else if status.role != "admin" { Text(NoteSyncProblem.forbidden.errorDescription ?? "") }
                else { Text("Atlas first saves an encrypted copy of your notes on this iPhone and checks that it opens.") }
            }
        } else {
            Section { Button("Check Atlas Core") { run { await sync.check() } }.disabled(working) }
        }
    }

    @ViewBuilder private var running: some View {
        Section {
            if !sync.message.isEmpty { Text(sync.message).foregroundStyle(.orange) }
            if sync.busy { ProgressView("Syncing") }
            else if let last=sync.last { Text("Synced "+last.formatted(date:.omitted,time:.shortened)) }
            if !sync.conflicts.isEmpty { Text(sync.conflicts.count == 1 ? "One note needs a choice in Workspace." : "\(sync.conflicts.count) notes need a choice in Workspace.") }
            Button("Sync now") { run { await sync.sync() } }.disabled(sync.busy)
            Button("Turn off sync",role:.destructive) { leaving=true }.disabled(working)
        } footer: { Text("Notes sync while Atlas is open.") }
        Section {
            if let secret {
                if let code=Self.code(secret) {
                    Image(uiImage:code).interpolation(.none).resizable().scaledToFit().frame(maxWidth:220).frame(maxWidth:.infinity).accessibilityLabel("Notebook key as a QR code")
                }
                Text(secret).font(.callout.monospaced()).privacySensitive()
                Button(copied ? "Copied for 60 seconds" : "Copy key") {
                    UIPasteboard.general.setItems([[UTType.plainText.identifier:secret]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(60)])
                    copied=true
                }
                Button("Hide key") { self.secret=nil }
            } else {
                Button("Show notebook key") { copied=false;Task { secret=await sync.reveal() } }
            }
            if sync.status?.notebook != nil && !sync.hasKey {
                TextField("Notebook key",text:$typed,axis:.vertical).font(.body.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled().privacySensitive()
                Button("Save key") { run { if await sync.turnOn(typed) { typed="" } } }.disabled(working || typed.isEmpty)
            }
        } header: { Text("Key") } footer: { Text("Anyone with this key and access to your Atlas Core can read your notes. If every device loses it, Core’s copy can’t be opened.") }
    }

    private func devices(_ status:NoteSyncReply) -> some View {
        Section {
            ForEach(status.devices ?? []) { device in
                VStack(alignment:.leading) {
                    Text("Device "+String(device.id.suffix(6)))
                    Text((device.seen.isEmpty ? "Not seen yet" : "Last synced "+device.seen)+(device.behind > 0 ? " · \(device.behind) changes behind" : "")).font(.footnote)
                    Button("Remove from sync",role:.destructive) { removing=device }.buttonStyle(.borderless)
                }
            }
            Button("Reset notebook",role:.destructive) { resetting=true }
        } header: { Text("Devices") } footer: { Text("These are the short codes shown in Atlas Watch.") }.disabled(working)
    }

    private var oldKeys: some View {
        Section {
            if let oldSecret {
                Text(oldSecret).font(.callout.monospaced()).textSelection(.enabled).privacySensitive()
                Button("Hide old key") { self.oldSecret=nil }
            } else {
                ForEach(sync.oldKeys,id:\.secret) { old in
                    Button("Show old key, kept until "+old.until.formatted(date:.abbreviated,time:.omitted)) { Task { oldSecret=await sync.reveal(old) } }
                }
            }
        } header: { Text("Before the reset") } footer: { Text("Atlas Core keeps a reset notebook for 30 days. Only its old key can open that copy.") }
    }

    private var saved: some View {
        Section {
            if !notice.isEmpty { Text(notice) }
            ForEach(backups,id:\.self) { url in
                VStack(alignment:.leading) {
                    Text(Self.date(url))
                    HStack {
                        Button("Add missing notes") { notice=sync.restore(url) }
                        Spacer()
                        Button("Delete",role:.destructive) { deleting=url }
                    }.buttonStyle(.borderless)
                }
            }
        } header: { Text("Encrypted backups") } footer: { Text("Text only. These open on this iPhone and are kept until you delete them.") }
    }

    private func run(_ work:@escaping () async -> Void) {
        guard !working else { return }
        working=true
        Task { await work();working=false }
    }
    private static func date(_ url:URL) -> String {
        guard let seconds=url.lastPathComponent.split(separator:"-").first.flatMap({ Double($0) }) else { return "Backup" }
        return Date(timeIntervalSince1970:seconds).formatted()
    }
    private static func code(_ text:String) -> UIImage? {
        let filter=CIFilter.qrCodeGenerator()
        filter.message=Data(text.utf8)
        guard let image=filter.outputImage,let result=CIContext().createCGImage(image,from:image.extent) else { return nil }
        return UIImage(cgImage:result)
    }
}

// Shows every version of one note. Nothing is merged until someone picks.
struct ConflictDesk: View {
    let id:String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sync=NoteSyncHub.shared
    @State private var combined:String?
    @State private var working=false
    @State private var deleting=false
    @State private var error=""

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let conflict=sync.conflicts.first(where:{ $0.id == id }) { choices(conflict) }
                    else { Text("This note no longer needs a choice.") }
                }.listRowBackground(Color.ink)
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Choose a version").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Later") { dismiss() } } }
            .interactiveDismissDisabled(combined != nil || working)
        }
    }

    @ViewBuilder private func choices(_ conflict:NoteConflict) -> some View {
        let edits=conflict.edits
        Section {
            Text(edits.count > 1 ? "Edited on two devices" : "Edited here and deleted on another device").bold()
            if edits.count > 1 && conflict.deleted { Text("Another device also deleted this note.") }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
        ForEach(edits,id:\.head.version) { version in
            if let payload=version.payload {
                Section {
                    Text(payload.text.isEmpty ? "Empty note" : payload.text).textSelection(.enabled)
                    Button(edits.count > 1 ? "Use this version" : "Keep this note") { resolve(conflict,payload.text) }
                } header: { Text(payload.from+" · "+Date(timeIntervalSince1970:Double(payload.updated)/1000).formatted()).textCase(nil) }
            }
        }.disabled(working)
        Section {
            if edits.count > 1 {
                if let combined {
                    TextEditor(text:Binding(get:{ combined },set:{ self.combined=$0 })).frame(minHeight:200).accessibilityLabel("Combined text")
                    Button("Save combined text") { resolve(conflict,combined) }
                } else {
                    Button("Combine them") { combined=edits.compactMap { $0.payload?.text }.joined(separator:"\n\n") }
                }
                Button("Keep as separate notes") { resolve(conflict,edits[0].payload?.text ?? "",separate:true) }
            }
            Button("Delete note",role:.destructive) { deleting=true }
                .confirmationDialog("Delete this note on every device?",isPresented:$deleting,titleVisibility:.visible) {
                    Button("Delete note",role:.destructive) { resolve(conflict,edits.first?.payload?.text ?? "",delete:true) }
                } message: { Text("It moves to Recently Deleted for 30 days.") }
        } footer: { Text("A version you don’t pick stays with the note under Other versions until the next edit.") }.disabled(working)
    }

    private func resolve(_ conflict:NoteConflict,_ text:String,delete:Bool=false,separate:Bool=false) {
        guard !working else { return }
        working=true
        Task {
            let problem=await sync.resolve(conflict,text:text,delete:delete,separate:separate)
            working=false
            if let problem { error=problem } else { dismiss() }
        }
    }
}

// Texts someone did not pick when they settled a conflict.
struct OtherVersions: View {
    let note:UUID
    @ObservedObject private var sync=NoteSyncHub.shared
    var body: some View {
        if let copies=sync.others[NoteCode.note(note)] {
            DisclosureGroup("Other versions") { ForEach(copies.indices,id:\.self) { KeptText(copy:copies[$0]) } }
        }
    }
}

private struct KeptText: View {
    let copy:NotePayload.Copy
    @State private var result=""
    var body: some View {
        VStack(alignment:.leading) {
            Text(copy.text).textSelection(.enabled)
            Text(copy.from+" · "+Date(timeIntervalSince1970:Double(copy.updated)/1000).formatted()).font(.footnote).foregroundStyle(.secondary)
            if result.isEmpty {
                Button("Save as a new note") {
                    do { try MemoShelf.shared.add(copy.text);result="Saved to Workspace";NoteSyncHub.shared.changed() }
                    catch { result="Couldn’t save this note. Check storage and retry." }
                }.buttonStyle(.borderless)
            } else { Text(result).font(.footnote) }
        }
    }
}

// Deletions that an edit on another device replaced. Core keeps them for 30 days.
struct ReplacedDeletions: View {
    @State private var found:[NoteVersion]?
    @State private var state="Checking Atlas Core"
    @State private var hidden=false
    var body: some View {
        if !hidden {
            Section {
                if let found {
                    if found.isEmpty { Text("None in the last 30 days.") }
                    ForEach(found,id:\.head.version) { item in
                        if let payload=item.payload {
                            KeptText(copy:.init(text:payload.text,updated:payload.updated,from:payload.from))
                            ForEach(payload.others.indices,id:\.self) { KeptText(copy:payload.others[$0]) }
                        }
                    }
                } else { Text(state).task { await check() } }
            } header: { Text("Deleted, then edited elsewhere") }
        }
    }
    private func check() async {
        do { if let list=try await NoteSyncHub.shared.replaced() { found=list } else { hidden=true } }
        catch { state=(error as? NoteSyncProblem)?.errorDescription ?? "Couldn’t check Atlas Core." }
    }
}
