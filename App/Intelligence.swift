import SwiftUI
import FoundationModels

extension Brain {
    var availability: String? {
        switch self {
        case .tiny, .small, .medium:
            guard let host=DesktopClient.coreHost, DesktopClient.savedKey(for:host) != nil else {return "Pair Atlas Core first."}
            return nil
        case .phone:
            if #available(iOS 26.0, *) {
                if case .available = SystemLanguageModel.default.availability { return nil }
                return "On-device AI unavailable. Check Apple Intelligence settings and model download."
            }
            return "On-device AI requires iOS 26 or later."
        case .desktop, .quick, .detailed:
            guard let host = DesktopClient.desktopHost, DesktopClient.savedKey(for:host) != nil else {
                return "Pair Atlas Desktop in More → Connection."
            }
            return nil
        }
    }

    func chatRequest(_ text: String) -> DesktopRequest {
        if isPi {return .init(action:"coreChat",target:text,scene:"ask")}
        return DesktopRequest(action:"privateChatModel",target:tag,scene:text)
    }

    static func availablePi() async -> Brain? {
        guard let host=DesktopClient.coreHost,let key=DesktopClient.savedKey(for:host),
              let reply=try? await DesktopClient.send(.init(action:"coreChat",scene:"status"),host:host,key:key,allowFallback:false),
              reply.isCore,reply.ai?.ready==true,let name=reply.ai?.model else {return nil}
        return Brain(rawValue:"Pi · "+name)
    }

    func answer(_ text: String) async throws -> String {
        switch self {
        case .tiny,.small,.medium:
            guard text.utf8.count<=2400,try JSONEncoder().encode(chatRequest(text)).count<=4068 else {throw WritingError.pi("Shorten your question for Atlas Core.")}
            guard let host=DesktopClient.coreHost,let key=DesktopClient.savedKey(for:host),
                  await Brain.availablePi()==self else {throw WritingError.pi("This Pi model is unavailable.")}
            var request=chatRequest(text)
            var retries=0
            let deadline=ContinuousClock.now.advanced(by:.seconds(100))
            while ContinuousClock.now<deadline {
                try Task.checkCancellation()
                let result:DesktopState
                do { result=try await DesktopClient.send(request,host:host,key:key,allowFallback:false) }
                catch {
                    guard request.scene=="result",retries<2 else {throw error}
                    retries+=1
                    try await Task.sleep(for:.seconds(2))
                    continue
                }
                if request.scene=="result",result.ai?.error==nil,result.ai?.job != request.target {throw LinkError.response}
                guard result.isCore,let ai=result.ai,ai.ready,let name=ai.model,"Pi · "+name==rawValue else {
                    throw WritingError.pi(result.ai?.error != nil ? result.message : "Check the model on Atlas Core.")
                }
                if ai.pending==false {
                    guard let answer=result.chatText,!answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw LinkError.response}
                    return answer
                }
                guard let job=ai.job,ai.pending==true else {throw LinkError.response}
                request = .init(action:"coreChat",target:job,scene:"result")
                try await Task.sleep(for:.milliseconds(1500))
            }
            throw WritingError.pi("Atlas Core took too long. Try a shorter question.")
        case .phone:
            if #available(iOS 26.0, *) {
                let session = LanguageModelSession(instructions: "Answer or edit text. You cannot take actions or access devices. Be concise.")
                return try await session.respond(to: text).content
            }
            throw LinkError.unsupported
        case .desktop, .quick, .detailed:
            guard let host = DesktopClient.desktopHost, let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
            let request = chatRequest(text)
            guard text.utf16.count <= 4000, try JSONEncoder().encode(request).count <= 4068 else { throw WritingError.length }
            let reply = try await DesktopClient.send(request, host:host, key:key, allowFallback:false)
            guard let answer = reply.chatText, !answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw WritingError.desktop }
            return answer
        }
    }
}

enum WritingError: LocalizedError {
    case length, desktop, pi(String)
    var errorDescription: String? {
        switch self {
        case .pi(let message): return message
        case .length: return "Too long for Desktop. Shorten the text or choose iPhone."
        case .desktop: return "Update Atlas Desktop and check the local Ollama model."
        }
    }
}

struct ProcessingChoice: View {
    @Binding var brain: Brain
    @Environment(\.scenePhase) private var phase
    @State private var probed=false
    @State private var pi:Brain?
    @State private var lastDesktop = Brain.desktop
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("Process on",selection:Binding(get:{brain.isPi ? 2 : brain == .phone ? 0 : 1},set:{choice in
                if brain.tag != nil {lastDesktop=brain}
                if choice==0 {brain = .phone}
                else if choice==1 {brain=lastDesktop}
                else if let pi {brain=pi}
            })) {
                Text("iPhone").tag(0)
                Text("Desktop").tag(1)
                if pi != nil || brain.isPi {Text("Pi").tag(2)}
            }.pickerStyle(.segmented).task(id:phase) {
                guard phase == .active else {return}
                probed=false
                let result=await Brain.availablePi()
                if !Task.isCancelled {pi=result;probed=true}
            }
            if probed && brain.isPi && pi != brain {Text("This Pi model is offline or has changed.").font(.footnote)}
            if brain.tag != nil {
                Picker("Ollama model",selection:$brain) {
                    Text("Quick · 2B").tag(Brain.quick)
                    Text("Balanced · 4B").tag(Brain.desktop)
                    Text("Detailed · 9B").tag(Brain.detailed)
                }.pickerStyle(.menu)
                Text(brain.role).font(.footnote).foregroundStyle(.secondary)
            }
            Label(brain == .phone ? brain.role : brain.rawValue,systemImage:"lock.fill")
                .font(.footnote.weight(.medium)).foregroundStyle(Color.amber)
            if let reason = brain.availability { Text(reason).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

@MainActor final class Conversation: ObservableObject {
    @Published var requestID = UUID()
    @Published var brain = Brain.phone
    @Published var draft = ""
    @Published var error = ""
    @Published var job: Task<Void,Never>?
    @Published var contextNote = ""
    @Published var storageError = ""
    @Published var history = ChatHistory(folder:URL.applicationSupportDirectory.appending(path:"PrivateChats",directoryHint:.isDirectory))
    @Published private var selected: [Brain:UUID] = [:]
    @Published var saved: Set<UUID> = []
    private var drafts: [UUID:String] = [:]
    private var loaded = false

    var thread: UUID { selected[brain] ?? history.turns.last(where:{ $0.model == brain })?.thread ?? empty }
    private let empty = UUID()
    var turns: [ChatTurn] { history.messages(thread,model:brain) }

    init() { refresh() }

    func refresh() {
        if !loaded {
            do {
                try history.load()
                loaded = true
                storageError = ""
                if let last = history.turns.last { brain = last.model }
                selected[brain] = thread
            } catch {
                storageError = "Can’t open chat history. Unlock your iPhone and retry."
                return
            }
        }
        if history.turns.contains(where:{ $0.expires <= Date() }) {
            _ = history.prune()
            persist()
        } else if !storageError.isEmpty { persist() }
    }

    func persist() {
        guard loaded else { return }
        do { try history.save(); storageError = "" }
        catch { storageError = "Couldn’t update chat storage. Unlock your iPhone and retry." }
    }

    func open(_ model: Brain, thread id: UUID? = nil) {
        guard job == nil else { return }
        drafts[thread] = draft.isEmpty ? nil : draft
        brain = model
        selected[model] = id ?? selected[model] ?? history.turns.last(where:{ $0.model == model })?.thread ?? UUID()
        draft = drafts[thread] ?? ""
        error = ""
        contextNote = ""
    }

    func remove(_ id: UUID) {
        history.turns.removeAll { $0.thread == id }
        drafts[id] = nil
        if selected[brain] == id || thread == id {
            draft = ""
            selected[brain] = UUID()
            contextNote = ""
            error = ""
        }
        persist()
    }

    func append(question: String, answer: String) {
        let id = thread
        selected[brain] = id
        saved.remove(id)
        history.turns.append(ChatTurn(thread:id,question:question,answer:answer,model:brain))
        draft = ""
        drafts[id] = nil
        persist()
    }

    func saveNote(_ messages: [ChatTurn]) {
        let valid = messages.filter { $0.expires > Date() }
        guard let last = valid.last else { refresh(); return }
        do {
            try Memo(text:valid.map(\.transcript).joined(separator:"\n\n———\n\n"),fromChat:true).save()
            saved.insert(valid.count == 1 ? last.id : last.thread)
            AccessibilityNotification.Announcement("Saved to Workspace").post()
        } catch { self.error = "Couldn’t save the note. Unlock your phone and try again." }
    }
}

struct Intelligence: View {
    @EnvironmentObject private var chat: Conversation
    @FocusState private var typing: Bool
    @State private var showingHistory = false
    @State private var deleting = false
    @State private var fallback:Brain?
    @State private var wakeOffered=false
    let connect: () -> Void
    let lights: () -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        ProcessingChoice(brain:Binding(get:{ chat.brain },set:{ chat.open($0) })).disabled(chat.job != nil)
                        Text("Each exchange stays on this iPhone for 24 hours. Notes stay until you delete them.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if !chat.storageError.isEmpty {
                            Text(chat.storageError).foregroundStyle(.orange)
                            Button("Retry",action:chat.refresh)
                        }
                        if chat.brain != .phone && chat.brain.availability != nil {
                            Button("Connection settings",action:connect)
                        }
                        if chat.turns.isEmpty && chat.job == nil {
                            OrbitBanner(caption:"Private session",title:"Ask Atlas",detail:"Ask a question or draft a message. No tools or web access. Each model has its own conversations.")
                        }
                        ForEach(chat.turns) { turn in
                            VStack(alignment:.leading,spacing:12) {
                                Text("You").font(.caption.bold()).foregroundStyle(.secondary)
                                Text(turn.question).bold()
                                Text(turn.model.rawValue).font(.caption.bold()).foregroundStyle(Color.amber)
                                Text(turn.answer).fontDesign(.default).textSelection(.enabled)
                                Text("Expires \(turn.expires,style:.relative)").font(.caption).foregroundStyle(.secondary)
                                Button { chat.saveNote([turn]) } label: {
                                    Label(chat.saved.contains(turn.id) ? "Saved to Workspace" : "Save to Notes",systemImage:chat.saved.contains(turn.id) ? "checkmark" : "note.text.badge.plus")
                                }.disabled(chat.saved.contains(turn.id)).frame(minHeight:44)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.ink,in:RoundedRectangle(cornerRadius:22))
                        }
                        if chat.turns.count > 1 {
                            Button(chat.saved.contains(chat.thread) ? "Chat saved to Workspace" : "Save entire chat to Notes") {
                                chat.saveNote(chat.turns)
                            }.disabled(chat.saved.contains(chat.thread))
                        }
                        if chat.job != nil {

                            ProgressView("Thinking on " + chat.brain.rawValue + "…")
                            Button("Stop",action:stop).frame(minHeight:44)
                        }
                        if !chat.contextNote.isEmpty { Text(chat.contextNote).font(.footnote).foregroundStyle(.secondary) }
                        if !chat.error.isEmpty {
                            Text(chat.error).foregroundStyle(.orange)
                            if wakeOffered && !chat.draft.isEmpty && chat.brain.tag != nil && chat.job==nil && DesktopClient.coreHost != nil && DesktopClient.desktopHost != nil {
                                Button("Wake desktop and retry",action:wakeAndRetry)
                                if let fallback {
                                    Button("Try on " + fallback.rawValue) {
                                        let question=chat.draft
                                        chat.open(fallback,thread:UUID())
                                        chat.draft=question
                                        send()
                                    }
                                }
                            }
                        }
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
                Button { typing = false; chat.refresh(); showingHistory = true } label: { Image(systemName:"clock.arrow.circlepath") }
                    .accessibilityLabel("Chat history").disabled(chat.job != nil)
                Menu {
                    Button("New chat",systemImage:"square.and.pencil") { chat.open(chat.brain,thread:UUID()) }
                    Button("Delete chat",systemImage:"trash",role:.destructive) { deleting = true }
                        .disabled(chat.turns.isEmpty && chat.draft.isEmpty)
                } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("Chat options").disabled(chat.job != nil)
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
                        .disabled(chat.job != nil || chat.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || chat.brain.availability != nil || !chat.storageError.isEmpty)
                }.padding(.horizontal).padding(.vertical,10).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:24)).padding(.horizontal,12).padding(.bottom,8)
            }
            .confirmationDialog("Delete this conversation? Saved notes will stay in Workspace.",isPresented:$deleting,titleVisibility:.visible) {
                Button("Delete chat",role:.destructive) { chat.remove(chat.thread) }
            }
            .sheet(isPresented:$showingHistory) {
                NavigationStack {
                    List {
                        if chat.history.recent.isEmpty { Text("No conversations from the last 24 hours.") }
                        ForEach(chat.history.recent) { turn in
                            Button { chat.open(turn.model,thread:turn.thread); showingHistory = false } label: {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(turn.question).lineLimit(2).foregroundStyle(.primary)
                                    Text(turn.model.rawValue).font(.subheadline)
                                    Text(turn.created,style:.relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }.listRowBackground(Color.ink)
                        }
                    }.scrollContentBackground(.hidden).background(Color.midnight)
                    .navigationTitle("Last 24 hours")
                    .toolbar { Button("Done") { showingHistory = false } }
                }
            }
            .onAppear { chat.refresh() }
            .onDisappear { if chat.job != nil { stop() } }
        }
    }

    private func wakeAndRetry() {
        guard chat.job==nil,let core=DesktopClient.coreHost,let coreKey=DesktopClient.savedKey(for:core),
              let pc=DesktopClient.desktopHost,let key=DesktopClient.savedKey(for:pc) else {chat.error="Check your pairings.";return}
        let id=UUID()
        chat.requestID=id
        chat.error=""
        chat.contextNote="Waiting for Windows…"
        chat.job=Task { @MainActor in
            do {
                let wake=try await DesktopClient.send(.init(action:"wakePC"),host:core,key:coreKey,allowFallback:false)
                guard id==chat.requestID else {return}
                guard wake.isCore,wake.message.hasPrefix("Wake packet sent") else {
                    chat.contextNote=""
                    chat.error=wake.isCore ? wake.message : "Check your Atlas Core pairing."
                    chat.job=nil
                    return
                }
                let deadline=ContinuousClock.now.advanced(by:.seconds(90))
                while ContinuousClock.now<deadline {
                    try await Task.sleep(for:.seconds(4))
                    guard chat.requestID==id else {return}
                    if let result=try? await DesktopClient.send(.init(action:"station",scene:"status"),host:pc,key:key,allowFallback:false),
                       !result.isCore,(try? JSONDecoder().decode(Station.Snapshot.self,from:Data(result.message.utf8))) != nil,chat.requestID==id {
                        chat.job=nil
                        send()
                        return
                    }
                }
            } catch {}
            guard chat.requestID==id else {return}
            chat.contextNote=""
            chat.error="Desktop didn’t confirm it was awake. Your draft is still here."
            chat.job=nil
        }
    }

    private func stop() {
        chat.requestID = UUID()
        chat.job?.cancel()
        chat.contextNote=""
        wakeOffered=false
        chat.job = nil
        chat.error = "Stopped. Your draft is still here."
    }

    private func send() {
        guard chat.job == nil, chat.storageError.isEmpty else { return }
        typing = false
        fallback=nil
        wakeOffered=false
        let prompt = chat.draft.trimmingCharacters(in:.whitespacesAndNewlines)
        let id = UUID()
        chat.requestID = id
        chat.error = ""
        chat.job = Task { @MainActor in
            defer { if chat.requestID == id { chat.job = nil } }
            do {
                try Task.checkCancellation()
                chat.refresh()
                guard chat.storageError.isEmpty else { return }
                let brain = chat.brain
                var text = prompt
                var included = false
                chat.contextNote = ""
                for turn in chat.turns.reversed() {
                    let expanded = "User: " + turn.question + "\nAssistant: " + turn.answer + (included ? "\n" : "\nUser: ") + text
                    guard (!brain.isPi || expanded.utf8.count<=2400),expanded.utf16.count <= 4000, try JSONEncoder().encode(brain.chatRequest(expanded)).count <= 4068 else {
                        chat.contextNote = "Only recent messages fit in this reply."
                        break
                    }
                    text = expanded
                    included = true
                }
                let answer = try await brain.answer(text)
                try Task.checkCancellation()
                guard id == chat.requestID else { return }
                chat.append(question:prompt,answer:answer)
                AccessibilityNotification.Announcement("Reply ready from " + chat.brain.rawValue).post()
            } catch let failure {
                if id == chat.requestID {
                    if chat.brain.tag != nil && !(failure is WritingError) {
                        let choice=await Brain.availablePi()
                        guard id==chat.requestID else {return}
                        wakeOffered=true
                        fallback=choice
                    }
                    guard id==chat.requestID else {return}
                    chat.error = (failure as? WritingError)?.errorDescription ?? "No reply from \(chat.brain.rawValue). Check availability or shorten your message."
                }
            }
        }
    }
}
