import SwiftUI
import UIKit

struct AtlasSpeaker: View {
    var lightingFirst = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var nearby = NearbySpeakers()
    @State private var owner = SpeakerKeychain.read()
    @State private var useCore = false
    @State private var pairing = false
    @State private var confirmForget = false
    private var standalone: Bool { !useCore && owner != nil }
    private var setup: Bool { pairing || (owner == nil && DesktopClient.coreHost == nil) }

    @State private var state: SpeakerState?
    @State private var lamps: [DesktopState.Lamp] = []
    @State private var edit: SpeakerLighting?
    @State private var volume = 15
    @State private var boot = 15
    @State private var remoteDraft: Int?
    @State private var remoteWarning: String?
    @State private var editingVolume = false
    @State private var editingBoot = false
    @State private var sending = false
    @State private var reading = false
    @State private var revision = 0
    @State private var problem: String?
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if setup {
                        SpeakerPairing(nearby: nearby) { linked, reply in
                            reset()
                            owner = linked
                            useCore = false
                            pairing = false
                            if let result = reply.speaker {
                                state = result
                                lamps = reply.lamps
                                edit = SpeakerLighting(result)
                                volume = result.volume
                                boot = result.startupVolume
                                notice = "Paired. Open Spotify and choose Atlas Speaker."
                            }
                        }
                        if pairing { Button("Cancel pairing") { pairing = false } }
                    } else {
                        destination
                        controls
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.midnight)
            .navigationTitle("Atlas Speaker")
            .toolbar { Button("Done") { dismiss() }.disabled(sending) }
            .interactiveDismissDisabled(sending)
            .onChange(of: phase, initial: true) { _, next in nearby.active(next == .active) }
            .onDisappear { nearby.active(false) }
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await refresh()
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
            .confirmationDialog("Forget this speaker?", isPresented: $confirmForget) {
                Button("Remove from this iPhone", role: .destructive) {
                    do {
                        try SpeakerKeychain.forget()
                        reset()
                        owner = nil
                        useCore = false
                    } catch { problem = "Couldn’t remove the saved key. Unlock your phone and try again." }
                }
            } message: {
                Text("Your Pi will keep playing. To reconnect this iPhone, scan the pairing code again.")
            }
        }.fontDesign(.rounded).tint(Color.amber)
    }

    private var destination: some View {
        HStack {
            Text(standalone ? "Paired Pi · Home Wi-Fi" : "Atlas Core")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Menu {
                if owner != nil, DesktopClient.coreHost != nil {
                    Button(standalone ? "Use Atlas Core" : "Use paired Pi") {
                        reset()
                        useCore.toggle()
                        Task { await refresh() }
                    }
                }
                Button(owner == nil ? "Pair a Pi" : "Pair a different Pi") {
                    revision += 1
                    pairing = true
                }
                if owner != nil {
                    Button("Forget paired Pi", role: .destructive) { confirmForget = true }
                }
            } label: {
                Label("Connection", systemImage: "wifi")
            }.disabled(sending)
        }
    }

    private func reset() {
        revision += 1
        state = nil
        edit = nil
        lamps = []
        editingVolume = false
        editingBoot = false
        remoteDraft = nil
        remoteWarning = nil
        problem = nil
        notice = nil
    }

    @ViewBuilder private var controls: some View {
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Button("Try again") { Task { await refresh() } }
        }
        if let state {
            status(state)
            if lightingFirst { lighting(state); playback(state) }
            else { playback(state); lighting(state) }
        } else if problem == nil {
            ProgressView("Connecting…")
        }
        if owner == nil {
            Button("Pair a Pi speaker") {
                revision += 1
                pairing = true
            }.disabled(sending)
        }
    }

    private func status(_ value: SpeakerState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(value.connected ? "Connected" : "Disconnected", systemImage: "hifispeaker.2.fill")
                    .foregroundStyle(Color.amber)
                Spacer()
                if sending { ProgressView() }
                else if !value.connected {
                    Button("Reconnect") { send(SpeakerChange(reconnect: true)) }
                }
            }
            Text(value.playing ? "Spotify playing" : "Waiting for Spotify").font(.headline)
            if let error = value.error, !error.isEmpty { Text(error).foregroundStyle(.orange) }
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func playback(_ value: SpeakerState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pi volume").font(.headline)
                Spacer()
                Button(value.muted ? "Unmute" : "Mute") { send(SpeakerChange(muted: !value.muted)) }
            }
            Text("\(volume)%").font(.largeTitle.bold()).monospacedDigit()
            Slider(value: number($volume), in: 0...100, step: 1) { active in
                editingVolume = active
                if !active { send(SpeakerChange(volume: volume)) }
            }.accessibilityLabel("Pi volume")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))]) {
                ForEach([15,25,50,75], id: \.self) { preset in
                    Button("\(preset)%") {
                        volume = preset
                        send(SpeakerChange(volume: preset))
                    }.buttonStyle(.bordered).frame(minHeight: 44)
                }
            }
            Text("Spotify also controls loudness. Desktop USB volume stays separate.")
                .font(.footnote).foregroundStyle(.secondary)
            Divider()
            if !standalone, let profile = value.profile {
                spotifyEQ(profile)
                Divider()
            }
            Stepper("Startup volume · \(boot)%", value: $boot, in: 1...100)
                .onChange(of: boot) { _, new in editingBoot = new != state?.startupVolume }
            Button("Save startup volume") { send(SpeakerChange(startupVolume: boot)) }
                .disabled(boot == value.startupVolume)
            Divider()
            remoteControls(value)
        }.disabled(sending).speakerPanel()
    }

    private func spotifyEQ(_ profile: SpotifyEQ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Spotify EQ", systemImage: "slider.horizontal.3").font(.headline)
            Picker("Spotify EQ", selection: Binding(
                get: { profile },
                set: { choice in
                    if choice != profile { send(SpeakerChange(spotifyEQ: choice)) }
                }
            )) {
                Text("Classic").tag(SpotifyEQ.classic)
                Text("Dynamic").tag(SpotifyEQ.dynamic)
            }
            .pickerStyle(.segmented)
            .disabled(editingVolume)
            Text(profile == .dynamic
                 ? "Above 70% Spotify volume, Dynamic eases bass and treble boosts to keep vocals clear."
                 : "Classic keeps your original tuning at every Spotify volume.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func remoteControls(_ value: SpeakerState) -> some View {
        if let preset = value.remoteVolume, let active = value.remoteActive {
            Label(standalone ? "Spotify starting volume" : (active ? "Remote session active" : "Remote playback"), systemImage: "antenna.radiowaves.left.and.right")
                .font(.headline)
            Stepper("Starting volume · \(remoteDraft ?? preset)%", value: Binding(
                get: { remoteDraft ?? preset },
                set: { remoteDraft = $0 == preset ? nil : $0 }
            ), in: 1...100)
            if let draft = remoteDraft {
                Button("Save starting volume") { send(SpeakerChange(remoteVolume: draft)) }
                Button("Cancel edit") { remoteDraft = nil }
            }
            Text(standalone
                ? "Start here on home Wi-Fi to set a quiet volume before Spotify opens. Adjustments last across tracks. Playing directly from Spotify skips this step."
                : "Start here before playing in Spotify. Each new session resets Pi volume. Adjustments last across tracks. Starting directly in Spotify skips this step.")
                .font(.footnote).foregroundStyle(.secondary)
            if value.muted {
                Text("The speaker will stay muted until you unmute it.").font(.footnote)
            }
            Button(active ? "New session at \(preset)%" : (standalone ? "Open Spotify at \(preset)%" : "Start remote session at \(preset)%")) {
                send(SpeakerChange(startRemote: true))
            }.buttonStyle(.borderedProminent)
                .disabled(!value.connected || remoteDraft != nil || editingVolume)
            if active {
                Button("End session and restore home volume") { send(SpeakerChange(endRemote: true)) }
                    .disabled(value.playing)
                if value.playing { Text("Pause Spotify before ending the session.").font(.footnote) }
            }
            if let remoteWarning { Text(remoteWarning).foregroundStyle(.orange).font(.footnote) }
        } else {
            Text("Update Atlas Core to use remote starting volume.").font(.footnote)
        }
    }

    @ViewBuilder private func lighting(_ value: SpeakerState) -> some View {
        if lamps.isEmpty && !value.sync {
            Label("Light Sync", systemImage: "lightbulb.2").font(.headline)
            Text(standalone ? "Add compatible Hue lights during Pi setup to sync them with Spotify. You can play music without lights." : "Add lights in Atlas Core to sync them with Spotify.")
                .font(.footnote).foregroundStyle(.secondary)
        } else if let draft = edit {
            let available = Set(lamps.map(\.id))
            let supportsDelay = standalone && value.lightDelayMs != nil
            let change = draft.change(available: available, supportsDelay: supportsDelay)
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Automatic Light Sync", isOn: field(\.enabled, draft)).font(.headline)
                Text("Follow bass and beats on the Pi. Restore the previous lighting when playback stops.")
                    .font(.footnote).foregroundStyle(.secondary)
                if draft.enabled {
                    ForEach(lamps) { lamp in
                        Toggle(lamp.name, isOn: Binding(get: { draft.targets.contains(lamp.id) }, set: { on in
                            if on { edit?.targets.insert(lamp.id) } else { edit?.targets.remove(lamp.id) }
                        }))
                    }
                    if change == nil { Text("Select at least one available light.").foregroundStyle(.orange) }
                    lightSlider("Brightness limit", field(\.brightness, draft))
                    lightSlider("Beat sensitivity", field(\.sensitivity, draft))
                    if supportsDelay {
                        LabeledContent("Light delay", value: "\(draft.lightDelayMs) ms")
                        Slider(value: number(field(\.lightDelayMs, draft)), in: 0...1000, step: 25)
                            .accessibilityLabel("Light delay")
                            .accessibilityValue("\(draft.lightDelayMs) milliseconds")
                        Text("If Bluetooth audio arrives after the lights flash, increase the delay until they match.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("Palette").font(.headline)
                    ForEach(0..<3, id: \.self) { index in
                        ColorPicker("Color \(index + 1)", selection: Binding(get: {
                            color(draft.palette[index])
                        }, set: { selected in
                            let rgb = selected.resolve(in: EnvironmentValues())
                            let bytes = [rgb.red, rgb.green, rgb.blue].map { Int((max(0, min(1, $0)) * 255).rounded()) }
                            edit?.palette[index] = bytes.map { String(format: "%02X", $0) }.joined()
                        }), supportsOpacity: false)
                    }
                }
                if draft != SpeakerLighting(value) {
                    Button("Apply lighting") { if let change { send(change) } }
                        .buttonStyle(.borderedProminent).disabled(change == nil)
                    Button("Discard changes") { edit = SpeakerLighting(value) }
                } else if value.sync {
                    Button("Stop sync") { send(SpeakerChange(sync: false)) }
                }
            }.disabled(sending).speakerPanel()
        }
    }

    private func field<T>(_ key: WritableKeyPath<SpeakerLighting,T>, _ draft: SpeakerLighting) -> Binding<T> {
        Binding(get: { draft[keyPath: key] }, set: { edit?[keyPath: key] = $0 })
    }

    private func color(_ hex: String) -> Color {
        let rgb = Int(hex, radix: 16) ?? 0
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    private func number(_ value: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
    }

    private func lightSlider(_ title: String, _ value: Binding<Int>) -> some View {
        VStack {
            LabeledContent(title, value: "\(value.wrappedValue)%")
            Slider(value: number(value), in: 1...100, step: 1).accessibilityLabel(title)
        }
    }

    private func send(_ change: SpeakerChange) {
        guard !sending else { return }
        sending = true
        revision += 1
        notice = nil
        Task {
            await exchange(change)
            sending = false
        }
    }

    private func refresh() async {
        guard !setup, !sending, !reading else { return }
        reading = true
        defer { reading = false }
        await exchange(nil)
    }

    private func exchange(_ change: SpeakerChange?) async {
        let current = revision
        let expected = state?.remoteVolume
        do {
            let reply: DesktopState
            if standalone, let owner {
                let (result, verified) = try await DesktopClient.speaker(change, owner: owner, nearby: nearby.addresses(for: owner))
                guard current == revision, !Task.isCancelled else { return }
                if verified != owner {
                    try SpeakerKeychain.save(verified)
                    self.owner = verified
                }
                reply = result
            } else {
                guard let host = DesktopClient.coreHost, let key = DesktopClient.savedKey(for: host) else {
                    problem = "Pair a Pi speaker or connect Atlas Core in Connection settings."
                    return
                }
                reply = try await DesktopClient.send(DesktopRequest(action: "speaker", speaker: change),
                                                     host: host, key: key, allowFallback: false)
            }
            guard current == revision, !Task.isCancelled else { return }
            guard (standalone ? reply.controllerKind == "atlas-speaker" : reply.isCore), let result = reply.speaker, result.valid else {
                problem = reply.error ?? "This controller needs the Atlas Speaker update and owner access."
                state = nil
                return
            }
            let failure = reply.error ?? result.error
            if edit == nil || edit == state.map(SpeakerLighting.init) || (change?.sync != nil && failure == nil) {
                edit = SpeakerLighting(result)
            }
            if !editingVolume { volume = result.volume }
            if !editingBoot || (change?.startupVolume != nil && failure == nil) {
                boot = result.startupVolume
                editingBoot = false
            }
            lamps = reply.lamps
            state = result
            problem = reply.error == result.error ? nil : reply.error
            if change != nil && failure == nil {
                notice = standalone ? nil : reply.message
            } else if result.connected && result.playing { notice = nil }
            if let requested = change?.spotifyEQ, failure == nil {
                notice = result.profile == requested ? nil : "Atlas Core didn’t confirm the EQ change."
            }
            if let saved = change?.remoteVolume, result.remoteVolume == saved, failure == nil {
                remoteDraft = nil
            }
            if change?.startRemote == true {
                guard failure == nil, let expected, result.confirmsRemoteStart(expected: expected) else {
                    remoteWarning = "Starting volume wasn’t confirmed. Spotify was not opened."
                    return
                }
                remoteWarning = nil
                guard phase == .active, let url = URL(string: "spotify:") else { return }
                let opened = await UIApplication.shared.open(url, options: [:])
                if !opened { remoteWarning = "Volume set. Open Spotify and select Atlas Speaker." }
            } else if change?.endRemote == true && result.remoteActive == false {
                remoteWarning = nil
            }
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            problem = standalone
                ? "Couldn’t reach your Pi. Join your home Wi-Fi and allow Local Network in Settings → Apps → Atlas."
                : "Couldn’t reach Atlas Core. Check Wi-Fi or Tailscale and try again."
            state = nil
        }
    }
}

private extension View {
    func speakerPanel() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 22))
    }
}
