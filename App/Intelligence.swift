import SwiftUI
import FoundationModels

enum Brain: String, CaseIterable, Identifiable {
    case phone = "iPhone"
    case desktop = "Desktop"
    var id: String { rawValue }

    var availability: String? {
        switch self {
        case .phone:
            if #available(iOS 26.0, *) {
                if case .available = SystemLanguageModel.default.availability { return nil }
                return "On-device AI unavailable. Check Apple Intelligence settings and model download."
            }
            return "On-device AI requires iOS 26 or later."
        case .desktop:
            guard DesktopClient.desktopHost != nil else {
                return "Pair Atlas Desktop in More → Connection."
            }
            return nil
        }
    }

    func answer(_ text: String) async throws -> String {
        switch self {
        case .phone:
            if #available(iOS 26.0, *) {
                let session = LanguageModelSession(instructions: "Answer or edit text. You cannot take actions or access devices. Be concise.")
                return try await session.respond(to: text).content
            }
            throw LinkError.unsupported
        case .desktop:
            guard let host = DesktopClient.desktopHost, let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
            let request = DesktopRequest(action:"privateChat", scene:text)
            guard text.utf16.count <= 4000, try JSONEncoder().encode(request).count <= 4068 else { throw WritingError.length }
            let reply = try await DesktopClient.send(request, host:host, key:key, allowFallback:false)
            guard let answer = reply.chatText, !answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw WritingError.desktop }
            return answer
        }
    }
}

enum WritingError: LocalizedError {
    case length, desktop
    var errorDescription: String? {
        switch self {
        case .length: return "Too long for Desktop. Shorten the text or choose iPhone."
        case .desktop: return "Update Atlas Desktop and check the local Ollama model."
        }
    }
}

struct ProcessingChoice: View {
    @Binding var brain: Brain
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("Process on",selection:$brain) {
                ForEach(Brain.allCases) { model in Text(model.rawValue).tag(model) }
            }.pickerStyle(.segmented)
            Label(brain == .phone ? "On this iPhone · Apple Intelligence" : "Desktop · Ollama · Qwen 3.5 4B",systemImage:"lock.fill")
                .font(.footnote.weight(.medium)).foregroundStyle(Color.amber)
            if let reason = brain.availability { Text(reason).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

struct Intelligence: View {
    private struct Turn: Identifiable {
        let id = UUID()
        let question, answer: String
        let model: Brain
    }
    @State private var session: AnyObject?
    @State private var requestID = UUID()
    @State private var brain = Brain.phone
    @FocusState private var typing: Bool
    @State private var draft = ""
    @State private var turns: [Turn] = []
    @State private var error = ""
    @State private var job: Task<Void,Never>?
    let lights: () -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        ProcessingChoice(brain:$brain).disabled(job != nil)
                        if turns.isEmpty && job == nil {
                            OrbitBanner(caption:"Private session",title:"Ask Atlas",detail:"Ask a question or draft a message. No tools or web access. Switching models starts a fresh chat.")
                        }
                        ForEach(turns) { turn in
                            VStack(alignment:.leading,spacing:12) {
                                Text("You").font(.caption.bold()).foregroundStyle(.secondary)
                                Text(turn.question).bold()
                                Text(turn.model.rawValue).font(.caption.bold()).foregroundStyle(Color.amber)
                                Text(turn.answer).fontDesign(.default).textSelection(.enabled)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.ink,in:RoundedRectangle(cornerRadius:22))
                        }
                        if job != nil {
                            Text(draft).bold()
                            ProgressView("Thinking on " + brain.rawValue + "…")
                            Button("Stop",action:stop).frame(minHeight:44)
                        }
                        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                        Color.clear.frame(height:1).id("end")
                    }.padding(20)
                }.onChange(of:job != nil) { proxy.scrollTo("end") }.onChange(of:turns.count) { proxy.scrollTo("end") }
            }
            .background(Color.midnight)
            .navigationTitle("Intelligence")
            .toolbar {
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Done") { typing = false } }
                ToolbarItemGroup(placement:.topBarTrailing) {
                Button(action:lights) { Image(systemName:"lightbulb") }.accessibilityLabel("Lighting assistant")
                Button("Clear") { turns = []; session = nil; draft = ""; error = "" }.disabled(job != nil || turns.isEmpty && draft.isEmpty)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.bottom) {
                HStack {
                    TextField("Message Atlas",text:$draft,prompt:Text("Ask").foregroundColor(.white.opacity(0.75)),axis:.vertical)
                        .focused($typing).lineLimit(1...6).padding(12).background(Color.midnight,in:RoundedRectangle(cornerRadius:18))
                        .overlay(RoundedRectangle(cornerRadius:18).stroke(.white.opacity(0.34)))
                        .disabled(job != nil)
                    Button(action:send) {
                        Image(systemName:"arrow.up.circle.fill").font(.largeTitle).frame(minWidth:48,minHeight:48)
                    }.accessibilityLabel("Send to " + brain.rawValue)
                        .disabled(job != nil || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || brain.availability != nil)
                }.padding(.horizontal).padding(.vertical,10).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:24)).padding(.horizontal,12).padding(.bottom,8)
            }
            .onChange(of:brain) { turns = []; session = nil; error = "" }
            .onDisappear { if job != nil { stop() } }
        }
    }

    private func stop() {
        requestID = UUID()
        job?.cancel()
        job = nil
        session = nil
        error = "Stopped. Your draft is still here."
    }

    private func send() {
        guard job == nil else { return }
        typing = false
        let prompt = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        let id = UUID()
        requestID = id
        error = ""
        job = Task { @MainActor in
            defer { if requestID == id { job = nil } }
            do {
                try Task.checkCancellation()
                let answer: String
                if brain == .phone, #available(iOS 26.0, *) {
                    let model = (session as? LanguageModelSession) ?? LanguageModelSession(instructions:"Respond with text only. No web access or actions.")
                    session = model
                    answer = try await model.respond(to:prompt).content
                } else {
                    var text = prompt
                    for turn in turns.reversed() {
                        let expanded = "User: " + turn.question + "\nAssistant: " + turn.answer + "\nUser: " + text
                        let request = DesktopRequest(action:"privateChat", scene:expanded)
                        guard expanded.utf16.count <= 4000, try JSONEncoder().encode(request).count <= 4068 else { break }
                        text = expanded
                    }
                    answer = try await brain.answer(text)
                }
                try Task.checkCancellation()
                guard id == requestID else { return }
                turns.append(Turn(question:prompt,answer:answer,model:brain))
                draft = ""
                AccessibilityNotification.Announcement("Reply ready from " + brain.rawValue).post()
            } catch {
                if id == requestID {
                    session = nil
                    self.error = (error as? WritingError)?.errorDescription ?? "No reply from \(brain.rawValue). Check availability or shorten your message."
                }
            }
        }
    }
}
