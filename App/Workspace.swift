import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct Memo: Codable, Identifiable, Hashable {
    var id = UUID()
    var text = ""
    var modified = Date()
    // True for notes saved from a chat, which never sync. False once a note has synced.
    var fromChat: Bool?
    // Transcripts saved before that mark existed carry the model's name on its own line.
    var isChat: Bool { fromChat ?? (text.range(of:"\n\n(iPhone|Desktop|(Desktop|Pi) · [^\n]+)\n",options:.regularExpression) != nil) }
    var trimmed: String { text.trimmingCharacters(in:.whitespacesAndNewlines) }
    var title: String { trimmed.isEmpty ? (hasAudio ? "Voice note" : "Untitled") : String(trimmed.prefix(64).prefix(while: { !$0.isNewline })) }
    static var folder: URL { URL.applicationSupportDirectory.appending(path:"Notebook",directoryHint:.isDirectory) }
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

struct NoteExport: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let data: Data
    init(_ text: String) { data = Data(text.utf8) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}

struct Workspace: View {
    @State private var notes: [Memo] = []
    @State private var editing: Memo?
    @State private var search = ""
    @State private var error = ""
    @State private var deleting: Memo?
    @State private var choosing: NoteConflict?
    @ObservedObject private var sync = NoteSyncHub.shared
    private var matches: [Memo] { notes.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty {
                    Text(error).foregroundStyle(.orange).listRowBackground(Color.ink)
                    Button("Try again",action:reload).listRowBackground(Color.ink)
                } else if notes.isEmpty {
                    Section { OrbitBanner(caption:"Offline notebook",title:"Capture a thought",detail:"Write or record on this iPhone. Share a copy only when you choose.")
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                    Section {
                        Button { editing = Memo() } label: { Label("Create first note",systemImage:"square.and.pencil").frame(minHeight:44) }
                    }.listRowBackground(Color.ink)
                } else if matches.isEmpty { ContentUnavailableView.search(text:search) }
                if sync.on && !sync.message.isEmpty {
                    NavigationLink { NoteSyncDesk() } label: { Label(sync.message,systemImage:"exclamationmark.arrow.triangle.2.circlepath").font(.footnote) }
                        .listRowBackground(Color.ink)
                }
                ForEach(matches) { note in row(note) }
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Workspace").searchable(text:$search,prompt:"Find a note")
            .toolbar {
                NavigationLink { NoteSyncDesk() } label: { Image(systemName:"arrow.triangle.2.circlepath") }.accessibilityLabel("Notes sync")
                NavigationLink { RecentNotes() } label: { Image(systemName:"trash").accessibilityLabel("Recently deleted") }
                Button { editing = Memo() } label: { Image(systemName:"square.and.pencil") }.accessibilityLabel("New note") }
            .onAppear(perform:reload)
            .onChange(of:sync.revision) { reload() }
            .sheet(item:$editing,onDismiss:{ MemoShelf.shared.closeAll(); sync.changed(); reload() }) { note in NoteDesk(note:note) }
            .sheet(item:$choosing,onDismiss:reload) { ConflictDesk(id:$0.id) }
            .confirmationDialog("Move this note and its audio to Recently Deleted for 30 days?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting=nil }}),titleVisibility:.visible,presenting:deleting) { note in
                Button("Delete",role:.destructive) {
                    do {
                        let gone = try MemoShelf.shared.delete(note)
                        reload()
                        sync.changed()
                        if !gone { self.error = "This note just changed on another device. Read it before deleting." }
                    } catch { self.error = "Couldn’t remove this note." }
                }
            }
        }
    }
    @ViewBuilder private func row(_ note: Memo) -> some View {
        let conflict = sync.conflicts.first { $0.id == NoteCode.note(note.id) }
        Button { if let conflict { choosing = conflict } else { open(note) } } label: {
            VStack(alignment:.leading,spacing:8) {
                Text(note.title).font(.headline).foregroundStyle(.primary)
                HStack {
                    if note.hasAudio { Image(systemName:"waveform").accessibilityLabel("Audio attached") }
                    Text(note.modified,style:.date)
                }.font(.caption).foregroundStyle(.secondary)
                if let conflict {
                    Label(conflict.edits.count > 1 ? "Edited on two devices" : "Deleted on another device",systemImage:"arrow.triangle.branch")
                        .font(.caption).foregroundStyle(.orange)
                } else if let problem = sync.problems[NoteCode.note(note.id)] {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            }.padding(.vertical,8)
        }.buttonStyle(.plain).listRowBackground(Color.ink)
        // Someone has to see both versions before removing them.
        .swipeActions { if conflict == nil { Button("Delete",role:.destructive) { deleting = note } } }
    }
    // Sync leaves an open note alone, so open it before showing it.
    private func open(_ note: Memo) {
        do { if let current = try MemoShelf.shared.open(note.id) { editing = current } else { reload() } }
        catch { self.error = "This note couldn’t be read. Unlock the phone and retry." }
    }
    private func reload() {
        do {
            var skipped = 0
            _ = try? ArchivedMemo.items()
            notes = try Memo.read(skipped:&skipped)
            error = skipped == 0 ? "" : skipped == 1 ? "One note couldn’t be read. Its file is still in place." : "Couldn’t read \(skipped) saved notes. Files were left in place."
        }
        catch { self.error = "Some notes couldn’t be read. Unlock the phone and retry." }
    }
}

private struct NoteDesk: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @State var note: Memo
    @State private var saving: Task<Void,Never>?
    @State private var generation: Task<Void,Never>?
    @State private var dirty = false
    @State private var removeAudio = false
    @State private var started = Date()
    @FocusState private var focused: Bool
    @State private var recording: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var audio = false
    @State private var asking = false
    @State private var message = ""
    @State private var saveError = false
    @State private var brain = Brain.phone
    @State private var writing = false
    @State private var generationID = UUID()
    @State private var discard = false
    @State private var result = ""
    @State private var previous: String?
    @State private var exporting = false
    @State private var tools = false

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    TextEditor(text:Binding(get:{ note.text },set:{ value in previous = nil; note.text = value })).font(.body).fontDesign(.default).frame(minHeight:220)
                        .accessibilityLabel("Note text").disabled(writing).focused($focused)
                        .overlay(alignment:.topLeading) {
                            if note.text.isEmpty { Text("Write a note…").foregroundStyle(.secondary).padding(6).allowsHitTesting(false) }
                        }
                } footer: {
                    if saveError {
                        Text("Save failed. Copy your text before closing.").foregroundStyle(.orange)
                        Button("Close without saving",role:.destructive) { discard = true }
                            .disabled(recording != nil || asking || writing)
                            .confirmationDialog("Discard unsaved edits?",isPresented:$discard,titleVisibility:.visible) {
                                Button("Discard edits",role:.destructive) { saving?.cancel(); dirty = false; dismiss() }
                            }
                    }
                    else {
                        Text(!NoteSyncHub.shared.on ? "Stored on this iPhone" : note.isChat ? "Saved from a chat. Stays on this iPhone." : "Text syncs encrypted through Atlas Core. Recordings stay on this iPhone.")
                    }
                }
                Section {
                    if recording != nil {
                        Label("Recording",systemImage:"record.circle").foregroundStyle(.red)
                        Text(started,style:.timer).monospacedDigit()
                        Button("Stop recording",role:.destructive) { stop() }
                    } else if audio {
                        Button { play() } label: { Label(player == nil ? "Play voice note" : "Stop playback",systemImage:player == nil ? "play.fill" : "stop.fill") }
                        Button("Delete recording",role:.destructive) { removeAudio = true }
                        ShareLink(item:note.audio) { Label("Share recording",systemImage:"square.and.arrow.up") }
                    } else {
                        Button { record() } label: { Label("Record voice note",systemImage:"mic") }.disabled(asking)
                    }

                }
                OtherVersions(note:note.id)
                if !note.trimmed.isEmpty {
                    Section {
                        DisclosureGroup("Writing tools",isExpanded:$tools) {
                            ProcessingChoice(brain:$brain).disabled(writing)
                            if writing {
                                ProgressView("Writing on " + brain.rawValue + "…")
                                Button("Cancel writing") { generationID = UUID(); generation?.cancel(); writing = false }
                            }
                            else {
                                Button("Summarize text") { transform("Summarize") }.disabled(brain.availability != nil)
                                Button("Rewrite clearly") { transform("Rewrite clearly") }.disabled(brain.availability != nil)
                            }
                            if !result.isEmpty {
                                Text(result).textSelection(.enabled)
                                Button("Replace text") { if previous == nil { previous = note.text }; note.text = result; result = "" }
                                Button("Discard suggestion") { result = "" }
                            }
                            if let previous { Button("Undo replacement") { note.text = previous; self.previous = nil } }
                        }
                    }
                    Section {
                        Button { exporting = true } label: { Label("Export text",systemImage:"square.and.arrow.up") }
                    } footer: { Text("For Google Drive, sign in to Drive and enable it in Files. Choose Drive when exporting.") }
                }
                }.listRowBackground(Color.ink)
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .scrollDismissesKeyboard(.interactively)
            .confirmationDialog("Delete this recording?",isPresented:$removeAudio,titleVisibility:.visible) {
                Button("Delete recording",role:.destructive) {
                    stop()
                    do { try FileManager.default.removeItem(at:note.audio); audio = false; save() }
                    catch { message = "Couldn’t delete this recording." }
                }
            }
            .safeAreaInset(edge:.bottom) {
                if !message.isEmpty { Text(message).foregroundStyle(.orange).padding().background(.regularMaterial) }
            }
            .navigationTitle("Note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Hide keyboard") { focused = false } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Done") { stop(); if dirty || saveError { save() }; if !saveError { dismiss() } }.disabled(asking || writing)
                }
            }
            .interactiveDismissDisabled(saveError || recording != nil || asking || writing || dirty)
            .fileExporter(isPresented:$exporting,document:NoteExport(note.text),contentType:.plainText,defaultFilename:note.title.replacingOccurrences(of:"/",with:"-")) { outcome in
                if case .failure = outcome { message = "Export failed. Your original is still here." }
            }
            .onAppear { audio = note.hasAudio }
            .onChange(of:note.text) {
                dirty = true
                result = ""
                saving?.cancel()
                saving = Task { @MainActor in
                    do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
                    save()
                }
            }
            .onChange(of:brain) { result = "" }
            .onChange(of:phase) { if phase == .background { stop(); if dirty { save() } } }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in
                if recording != nil || player != nil { stop(); message = "Audio interrupted." }
            }
            .onDisappear { generation?.cancel(); stop(); if dirty { save() } }
        }
    }

    private func save() {
        saving?.cancel()
        dirty = false
        guard !note.trimmed.isEmpty || note.hasAudio || FileManager.default.fileExists(atPath:note.file.path) else { saveError = false; return }
        note.modified = Date()
        do { try note.save(); saveError = false; NoteSyncHub.shared.changed() } catch { saveError = true }
    }

    private func transform(_ operation: String) {
        guard !writing else { return }
        focused = false
        writing = true
        message = ""
        result = ""
        let current = UUID()
        generationID = current
        generation = Task { @MainActor in
            defer { if current == generationID { writing = false } }
            do { let edited = try await brain.answer(operation + " this note. Return only edited text.\n" + note.text)
                try Task.checkCancellation()
                result = edited
            }
            catch { if Task.isCancelled { return }; message = (error as? WritingError)?.errorDescription ?? "No suggestion available. Try a shorter note." }
        }
    }

    private func record() {
        asking = true
        message = ""
        Task { @MainActor in
            defer { asking = false }
            guard await AVAudioApplication.requestRecordPermission() else { message = "Allow microphone access in Settings to record."; return }
            guard phase == .active else { message = "Tap Record again."; return }
            do {
                try FileManager.default.createDirectory(at:Memo.folder,withIntermediateDirectories:true)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord,options:[.defaultToSpeaker])
                try session.setActive(true)
                let recorder = try AVAudioRecorder(url:note.audio,settings:[AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100,AVNumberOfChannelsKey:1])
                guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:note.audio.path)
                started = Date()
                recording = recorder
                save()
            } catch {
                try? AVAudioSession.sharedInstance().setActive(false)
                try? FileManager.default.removeItem(at:note.audio)
                message = "Couldn’t start recording."
            }
        }
    }

    private func stop() {
        if let recording {
            recording.stop()
            self.recording = nil
            audio = note.hasAudio
            save()
            try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        }
        if player != nil {
            player?.stop()
            try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        }
        player = nil
    }

    private func play() {
        if player != nil { stop(); return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            let clip = try AVAudioPlayer(contentsOf:note.audio)
            guard clip.play() else { throw CocoaError(.fileReadUnknown) }
            player = clip
            Task { @MainActor in
                while player === clip && clip.isPlaying { try? await Task.sleep(for:.milliseconds(250)) }
                if player === clip { stop() }
            }
        } catch { try? AVAudioSession.sharedInstance().setActive(false); message = "Can’t play this recording." }
    }
}
