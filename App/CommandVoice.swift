import SwiftUI
import UIKit
import AVFoundation
import UserNotifications

// Capture stays in memory. Keep the audio tap off the main actor.
private final class CommandBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Int16]()
    private var heard = false
    private var quiet = 0
    private var residual = 0.0
    private var sum = 0.0
    private var count = 0

    private var envelope = VoiceEnvelope()
    private var blocked = false

    func blockInput(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        blocked = value
        samples.removeAll(keepingCapacity: true)
        envelope = VoiceEnvelope()
        heard = false
        quiet = 0
        residual = 0
        sum = 0
        count = 0
    }

    func meter() -> ([Double], Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (envelope.bars, heard && quiet < 4000)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !blocked else { return }
        for i in 0..<Int(buffer.frameLength) {
            if samples.count >= 128000 { break }
            sum += Double(channel[i * buffer.stride])
            count += 1
            residual += 16000
            if residual >= buffer.format.sampleRate {
                residual -= buffer.format.sampleRate
                let x = min(1.0, max(-1.0, sum / Double(count)))
                envelope.append(x)
                samples.append(Int16(x * 32767).littleEndian)
                sum = 0
                count = 0
                if abs(x) > 0.025 { heard = true; quiet = 0 }
                else { quiet += 1 }
            }
        }
    }

    func take(continuous: Bool) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if continuous && !heard && samples.count > 8000 {
            samples.removeFirst(samples.count - 4800)
            return nil
        }
        guard samples.count >= 128000 || (heard && quiet > 12000) else { return nil }
        defer { samples.removeAll(keepingCapacity: true); heard = false; quiet = 0 }
        return heard ? samples.withUnsafeBytes { Data($0) } : Data()
    }
}

struct CommandVoice: View {
    let link: CommandLink
    let openLighting: (VoiceLighting) -> Void
    @State private var narrator = AVSpeechSynthesizer()
    @State private var previousLights: Set<String>?
    @State private var lightingReview: VoiceLighting?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var continuous = false
    @AppStorage("station.notify") private var notify = false
    @AppStorage("station.openT3") private var openT3 = true
    @State private var pending: PhoneVoice?
    @State private var saving = false
    @State private var active = false
    @State private var reply = "Try “Give me a bright evening vibe”, “Create a sunset scene” or “Surprise me”."
    @State private var processing = false
    @State private var speaking = false
    @State private var levels = VoiceEnvelope().bars
    @State private var listening = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var engine = AVAudioEngine()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    voicePanel
                    Button(active ? "Stop" : "Start listening") {
                        if active { stop() } else { pending = nil; lightingReview = nil; active = true }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .foregroundStyle(.black).disabled(saving)
                    if !reply.isEmpty {
                        let parts = reply.components(separatedBy: " — ")
                        VStack(spacing: 6) {
                            if parts.count > 1 {
                                Text(parts[0]).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(parts.count > 1 ? parts.dropFirst().joined(separator: " — ") : reply)
                                .font(.headline)
                        }.multilineTextAlignment(.center)
                    }
                    if let lightingReview {
                        Button("Review in Lighting AI", systemImage: "sparkles") {
                            stop()
                            openLighting(lightingReview)
                        }
                    }
                    if let request = pending, let enabled = request.enabled {
                        HStack {
                            Button("Cancel") { pending = nil; reply = "No changes made." }
                            Button(enabled ? "Turn on" : "Turn off") {
                                pending = nil
                                saving = true
                                Task { await apply(request, enabled: enabled) }
                            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                        }
                    }
                    Toggle("Listen for “Hey Atlas”", isOn: $continuous).disabled(active || pending != nil || saving)
                    Text(continuous ? "Say “Hey Atlas” and a command together. Speech is sent to your desktop to detect the phrase while this screen is open." : "Speak one command and pause. Recording stops automatically after eight seconds or a pause.")
                    Text("Audio goes through your Pi to your desktop over Tailscale. Atlas doesn’t save recordings.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(24)
            }
            .navigationTitle("Atlas Voice")
            .toolbar { Button("Done") { stop(); dismiss() } }
            .task(id: active) { if active { await run() } }
            .onChange(of: phase) { _, next in if next == .background || (next != .active && listening) { stop() } }
            .onDisappear { stop() }
        }
    }

    private var status: String {
        if processing { return "Processing command…" }
        if listening {
            if speaking { return "Hearing you" }
            return continuous ? "Listening for “Hey Atlas”…" : "Listening…"
        }
        return active ? "Starting microphone…" : "Microphone off"
    }

    private var voicePanel: some View {
        VStack(spacing: 12) {
            ZStack {
                if processing {
                    ProgressView().controlSize(.large).tint(Color.amber)
                } else if listening {
                    if reduceMotion {
                        ProgressView(value: levels.last ?? 0).tint(Color.amber)
                    } else {
                        HStack(spacing: 3) {
                            ForEach(levels.indices, id: \.self) { index in
                                Capsule()
                                    .fill(Color.amber.opacity(0.35 + 0.65 * levels[index]))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 4 + 72 * CGFloat(levels[index]))
                            }
                        }
                        .animation(.linear(duration: 0.032), value: levels)
                    }
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 42)).foregroundStyle(Color.amber)
                }
            }
            .frame(height: 80)
            .accessibilityHidden(true)
            Text(status).font(.subheadline.weight(.semibold)).foregroundStyle(Color.amber)
        }
        .padding(18).frame(maxWidth: .infinity)
        .background(Color.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 22))
    }

    private func describe(_ setting: PhoneVoice.Setting) -> String {
        let value: String
        switch setting {
        case .ready: value = notify ? "on" : "off"
        case .launch: value = openT3 ? "on" : "off"
        case .wake: value = continuous ? "on" : "off"
        case .city:
            let data = UserDefaults.standard.data(forKey: "climate.homeCity") ?? Data()
            value = (try? JSONDecoder().decode(WeatherHome.self, from: data))?.label ?? "unset"
        case .route: value = RouteChoice.saved.rawValue
        case .watch:
            value = UserDefaults.standard.string(forKey: "watchSubscribedClient") == nil ? "unsubscribed" : "subscribed"
        }
        return "\(setting.rawValue) · \(value). \(setting.detail)"
    }

    @MainActor private func apply(_ request: PhoneVoice, enabled: Bool) async {
        defer { saving = false }
        switch request.setting {
        case .ready:
            if enabled {
                let center = UNUserNotificationCenter.current()
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                    reply = "Allow Atlas notifications in iPhone Settings."
                    return
                }
            }
            notify = enabled
        case .launch: openT3 = enabled
        case .wake: continuous = enabled
        default: return
        }
        reply = describe(request.setting)
    }

    private func resetMeter() {
        speaking = false
        processing = false
        levels = VoiceEnvelope().bars
    }

    private func stop() {
        resetMeter()
        active = false
        listening = false
        engine.stop()
        narrator.stopSpeaking(at: .immediate)
    }

    @MainActor private func run() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            reply = "Allow microphone access for Atlas in Settings."
            active = false
            return
        }
        guard !Task.isCancelled, active, phase == .active else { active = false; return }
        let session = AVAudioSession.sharedInstance()
        var installed: AVAudioInputNode?
        defer {
            narrator.stopSpeaking(at: .immediate)
            engine.stop()
            installed?.removeTap(onBus: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            resetMeter()
            listening = false
            active = false
        }
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate >= 16000 else {
                reply = "Microphone unavailable."
                return
            }
            let buffer = CommandBuffer()
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { chunk, _ in buffer.append(chunk) }
            installed = input
            try engine.start()
            listening = true
            reply = ""
            while active && !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(32))
                guard engine.isRunning, phase == .active else { return }
                let meter = buffer.meter()
                levels = meter.0
                speaking = meter.1
                guard let audio = buffer.take(continuous: continuous) else { continue }
                if !continuous { engine.stop(); listening = false }
                if audio.isEmpty { reply = "I didn’t hear a command."; return }
                processing = true
                let result: String = try await link.fetch(continuous ? "listen" : "voice", audio: audio)
                try Task.checkCancellation()
                resetMeter()
                if !result.isEmpty { lightingReview = nil }
                let parts = result.components(separatedBy: " — ")
                if parts.count == 2, let request = PhoneVoice.parse(parts[0], continuous: continuous) {
                    reply = parts[0] + " — " + describe(request.setting)
                    if let enabled = request.enabled {
                        reply += enabled ? " Turn it on?" : " Turn it off?"
                        pending = request
                        return
                    }
                } else if let lighting = VoiceLighting.unhandled(parts, continuous: continuous) {
                    if lighting.action == .review {
                        lightingReview = lighting
                        reply = parts[0] + " — " + parts[1]
                    } else {
                        buffer.blockInput(true)
                        processing = true
                        reply = parts[0] + " — Updating your lights…"
                        let outcome = await VoiceLightingRunner.run(lighting, previous: previousLights)
                        try Task.checkCancellation()
                        guard active, phase == .active else { return }
                        previousLights = outcome.targets
                        reply = parts[0] + " — " + outcome.message
                        if outcome.targets != nil && !UIAccessibility.isVoiceOverRunning {
                            let utterance = AVSpeechUtterance(string: outcome.message)
                            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
                            narrator.speak(utterance)
                            try await Task.sleep(for: .milliseconds(180))
                            while narrator.isSpeaking {
                                try await Task.sleep(for: .milliseconds(60))
                            }
                            try await Task.sleep(for: .milliseconds(250))
                        }
                        buffer.blockInput(false)
                        resetMeter()
                    }
                } else if !result.isEmpty {
                    previousLights = nil
                    reply = result
                }
                if !continuous { return }
            }
        } catch {
            if !Task.isCancelled { reply = "Check the microphone, Tailscale and desktop voice connection." }
        }
    }
}
