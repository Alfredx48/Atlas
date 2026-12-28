import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct Memo: Codable, Identifiable, Hashable {
    var id = UUID()
    var text = ""
    var modified = Date()
    var title: String { String(text.split(separator:"\n").first?.prefix(64) ?? "Voice note") }
    static var folder: URL { URL.applicationSupportDirectory.appending(path:"Notebook",directoryHint:.isDirectory) }
    var file: URL { Self.folder.appending(path:id.uuidString+".json") }
    var audio: URL { Self.folder.appending(path:id.uuidString+".m4a") }
    var hasAudio: Bool { FileManager.default.fileExists(atPath:audio.path) }
    func save() throws {
        try FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(self).write(to:file,options:[.atomic,.completeFileProtection])
    }
    static func read() throws -> [Memo] {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "json" }
            .map { try JSONDecoder().decode(Self.self,from:Data(contentsOf:$0)) }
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
    private var matches: [Memo] { notes.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty {
                    Text(error).foregroundStyle(.orange)
                    Button("Try again",action:reload)
                } else if notes.isEmpty {
                    OrbitBanner(caption:"Offline notebook",title:"Capture a thought",detail:"Write or record on this iPhone. Share a copy only when you choose.")
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    Button { editing = Memo() } label: { Label("Create first note",systemImage:"square.and.pencil") }
                } else if matches.isEmpty { ContentUnavailableView.search(text:search) }
                ForEach(matches) { note in
                    Button { editing = note } label: {
                        VStack(alignment:.leading,spacing:8) {
                            Text(note.title).font(.headline).foregroundStyle(.primary)
                            HStack {
                                if note.hasAudio { Image(systemName:"waveform").accessibilityLabel("Audio attached") }
                                Text(note.modified,style:.date)
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical,8)
                    }.buttonStyle(.plain).listRowBackground(Color.ink)
                    .swipeActions { Button("Delete",role:.destructive) { deleting = note } }
                }
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Workspace").searchable(text:$search,prompt:"Find a note")
            .toolbar { Button { editing = Memo() } label: { Image(systemName:"square.and.pencil") }.accessibilityLabel("New note") }
            .onAppear(perform:reload)
            .sheet(item:$editing,onDismiss:reload) { note in NoteDesk(note:note) }
            .confirmationDialog("Delete this note and its audio?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting=nil }}),titleVisibility:.visible,presenting:deleting) { note in
                Button("Delete",role:.destructive) {
                    do {
                        if note.hasAudio { try FileManager.default.removeItem(at:note.audio) }
                        try FileManager.default.removeItem(at:note.file)
                        reload()
                    } catch { self.error = "Couldn’t remove this note." }
                }
            }
        }
    }
    private func reload() {
        do { notes = try Memo.read(); error = "" }
        catch { self.error = "Some notes couldn’t be read. Unlock the phone and retry." }
    }
}

private struct NoteDesk: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @State var note: Memo
    @State private var recording: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var audio = false
    @State private var asking = false
    @State private var message = ""
    @State private var saveError = false
    @State private var brain = Brain.phone
    @State private var writing = false
    @State private var result = ""
    @State private var previous: String?
    @State private var exporting = false
    @State private var tools = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text:$note.text).font(.body).fontDesign(.default).frame(minHeight:220)
                        .accessibilityLabel("Note text").disabled(writing)
                } footer: {
                    if saveError { Text("Save failed. Copy your text before closing.").foregroundStyle(.orange) }
                    else { Text("Stored on this iPhone") }
                }
                Section {
                    if recording != nil {
                        Button("Stop recording",role:.destructive) { stop() }
                    } else if audio {
                        Button { play() } label: { Label(player == nil ? "Play voice note" : "Stop playback",systemImage:player == nil ? "play.fill" : "stop.fill") }
                        ShareLink(item:note.audio) { Label("Share recording",systemImage:"square.and.arrow.up") }
                    } else {
                        Button { record() } label: { Label("Record voice note",systemImage:"mic") }.disabled(asking)
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.orange) }
                }
                if !note.text.isEmpty {
                    Section {
                        DisclosureGroup("Writing tools",isExpanded:$tools) {
                            ProcessingChoice(brain:$brain).disabled(writing)
                            if writing { ProgressView("Writing on " + brain.rawValue + "…") }
                            else {
                                Button("Summarize text") { transform("Summarize") }.disabled(brain.availability != nil)
                                Button("Rewrite clearly") { transform("Rewrite clearly") }.disabled(brain.availability != nil)
                            }
                            if !result.isEmpty {
                                Text(result).textSelection(.enabled)
                                Button("Replace text") { previous = note.text; note.text = result; result = "" }
                                Button("Discard suggestion") { result = "" }
                            }
                            if let previous { Button("Undo replacement") { note.text = previous; self.previous = nil } }
                        }
                    }
                    Section {
                        Button { exporting = true } label: { Label("Export text",systemImage:"square.and.arrow.up") }
                    } footer: { Text("For Google Drive, sign in to Drive and enable it in Files. Choose Drive when exporting.") }
                }
            }.scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Note").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { stop(); save(); if !saveError { dismiss() } }.disabled(asking) }
            .interactiveDismissDisabled(saveError || recording != nil || asking)
            .fileExporter(isPresented:$exporting,document:NoteExport(note.text),contentType:.plainText,defaultFilename:"Atlas note") { outcome in
                if case .failure = outcome { message = "Export failed. Your original is still here." }
            }
            .onAppear { audio = note.hasAudio }
            .onChange(of:note.text) { result = ""; save() }
            .onChange(of:brain) { result = "" }
            .onChange(of:phase) { if phase == .background { stop() } }
            .onDisappear { stop() }
        }
    }

    private func save() {
        guard !note.text.isEmpty || note.hasAudio || FileManager.default.fileExists(atPath:note.file.path) else { return }
        note.modified = Date()
        do { try note.save(); saveError = false } catch { saveError = true }
    }

    private func transform(_ operation: String) {
        writing = true
        message = ""
        result = ""
        Task { @MainActor in
            defer { writing = false }
            do { result = try await brain.answer(operation + " this note. Return only edited text.\n" + note.text) }
            catch { message = (error as? WritingError)?.errorDescription ?? "No suggestion available. Try a shorter note." }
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
                recording = recorder
                save()
            } catch {
                try? AVAudioSession.sharedInstance().setActive(false)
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
        player?.stop()
        player = nil
    }

    private func play() {
        if player != nil { stop(); return }
        do {
            let clip = try AVAudioPlayer(contentsOf:note.audio)
            guard clip.play() else { throw CocoaError(.fileReadUnknown) }
            player = clip
            Task { @MainActor in
                while player === clip && clip.isPlaying { try? await Task.sleep(for:.milliseconds(250)) }
                if player === clip { player = nil }
            }
        } catch { message = "Can’t play this recording." }
    }
}
