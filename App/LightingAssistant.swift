import SwiftUI
import WidgetKit
import AppIntents

struct LightingAssistant: View {
    @Environment(\.dismiss) private var closeAssistant
    @ObservedObject var hue: HueController
    @Binding var scenes: [LightScene]
    let connect: () -> Void
    let voice: VoiceLighting?
    @State private var handledVoice = false
    @AppStorage("desktopAddress") private var host = ""
    @State private var mode = "Command"
    @State private var prompt = ""
    @State private var target = ""
    @State private var lights: [DesktopState.Lamp] = []
    @State private var draft: LightScene?
    @State private var pcProposal: AssistantProposal?
    @State private var palette: AssistantProposal?
    @State private var shows = false
    @State private var name = ""
    @State private var message = ""
    @State private var working = false
    @AppStorage(AssistantUndo.storageKey) private var undoData = Data()
    @AppStorage("assistantLastSurprise") private var lastSurprise = ""
    private var restorePoint: AssistantUndo? {
        guard let point = try? JSONDecoder().decode(AssistantUndo.self, from: undoData),
              point.host == host else { return nil }
        return point
    }
    @State private var showPro = false
    @State private var job: Task<Void, Never>?
    @FocusState private var typing: Bool

    private var selected: [DesktopState.Lamp] { lights.filter { target.isEmpty || target == $0.id } }
    private var example: String {
        switch mode {
        case "Scene": return "Neon sunset over the ocean"
        case "Recommend": return "Optional activity, like reading"
        default: return "Set Lamp 1 to 40% and turn off Lamp 2"
        }
    }
    private var trimmed: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Qwen 3.5 4B on Windows", systemImage: "desktopcomputer")
                    if voice != nil && host != DesktopClient.coreHost {
                        Button("Choose Atlas Core", action: connect)
                    } else if DesktopClient.desktopHost == nil {
                        Text("Pair Atlas Desktop under Connection for AI requests. Surprise Me works with Atlas Core alone.")
                        Button("Connection settings",action:connect).disabled(working)
                    } else if lights.isEmpty && !working {
                        Button("Reconnect to controller") { job = Task { await load() } }
                    }
                } footer: {
                    Text("Your selected controller applies changes immediately. Undo restores the last assistant change.")
                }
                .listRowBackground(Color.ink)
                if !lights.isEmpty {
                    Button { shows = true } label: { Label("Light shows and TV sync", systemImage: "play.rectangle") }.disabled(working)
                    inputs.disabled(working)
                    if working { ProgressView("Working on your lights…") }
                    if let point = restorePoint {
                        Button { job = Task { await undo(point) } } label: {
                            Label("Undo last assistant change", systemImage: "arrow.uturn.backward")
                        }.disabled(working)
                    }
                    if let draft { review(draft) }
                } else if working { ProgressView("Checking controller…") }
                if !message.isEmpty { Section { Text(message).foregroundStyle(Color.amber) } }
            }
            .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Lighting assistant").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { closeAssistant() }.disabled(working) }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
            }
            .interactiveDismissDisabled(working)
            .task {
                if let voice, !handledVoice {
                    handledVoice = true
                    mode = voice.mode
                    prompt = voice.prompt
                    guard host == DesktopClient.coreHost else {
                        message = "Select Atlas Core in Devices → Connection to use voice lighting."
                        return
                    }
                    await load()
                    guard !Task.isCancelled, !lights.isEmpty, lights.count <= 16 else { return }
                    switch voice.action {
                    case .run: await execute(surprise: false)
                    case .surprise: await execute(surprise: true)
                    case .undo:
                        if let point = restorePoint { await undo(point) }
                        else { message = "No assistant change to undo on this controller." }
                    case .review: break
                    }
                } else if !host.isEmpty && lights.isEmpty { await load() }
            }
            .onDisappear { job?.cancel() }
            .sheet(isPresented: $shows) { LightShows(host: host, lamps: selected, palette: palette) }
            .sheet(isPresented: $showPro) { ProSheet() }
        }.tint(Color.amber).preferredColorScheme(.dark)
    }

    private var inputs: some View {
        Section {
            Picker("Lights", selection: $target) {
                Text("All lights").tag("")
                ForEach(lights) { lamp in Text(lamp.name).tag(lamp.id) }
            }
            Picker("Mode", selection: $mode) {
                Text("Command").tag("Command")
                Text("Scene").tag("Scene")
                Text("Suggest").tag("Recommend")
            }.pickerStyle(.segmented)
            TextField(example, text: $prompt, axis: .vertical).lineLimit(2...5).focused($typing)
            Button {
                typing = false
                job = Task { await execute(surprise: false) }
            } label: {
                Label("Run now", systemImage: "sparkles").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                .disabled((mode != "Recommend" && trimmed.isEmpty) || trimmed.utf16.count > 400 || selected.isEmpty || selected.count > 16)
            Button {
                typing = false
                job = Task { await execute(surprise: true) }
            } label: {
                Label("Surprise Me", systemImage: "dice").frame(maxWidth: .infinity)
            }.disabled(selected.isEmpty || selected.count > 16)
        } footer: {
            if trimmed.utf16.count > 400 { Text("Shorten the request to 400 characters.") }
            else if selected.count > 16 { Text("Select one light or up to 16 lights in total.") }
            else if mode == "Recommend" { Text("Suggest uses the time and last known settings. An activity is optional.") }
            else if mode == "Scene" { Text("Scene creates a color palette from a mood, place or theme.") }
            else { Text("Command follows specific instructions for power, brightness or color.") }
            Text("Surprise Me picks a random color scene for the selected lights and ignores the prompt.")
        }
        .onChange(of: mode) { reset() }
        .onChange(of: target) { reset() }
        .onChange(of: prompt) { reset() }
    }

    private func review(_ plan: LightScene) -> some View {
        Section(plan.name) {
            ForEach(selected) { light in
                let id = pcProposal == nil ? LampLinks.saved.identity(light.id) : LampLinks.standalone(light.id)
                let lamp = plan.lamps.first { $0.id == id }
                HStack {
                    Circle().fill(lamp?.tone?.color ?? Color.secondary).frame(width: 18, height: 18)
                    Text(light.name)
                    Spacer()
                    Text(description(lamp)).foregroundStyle(.secondary)
                }
            }
            if pcProposal == nil {
                TextField("Scene name", text: $name)
                Button("Save as scene on iPhone") { save(plan) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scenes.contains { $0.id == plan.id })
            }
        }.disabled(working)
    }

    private func description(_ lamp: SceneLamp?) -> String {
        guard let lamp else { return "Unchanged" }
        guard lamp.on else { return "Off" }
        var parts = ["On"]
        if let level = lamp.brightness { parts.append("\(Int(level))%") }
        if let tone = lamp.tone { parts.append(tone.white ? "\(Int(tone.kelvin)) K" : "Color") }
        return parts.joined(separator: " · ")
    }

    private func reset() { draft = nil; palette = nil; pcProposal = nil; message = "" }

    private func send(_ request: DesktopRequest) async throws -> DesktopState {
        let destination = request.action == "preview" ? DesktopClient.desktopHost : host
        guard let destination, let key = DesktopClient.savedKey(for: destination) else { throw LinkError.auth }
        let reply = try await DesktopClient.send(request, host: destination, key: key, allowFallback: voice == nil && request.action != "preview")
        try Task.checkCancellation()
        return reply
    }

    private func load() async {
        working = true
        defer { working = false }
        do {
            let reply = try await send(DesktopRequest(action: "list"))
            lights = reply.lamps
            message = lights.isEmpty ? "Add lamps to your controller first." : ""
        } catch { message = "Unlock your phone and check your controller and network or Tailscale connection." }
    }

    private func apply(_ changes: [String: DesktopRequest.Change]) async -> Bool {
        let pc = HueController.pc
        guard pc.desktopHost == host, !pc.busy, !pc.draining, !hue.busy, !hue.draining else {
            message = "Lights busy. Try again."
            return false
        }
        let ok = await pc.performPC(DesktopRequest(action: "apply", changes: changes), count: changes.count, allowFallback: voice == nil)
        if !ok { message = pc.message.isEmpty ? "Refresh to check your lights." : pc.message }
        return ok
    }

    private func undo(_ point: AssistantUndo) async {
        guard !working, point.host == host else { return }
        working = true
        defer { working = false }
        if await apply(point.changes) {
            undoData = Data()
            reset()
            message = "Previous lighting restored."
        }
    }

    private func execute(surprise: Bool) async {
        guard !working, !Task.isCancelled else { return }
        reset()
        working = true
        defer { working = false }
        let query = AssistantQuery(mode: mode, prompt: trimmed, targets: selected.map(\.id))
        do {
            let proposal: AssistantProposal
            if surprise {
                proposal = try AssistantProposal.surprise(targets: query.targets, excluding: lastSurprise)
            } else {
                guard DesktopClient.desktopHost != nil else {
                    message = "Pair Atlas Desktop for AI requests or use Surprise Me."
                    return
                }
                let response = try await send(DesktopRequest(action: "preview", assistant: query))
                guard let generated = response.proposal else { message = response.message; return }
                proposal = generated
            }
            // Read after generation so Undo captures the state just before dispatch.
            let single = proposal.changes.count == 1 ? proposal.changes.keys.first : nil
            guard proposal.changes.keys.allSatisfy(query.targets.contains) else { throw LinkError.response }
            let before = try await send(DesktopRequest(action: "refresh", target: single))
            guard before.message.hasSuffix(" confirmed"), before.showName == nil else {
                message = before.showName == nil ? "Couldn’t read the lights. Nothing changed." : "Stop the light show first."
                return
            }
            let reviewed = try proposal.review(targets: query.targets, bulbs: hue.bulbs, links: .saved,
                                               desktop: before.lamps)
            let point = try AssistantUndo(host: host, proposal: proposal, readings: before.lamps)
            try Task.checkCancellation()
            let pc = HueController.pc
            guard pc.desktopHost == host, !pc.busy, !pc.draining, !hue.busy, !hue.draining else {
                message = "Lights busy. Try again."
                return
            }
            // A lost reply can follow a partial write. Keep Undo available in that case.
            undoData = try JSONEncoder().encode(point)
            guard await apply(proposal.changes) else { return }
            if surprise { lastSurprise = proposal.title }
            palette = proposal
            pcProposal = reviewed.viaPC ? proposal : nil
            draft = reviewed.plan
            name = proposal.title
            message = "Lights updated."
        } catch { message = "Couldn’t verify the settings. Nothing changed. Check your lamps and PC." }
    }

    private func save(_ plan: LightScene) {
        do {
            var saved = try LightScene.read()
            guard !saved.contains(where: { $0.id == plan.id }) else { return }
            guard ProAccess.canSave(count: saved.count, existing: false, isPro: ProStore.shared.isPro) else {
                showPro = true
                return
            }
            var scene = plan
            scene.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            saved.append(scene)
            try LightScene.save(saved)
            scenes = saved
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
            LightShortcuts.updateAppShortcutParameters()
            message = "Saved to Scenes."
        } catch { message = "Couldn’t save the scene." }
    }
}
