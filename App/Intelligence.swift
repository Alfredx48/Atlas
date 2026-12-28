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
            guard let host = DesktopClient.desktopHost, DesktopClient.savedKey(for:host) != nil else {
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

@MainActor final class Conversation: ObservableObject {
    struct Turn: Identifiable {
        let id = UUID()
        let question, answer: String
        let model: Brain
    }
    @Published var session: AnyObject?
    @Published var requestID = UUID()
    @Published var brain = Brain.phone
    @Published var draft = ""
    @Published var turns: [Turn] = []
    @Published var error = ""
    @Published var job: Task<Void,Never>?
    @Published var contextNote = ""
}

struct Intelligence: View {
    @EnvironmentObject private var chat: Conversation
    @FocusState private var typing: Bool
    let connect: () -> Void
    let lights: () -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        ProcessingChoice(brain:$chat.brain).disabled(chat.job != nil)
                        if chat.brain == .desktop && chat.brain.availability != nil {
                            Button("Connection settings",action:connect)
                        }
                        if chat.turns.isEmpty && chat.job == nil {
                            OrbitBanner(caption:"Private session",title:"Ask Atlas",detail:"Ask a question or draft a message. No tools or web access. Switching models starts a fresh chat.")
                        }
                        ForEach(chat.turns) { turn in
                            VStack(alignment:.leading,spacing:12) {
                                Text("You").font(.caption.bold()).foregroundStyle(.secondary)
                                Text(turn.question).bold()
                                Text(turn.model.rawValue).font(.caption.bold()).foregroundStyle(Color.amber)
                                Text(turn.answer).fontDesign(.default).textSelection(.enabled)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.ink,in:RoundedRectangle(cornerRadius:22))
                        }
                        if chat.job != nil {

                            ProgressView("Thinking on " + chat.brain.rawValue + "…")
                            Button("Stop",action:stop).frame(minHeight:44)
                        }
                        if !chat.contextNote.isEmpty { Text(chat.contextNote).font(.footnote).foregroundStyle(.secondary) }
                        if !chat.error.isEmpty { Text(chat.error).foregroundStyle(.orange) }
                        Color.clear.frame(height:1).id("end")
                    }.padding(20)
                }.onChange(of:chat.job != nil) { proxy.scrollTo("end") }.onChange(of:chat.turns.count) { proxy.scrollTo("end") }
            }
            .background(Color.midnight)
            .navigationTitle("Intelligence")
            .toolbar {
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Done") { typing = false } }
                ToolbarItemGroup(placement:.topBarTrailing) {
                Button(action:lights) { Image(systemName:"lightbulb") }.accessibilityLabel("Lighting assistant")
                Button("Clear") { chat.turns = []; chat.session = nil; chat.contextNote = ""; chat.draft = ""; chat.error = "" }.disabled(chat.job != nil || chat.turns.isEmpty && chat.draft.isEmpty)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.bottom) {
                HStack {
                    TextField("Message Atlas",text:$chat.draft,prompt:Text("Ask").foregroundColor(.white.opacity(0.75)),axis:.vertical)
                        .focused($typing).lineLimit(1...6).padding(12).background(Color.midnight,in:RoundedRectangle(cornerRadius:18))
                        .overlay(RoundedRectangle(cornerRadius:18).stroke(.white.opacity(0.34)))
                        .disabled(chat.job != nil)
                    Button(action:send) {
                        Image(systemName:"arrow.up.circle.fill").font(.largeTitle).frame(minWidth:48,minHeight:48)
                    }.accessibilityLabel("Send to " + chat.brain.rawValue)
                        .disabled(chat.job != nil || chat.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || chat.brain.availability != nil)
                }.padding(.horizontal).padding(.vertical,10).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:24)).padding(.horizontal,12).padding(.bottom,8)
            }
            .onChange(of:chat.brain) { chat.turns = []; chat.session = nil; chat.contextNote = ""; chat.error = "" }
            .onDisappear { if chat.job != nil { stop() } }
        }
    }

    private func stop() {
        chat.requestID = UUID()
        chat.job?.cancel()
        chat.job = nil
        chat.session = nil
        if chat.brain == .phone && !chat.turns.isEmpty { chat.contextNote = "The next reply starts fresh. Earlier messages are for reference." }
        chat.error = "Stopped. Your draft is still here."
    }

    private func send() {
        guard chat.job == nil else { return }
        typing = false
        let prompt = chat.draft.trimmingCharacters(in:.whitespacesAndNewlines)
        let id = UUID()
        chat.requestID = id
        chat.error = ""
        chat.job = Task { @MainActor in
            defer { if chat.requestID == id { chat.job = nil } }
            do {
                try Task.checkCancellation()
                let answer: String
                if chat.brain == .phone, #available(iOS 26.0, *) {
                    let model = (chat.session as? LanguageModelSession) ?? LanguageModelSession(instructions:"Respond with text only. No web access or actions.")
                    chat.session = model
                    answer = try await model.respond(to:prompt).content
                } else {
                    var text = prompt
                    var included = false
                    for turn in chat.turns.reversed() {
                        let expanded = "User: " + turn.question + "\nAssistant: " + turn.answer + (included ? "\n" : "\nUser: ") + text
                        let request = DesktopRequest(action:"privateChat", scene:expanded)
                        guard expanded.utf16.count <= 4000, try JSONEncoder().encode(request).count <= 4068 else { chat.contextNote = "Only recent messages fit in this reply."; break }
                        text = expanded
                        included = true
                    }
                    answer = try await chat.brain.answer(text)
                }
                try Task.checkCancellation()
                guard id == chat.requestID else { return }
                chat.turns.append(Conversation.Turn(question:prompt,answer:answer,model:chat.brain))
                chat.draft = ""
                AccessibilityNotification.Announcement("Reply ready from " + chat.brain.rawValue).post()
            } catch let failure {
                if id == chat.requestID {
                    chat.session = nil
                    if chat.brain == .phone && !chat.turns.isEmpty { chat.contextNote = "The next reply starts fresh. Earlier messages are for reference." }
                    chat.error = (failure as? WritingError)?.errorDescription ?? "No reply from \(chat.brain.rawValue). Check availability or shorten your message."
                }
            }
        }
    }
}
