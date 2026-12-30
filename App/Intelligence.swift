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
        var request = DesktopRequest(action:"privateChatModel",target:tag,scene:text)
        request.chatStream = true
        return request
    }

    static func availablePi() async -> Brain? {
        guard let host=DesktopClient.coreHost,let key=DesktopClient.savedKey(for:host),
              let reply=try? await DesktopClient.send(.init(action:"coreChat",scene:"status"),host:host,key:key,allowFallback:false),
              reply.isCore,reply.ai?.ready==true,let name=reply.ai?.model else {return nil}
        return Brain(rawValue:"Pi · "+name)
    }

    func answer(_ text: String, onSnapshot: (@Sendable (String) async -> Void)? = nil) async throws -> String {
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
                var answer = ""
                for try await snapshot in session.streamResponse(to: text) {
                    try Task.checkCancellation()
                    answer = snapshot.content
                    await onSnapshot?(answer)
                }
                guard !answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                    throw WritingError.pi("iPhone returned an empty reply. Try rephrasing.")
                }
                return answer
            }
            throw LinkError.unsupported
        case .desktop, .quick, .detailed:
            guard let host = DesktopClient.desktopHost, let key = DesktopClient.savedKey(for: host) else { throw LinkError.auth }
            var request = chatRequest(text)
            if onSnapshot == nil { request.chatStream = nil }
            guard text.utf16.count <= 4000, try JSONEncoder().encode(request).count <= 4068 else { throw WritingError.length }
            let reply = try await DesktopClient.send(request, host:host, key:key, allowFallback:false, onSnapshot:onSnapshot)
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
    var onPi: (Brain?) -> Void = { _ in }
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
                if !Task.isCancelled {pi=result;probed=true;onPi(result)}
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
    private struct Run {
        let id: UUID
        let turn: UUID
        let task: Task<Void,Never>
        var lastSave: ContinuousClock.Instant?
    }
    @Published private var runs: [UUID:Run] = [:]
    var busy: Bool { runs[thread] != nil }
    var activeTurn: UUID? { runs[thread]?.turn }
    @Published var brain = Brain.phone
    @Published var draft = ""
    @Published var error = ""
    @Published var contextNotes: [UUID:String] = [:]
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
            for (key,run) in runs where !history.turns.contains(where:{ $0.id == run.turn }) {
                run.task.cancel()
                runs[key] = nil
                contextNotes[key] = nil
            }
            persist()
        } else if !storageError.isEmpty { persist() }
    }

    func persist() {
        guard loaded else { return }
        do { try history.save(); storageError = "" }
        catch { storageError = "Couldn’t update chat storage. Unlock your iPhone and retry." }
    }

    func open(_ model: Brain, thread id: UUID? = nil) {
        drafts[thread] = draft.isEmpty ? nil : draft
        brain = model
        selected[model] = id ?? selected[model] ?? history.turns.last(where:{ $0.model == model })?.thread ?? UUID()
        draft = drafts[thread] ?? ""
        error = ""
    }

    func remove(_ id: UUID) {
        runs.removeValue(forKey:id)?.task.cancel()
        contextNotes[id] = nil
        history.turns.removeAll { $0.thread == id }
        drafts[id] = nil
        if selected[brain] == id || thread == id {
            draft = ""
            selected[brain] = UUID()
            error = ""
        }
        persist()
    }

    func checkpoint() {
        if !runs.isEmpty { persist() }
    }

    func stop() {
        guard let run = runs.removeValue(forKey:thread) else { return }
        run.task.cancel()
        contextNotes[thread] = nil
        guard let index = history.turns.firstIndex(where:{ $0.id == run.turn }) else { return }
        history.turns[index].status = .stopped
        history.turns[index].failure = "Stopped."
        persist()
    }

    func send(retry: ChatTurn? = nil, wake: Bool = false) {
        refresh()
        guard !busy, storageError.isEmpty else { return }
        let key = thread
        let model = brain
        let question = retry?.question ?? draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        var turn = retry ?? ChatTurn(thread:key,question:question,answer:"",model:model)
        if let retry {
            guard retry.thread == key, retry.model == model,
                  let i = history.turns.firstIndex(where:{ $0.id == retry.id }),
                  history.turns[i].failure != nil else { return }
            turn = history.turns[i]
            if !turn.answer.isEmpty {
                turn.previous = [turn.previous,turn.answer].compactMap { $0 }.joined(separator:"\n\n")
            }
            turn.answer = ""
            turn.failure = nil
            turn.status = .pending
            history.turns[i] = turn
        } else {
            selected[model] = key
            turn.status = .pending
            history.turns.append(turn)
        }
        persist()
        guard storageError.isEmpty else {
            if let retry, let index = history.turns.firstIndex(where:{ $0.id == retry.id }) {
                history.turns[index] = retry
            } else { history.turns.removeAll { $0.id == turn.id } }
            return
        }
        if retry == nil { draft = ""; drafts[key] = nil }
        error = ""
        saved.remove(key)
        saved.remove(turn.id)
        contextNotes[key] = wake ? "Waiting for Windows…" : nil
        let id = UUID()
        let turnID = turn.id
        let task = Task { @MainActor in
            defer { if runs[key]?.id == id { runs[key] = nil } }
            do {
                try Task.checkCancellation()
                if wake { try await wakeDesktop() }
                try Task.checkCancellation()
                contextNotes[key] = nil
                let prompt = try history.prompt(for:turn) { expanded in
                    guard (!model.isPi || expanded.utf8.count <= 2400), expanded.utf16.count <= 4000 else { return false }
                    return try JSONEncoder().encode(model.chatRequest(expanded)).count <= 4068
                }
                if prompt.limited { contextNotes[key] = "Only part of the conversation fits in this reply." }
                let answer = try await model.answer(prompt.text) { [weak self] snapshot in
                    await self?.update(key,id,snapshot)
                }
                try Task.checkCancellation()
                update(key,id,answer,finished:true)
                if key == thread { AccessibilityNotification.Announcement("Reply ready from " + model.rawValue).post() }
            } catch {
                guard runs[key]?.id == id, let index = history.turns.firstIndex(where:{ $0.id == turnID }) else { return }
                contextNotes[key] = nil
                history.turns[index].status = .failed
                let reason: String
                if let message = (error as? LocalizedError)?.errorDescription, !(error is LinkError) {
                    reason = message
                } else if model == .phone {
                    reason = "iPhone couldn’t finish the reply. Check Apple Intelligence or rephrase the question."
                } else {
                    reason = "Lost contact with \(model.rawValue). Check the connection and pairing."
                }
                history.turns[index].failure = reason
                persist()
            }
        }
        runs[key] = Run(id:id,turn:turnID,task:task)
    }

    private func update(_ key: UUID, _ id: UUID, _ text: String, finished: Bool = false) {
        guard let run = runs[key], run.id == id,
              let index = history.turns.firstIndex(where:{ $0.id == run.turn }) else { return }
        history.turns[index].answer = text
        if finished { history.turns[index].status = nil }
        // Checkpoint the first token and terminal states immediately. Bound
        // full-history writes during fast bursts of tokens.
        let now = ContinuousClock.now
        if finished || run.lastSave.map({ now - $0 >= .milliseconds(500) }) ?? true {
            runs[key]?.lastSave = now
            persist()
        }
    }

    private func wakeDesktop() async throws {
        guard let core=DesktopClient.coreHost,let coreKey=DesktopClient.savedKey(for:core),
              let pc=DesktopClient.desktopHost,let key=DesktopClient.savedKey(for:pc) else { throw LinkError.auth }
        let wake=try await DesktopClient.send(.init(action:"wakePC"),host:core,key:coreKey,allowFallback:false)
        guard wake.isCore,wake.message.hasPrefix("Wake packet sent") else { throw WritingError.pi("Couldn’t wake Desktop. Check Atlas Core.") }
        let deadline=ContinuousClock.now.advanced(by:.seconds(90))
        while ContinuousClock.now<deadline {
            try await Task.sleep(for:.seconds(4))
            if let result=try? await DesktopClient.send(.init(action:"station",scene:"status"),host:pc,key:key,allowFallback:false),
               !result.isCore,(try? JSONDecoder().decode(Station.Snapshot.self,from:Data(result.message.utf8))) != nil { return }
        }
        throw WritingError.pi("Desktop didn’t confirm it was awake.")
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
    @State private var following = true
    @State private var fallback: Brain?
    let connect: () -> Void
    let lights: () -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        ProcessingChoice(brain:Binding(get:{ chat.brain },set:{ chat.open($0) }),onPi:{ fallback = $0 })
                        Text("Each exchange stays on this iPhone for 24 hours. Notes stay until you delete them.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if !chat.storageError.isEmpty {
                            Text(chat.storageError).foregroundStyle(.orange)
                            Button("Retry",action:chat.refresh)
                        }
                        if chat.brain != .phone && chat.brain.availability != nil {
                            Button("Connection settings",action:connect)
                        }
                        if chat.turns.isEmpty {
                            OrbitBanner(caption:"Private session",title:"Ask Atlas",detail:"Ask a question or draft a message. No tools or web access. Each model has its own conversations.")
                        }
                        ForEach(chat.turns) { turn in
                            message(turn)
                        }
                        if chat.turns.count > 1 {
                            Button(chat.saved.contains(chat.thread) ? "Chat saved to Workspace" : "Save entire chat to Notes") {
                                chat.saveNote(chat.turns)
                            }.disabled(chat.saved.contains(chat.thread) || chat.busy)
                        }
                        if let note = chat.contextNotes[chat.thread] { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        if !chat.error.isEmpty { Text(chat.error).foregroundStyle(.orange) }
                        Color.clear.frame(height:1).id("end")
                    }.padding(20)
                }
                .onScrollPhaseChange { _, phase, context in
                    if phase == .tracking || phase == .interacting { following = false }
                    if phase == .idle {
                        let g = context.geometry
                        following = g.visibleRect.maxY >= g.contentSize.height - 32
                    }
                }
                .onChange(of:chat.thread, initial:true) { following = true; proxy.scrollTo("end",anchor:.bottom) }
                .onChange(of:chat.activeTurn) {
                    if chat.busy { following = true }
                    if following { proxy.scrollTo("end",anchor:.bottom) }
                }
                .onScrollGeometryChange(for:CGSize.self) { $0.contentSize } action: { _,_ in
                    if following { proxy.scrollTo("end",anchor:.bottom) }
                }
            }
            .background(Color.midnight)
            .navigationTitle("Intelligence")
            .toolbar {
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Done") { typing = false } }
                ToolbarItemGroup(placement:.topBarTrailing) {
                Button(action:lights) { Image(systemName:"lightbulb") }.accessibilityLabel("Lighting assistant")
                Button { typing = false; chat.refresh(); showingHistory = true } label: { Image(systemName:"clock.arrow.circlepath") }
                    .accessibilityLabel("Chat history")
                Menu {
                    Button("New chat",systemImage:"square.and.pencil") { chat.open(chat.brain,thread:UUID()) }
                    Button("Delete chat",systemImage:"trash",role:.destructive) { deleting = true }
                        .disabled(chat.turns.isEmpty && chat.draft.isEmpty)
                } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("Chat options")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.bottom) {
                HStack {
                    TextField("Message Atlas",text:$chat.draft,prompt:Text("Ask").foregroundColor(.white.opacity(0.75)),axis:.vertical)
                        .focused($typing).lineLimit(1...6).padding(12).background(Color.midnight,in:RoundedRectangle(cornerRadius:18))
                        .overlay(RoundedRectangle(cornerRadius:18).stroke(.white.opacity(0.34)))

                    Button {
                        if chat.busy { chat.stop() } else { chat.send() }
                    } label: {
                        Image(systemName:chat.busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.largeTitle).frame(minWidth:48,minHeight:48)
                    }.accessibilityLabel(chat.busy ? "Stop" : "Send to " + chat.brain.rawValue)
                        .disabled(!chat.busy && (chat.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || chat.brain.availability != nil || !chat.storageError.isEmpty))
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
        }
    }

    private func message(_ turn: ChatTurn) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text("You").font(.caption.bold()).foregroundStyle(.secondary)
            Text(turn.question).bold()
            Text(turn.model.rawValue).font(.caption.bold()).foregroundStyle(Color.amber)
            if let previous = turn.previous {
                DisclosureGroup("Earlier partial reply") { Text(verbatim: previous).textSelection(.enabled) }
            }
            if turn.status == .pending && turn.answer.isEmpty {
                ProgressView("Thinking…")
            } else if !turn.answer.isEmpty {
                ChatMarkdown(source:turn.answer).equatable()
            }
            if let failure = turn.failure {
                Text(failure).foregroundStyle(.orange)
                Button("Try again") { chat.send(retry:turn) }.disabled(chat.busy)
                if turn.status == .failed && turn.model.tag != nil && DesktopClient.coreHost != nil && DesktopClient.desktopHost != nil {
                    if let fallback {
                        Button("Try on " + fallback.rawValue) {
                            chat.open(fallback,thread:UUID())
                            chat.draft = turn.question
                            chat.send()
                        }.disabled(chat.busy)
                    }
                    Button("Wake desktop and retry") { chat.send(retry:turn,wake:true) }.disabled(chat.busy)
                }
            }
            Text("Expires \(turn.expires,style:.relative)").font(.caption).foregroundStyle(.secondary)
            Button { chat.saveNote([turn]) } label: {
                Label(chat.saved.contains(turn.id) ? "Saved to Workspace" : "Save to Notes",systemImage:chat.saved.contains(turn.id) ? "checkmark" : "note.text.badge.plus")
            }.disabled(chat.saved.contains(turn.id) || turn.status == .pending).frame(minHeight:44)
        }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.ink,in:RoundedRectangle(cornerRadius:22))
    }
}
