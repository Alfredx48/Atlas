import SwiftUI
import AVFoundation

// Capture stays in memory. Keep the audio tap off the main actor.
private final class CommandBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Int16]()
    private var heard = false
    private var quiet = 0
    private var residual = 0.0
    private var sum = 0.0
    private var count = 0

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<Int(buffer.frameLength) {
            if samples.count >= 128000 { break }
            sum += Double(channel[i * buffer.stride])
            count += 1
            residual += 16000
            if residual >= buffer.format.sampleRate {
                residual -= buffer.format.sampleRate
                let x = min(1.0, max(-1.0, sum / Double(count)))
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var continuous = false
    @State private var active = false
    @State private var reply = "Try “Room status” or “Turn on the lights”."
    @State private var listening = false
    @State private var engine = AVAudioEngine()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: listening ? "waveform" : "mic.fill")
                        .font(.system(size: 48)).foregroundStyle(Color.amber)
                        .symbolEffect(.pulse, isActive: listening)
                    Text(reply).font(.headline).multilineTextAlignment(.center)
                        .accessibilityLabel(reply)
                    Toggle("Listen for “Hey Atlas”", isOn: $continuous).disabled(active)
                    Text(continuous ? "Say “Hey Atlas” and a command together. Speech is sent to your desktop to detect the phrase while this screen is open." : "Speak one command and pause. Recording stops automatically after eight seconds or a pause.")
                    Button(active ? "Stop" : "Start listening") {
                        if active { stop() } else { active = true }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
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

    private func stop() {
        active = false
        listening = false
        engine.stop()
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
            engine.stop()
            installed?.removeTap(onBus: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            listening = false
            active = false
        }
        do {
            try session.setCategory(.record, mode: .measurement)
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
            reply = continuous ? "Listening for “Hey Atlas”…" : "Listening…"
            while active && !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(100))
                guard engine.isRunning, phase == .active else { return }
                guard let audio = buffer.take(continuous: continuous) else { continue }
                if !continuous { engine.stop(); listening = false }
                if audio.isEmpty { reply = "I didn’t hear a command."; return }
                let result: String = try await link.fetch(continuous ? "listen" : "voice", audio: audio)
                try Task.checkCancellation()
                if !result.isEmpty { reply = result }
                if !continuous { return }
            }
        } catch {
            if !Task.isCancelled { reply = "Check the microphone, Tailscale and desktop voice connection." }
        }
    }
}
