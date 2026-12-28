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
            guard let host = DesktopClient.desktopHost, DesktopClient.savedKey(for: host) != nil else {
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
            guard try JSONEncoder().encode(request).count <= 4068 else { throw WritingError.length }
            let reply = try await DesktopClient.send(request, host:host, key:key, allowFallback:false)
            guard let answer = reply.chatText, !answer.isEmpty else { throw WritingError.desktop }
            return answer
        }
    }
}

enum WritingError: LocalizedError {
    case length, desktop
    var errorDescription: String? {
        switch self {
        case .length: return "Too long for Desktop. Shorten the text or choose iPhone."
        case .desktop: return "Check Atlas Desktop and the local Ollama model."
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
            Label(brain == .phone ? "On this iPhone · Apple Intelligence" : "Paired PC · Ollama · Qwen 3.5 4B",systemImage:"lock.fill")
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
    @State private var brain = Brain.phone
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
                        if turns.isEmpty {
                            OrbitBanner(caption:"Private session",title:"Ask Atlas",detail:"Ask a question or draft a message. No tools or web access. Switching models starts a fresh chat.")
                        }
                        ForEach(turns) { turn in
                            VStack(alignment:.leading,spacing:12) {
                                Text(turn.question).bold()
                                Text(turn.model.rawValue).font(.caption.bold()).foregroundStyle(Color.amber)
                                Text(turn.answer).textSelection(.enabled)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.ink,in:RoundedRectangle(cornerRadius:22))
                        }
                        if job != nil { ProgressView("Thinking on " + brain.rawValue + "…") }
                        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                        Color.clear.frame(height:1).id("end")
                    }.padding(20)
                }.onChange(of:turns.count) { proxy.scrollTo("end") }
            }
            .background(Color.midnight)
            .navigationTitle("Intelligence")
            .toolbar {
                Button(action:lights) { Image(systemName:"lightbulb") }.accessibilityLabel("Lighting assistant")
                Button("Clear") { turns = []; draft = ""; error = "" }.disabled(job != nil || turns.isEmpty && draft.isEmpty)
            }
            .safeAreaInset(edge:.bottom) {
                HStack {
                    TextField("Message Atlas",text:$draft,axis:.vertical).lineLimit(1...6).disabled(job != nil)
                    Button(action:send) {
                        Image(systemName:"arrow.up.circle.fill").font(.largeTitle).frame(width:48,height:48)
                    }.accessibilityLabel("Send to " + brain.rawValue)
                        .disabled(job != nil || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || brain.availability != nil)
                }.padding().background(Color.ink)
            }
            .onChange(of:brain) { turns = []; error = "" }
            .onDisappear { job?.cancel() }
        }
    }

    private func send() {
        let prompt = draft
        let context = turns.suffix(2).map { "User: " + $0.question + "\nAssistant: " + $0.answer }.joined(separator:"\n")
        error = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let answer = try await brain.answer(String(context.suffix(600)) + "\nUser: " + prompt)
                try Task.checkCancellation()
                turns.append(Turn(question:prompt,answer:answer,model:brain))
                draft = ""
            } catch {
                if !Task.isCancelled { self.error = (error as? WritingError)?.errorDescription ?? "No reply from \(brain.rawValue). Check availability or shorten your message." }
            }
        }
    }
}
