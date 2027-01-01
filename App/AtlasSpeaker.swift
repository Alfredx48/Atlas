import SwiftUI
import UIKit

struct AtlasSpeaker: View {
    var lightingFirst = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var state: SpeakerState?
    @State private var lamps: [DesktopState.Lamp] = []
    @State private var edit: SpeakerLighting?
    @State private var volume = 15
    @State private var boot = 15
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
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button("Try again") { Task { await refresh() } }
                    }
                    if let state {
                        status(state)
                        if lightingFirst { lighting(state); playback(state) }
                        else { playback(state); lighting(state) }
                    } else if problem == nil {
                        ProgressView("Connecting to Atlas Core…")
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.midnight)
            .navigationTitle("Atlas Speaker")
            .toolbar { Button("Done") { dismiss() }.disabled(sending) }
            .interactiveDismissDisabled(sending)
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await refresh()
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }.fontDesign(.rounded).tint(Color.amber)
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
            Stepper("Startup volume · \(boot)%", value: $boot, in: 1...100)
                .onChange(of: boot) { _, new in editingBoot = new != state?.startupVolume }
            Button("Save startup volume") { send(SpeakerChange(startupVolume: boot)) }
                .disabled(boot == value.startupVolume)
        }.disabled(sending).speakerPanel()
    }

    @ViewBuilder private func lighting(_ value: SpeakerState) -> some View {
        if let draft = edit {
            let available = Set(lamps.map(\.id))
            let change = draft.change(available: available)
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
        guard !sending, !reading else { return }
        reading = true
        defer { reading = false }
        await exchange(nil)
    }

    private func exchange(_ change: SpeakerChange?) async {
        guard let host = DesktopClient.coreHost, let key = DesktopClient.savedKey(for: host) else {
            problem = "Pair Atlas Core in Connection settings first."
            return
        }
        let current = revision
        do {
            let reply = try await DesktopClient.send(DesktopRequest(action: "speaker", speaker: change),
                                                      host: host, key: key, allowFallback: false)
            guard current == revision, !Task.isCancelled else { return }
            guard reply.isCore, let result = reply.speaker, result.valid else {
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
            problem = reply.error
            if change != nil && failure == nil { notice = reply.message }
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            problem = "Couldn’t reach Atlas Core. Check Wi-Fi or Tailscale and try again."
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
