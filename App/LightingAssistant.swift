import SwiftUI
import WidgetKit
import AppIntents

struct LightingAssistant: View {
    @ObservedObject var hue: HueController
    @Binding var scenes: [LightScene]
    @Environment(\.dismiss) private var dismiss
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
    @State private var applying = false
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
                    if host.isEmpty {
                        Text("Pair your Windows PC under Connection in Glowharp first.")
                    } else if lights.isEmpty && !working {
                        Button("Reconnect to PC") { job = Task { await load() } }
                    }
                } footer: {
                    Text("Previews use your paired PC, even in Phone mode. Nothing changes until you tap Apply.")
                }
                if !lights.isEmpty {
                    Button { shows = true } label: { Label("Light shows and TV sync", systemImage: "play.rectangle") }.disabled(working || applying)
                    inputs.disabled(working || applying)
                    if working { ProgressView("Preparing preview…") }
                    if let draft { review(draft) }
                } else if working { ProgressView("Checking PC…") }
                if !message.isEmpty { Section { Text(message).foregroundStyle(Color.amber) } }
            }
            .navigationTitle("Lighting assistant").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(applying) }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
            }
            .interactiveDismissDisabled(applying)
            .task { if !host.isEmpty && lights.isEmpty { await load() } }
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
                job = Task { await preview() }
            } label: {
                Label("Preview", systemImage: "sparkles").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                .disabled((mode != "Recommend" && trimmed.isEmpty) || trimmed.utf16.count > 400 || selected.isEmpty || selected.count > 16)
        } footer: {
            if trimmed.utf16.count > 400 { Text("Shorten the request to 400 characters.") }
            else if selected.count > 16 { Text("Select one light or up to 16 lights in total.") }
            else if mode == "Recommend" { Text("Uses the time and last known lamp settings on your PC.") }
            else { Text(selected.map(\.name).joined(separator: " · ")) }
        }
        .onChange(of: mode) { reset() }
        .onChange(of: target) { reset() }
        .onChange(of: prompt) { reset() }
    }

    private func review(_ plan: LightScene) -> some View {
        Section("Review changes") {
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
            if pcProposal != nil {
                Text("Some lights aren’t matched on this phone. Apply this preview through your PC or match lights in Connection to save a phone scene.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(pcProposal == nil ? "Apply changes" : "Apply via PC") {
                applying = true
                Task {
                    defer { applying = false }
                    if let proposal = pcProposal {
                        let pc = HueController.pc
                        guard !pc.busy, !pc.draining, pc.desktopHost == host, !hue.busy, !hue.draining else {
                            message = "PC changed or busy. Try another preview."
                            return
                        }
                        let request = DesktopRequest(action: "apply", changes: proposal.changes)
                        let ok = await pc.performPC(request, count: proposal.changes.count)
                        message = ok ? "Changes confirmed by PC." : pc.message
                        return
                    }
                    guard plan.available(on: hue.bulbs), !hue.busy, !hue.draining else {
                        message = "Lights changed or busy. Try another preview."
                        return
                    }
                    if await hue.run(.on, scene: plan) { message = "Changes confirmed." }
                    else { message = hue.message.isEmpty ? "Refresh your lights before trying again." : hue.message }
                }
            }.disabled(hue.busy)
            if pcProposal == nil {
                TextField("Scene name", text: $name)
                Button("Save as scene on iPhone") { save(plan) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scenes.contains { $0.id == plan.id })
            }
        }.disabled(applying)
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
        guard let key = DesktopClient.savedKey() else { throw LinkError.auth }
        let reply = try await DesktopClient.send(request, host: host, key: key)
        try Task.checkCancellation()
        return reply
    }

    private func load() async {
        working = true
        defer { working = false }
        do {
            let reply = try await send(DesktopRequest(action: "list"))
            lights = reply.lamps
            message = lights.isEmpty ? "Add lamps in Glowharp on Windows first." : ""
        } catch { message = "Unlock your phone and check Windows Glowharp and your network or Tailscale connection." }
    }

    private func preview() async {
        reset()
        working = true
        defer { working = false }
        let query = AssistantQuery(mode: mode, prompt: trimmed, targets: selected.map(\.id))
        do {
            let response = try await send(DesktopRequest(action: "preview", assistant: query))
            guard let proposal = response.proposal else {
                message = response.message.contains("Unsupported") ? "Update Glowharp on Windows to use the assistant." : response.message
                return
            }
            guard query.targets.allSatisfy({ key in response.lamps.contains { $0.id == key } }) else {
                message = "The light list changed. Reopen the assistant."
                return
            }
            do {
                let reviewed = try proposal.review(targets: query.targets, bulbs: hue.bulbs, links: .saved,
                                                   desktop: response.lamps)
                palette = proposal
                pcProposal = reviewed.viaPC ? proposal : nil
                draft = reviewed.plan
                name = proposal.title
            } catch { message = "The preview contained invalid lights or settings. Try another preview." }
        } catch { message = "Preview unavailable. Check your connection and Ollama on Windows." }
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
