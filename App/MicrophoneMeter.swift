import AVFoundation
import Foundation

// Keep filter state on the tap queue. Only four scalar levels cross to the UI.
private final class LevelWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var bass = 0.0, body = 0.0
    private var peak = SIMD4<Double>.zero
    private var last = ProcessInfo.processInfo.systemUptime
    private var previous = SIMD4<Double>.zero
    private var updated = false

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let rate = buffer.format.sampleRate
        let low = 1 - exp(-2 * Double.pi * 160 / rate)
        let upper = 1 - exp(-2 * Double.pi * 2400 / rate)
        var energy = SIMD4<Double>.zero
        for i in 0..<Int(buffer.frameLength) {
            let j = i * buffer.stride
            var x = Double(samples[0][j])
            if buffer.format.channelCount > 1 && !buffer.format.isInterleaved {
                x = (x + Double(samples[1][j])) * 0.5
            }
            guard x.isFinite else { continue }
            bass += low * (x - bass)
            body += upper * (x - body)
            let v = SIMD4(x, bass, body - bass, x - body)
            energy += v * v
        }
        energy /= Double(buffer.frameLength)
        lock.withLock {
            for i in 0..<4 { peak[i] = max(peak[i], energy[i]) }
            updated = true
            last = ProcessInfo.processInfo.systemUptime
        }
    }

    func take() -> [Int]? {
        lock.withLock {
            let age = ProcessInfo.processInfo.systemUptime - last
            guard age < 1.5 else { return nil }
            if updated || age > 0.16 { previous = peak; updated = false }
            peak = .zero
            return (0..<4).map { i in
                let db = 10 * log10(max(previous[i], 1e-9))
                return Int(max(0, min(90, 90 + db)).rounded())
            }
        }
    }
}

@MainActor
final class MicrophoneMeter {
    private let engine = AVAudioEngine()
    private let window = LevelWindow()
    private var installed = false
    private var active = false
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    private var player: AVAudioPlayerNode?
    private var scoped: URL?
    private(set) var ended = false

    func start(file: URL?) async throws {
        if let file {
            if file.startAccessingSecurityScopedResource() { scoped = file }
            let track = try AVAudioFile(forReading: file)
            guard track.length > 0, track.processingFormat.channelCount <= 2 else { throw LinkError.response }
            let session = AVAudioSession.sharedInstance()
            previous = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playback)
            try session.setActive(true)
            active = true
            let node = AVAudioPlayerNode()
            player = node
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: track.processingFormat)
            node.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(window))
            installed = true
            node.scheduleFile(track, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.ended = true }
            }
            try engine.start()
            node.play()
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else { throw LinkError.auth }
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
        active = true
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw LinkError.response }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(window))
        installed = true
        try engine.start()
    }

    nonisolated private static func tap(_ window: LevelWindow) -> AVAudioNodeTapBlock {
        { buffer, _ in window.measure(buffer) }
    }

    func level() -> [Int]? { engine.isRunning ? window.take() : nil }

    func stop() {
        if installed {
            engine.stop()
            if let player { player.removeTap(onBus: 0); player.stop() }
            else { engine.inputNode.removeTap(onBus: 0) }
            installed = false
        }
        let session = AVAudioSession.sharedInstance()
        if active { try? session.setActive(false, options: .notifyOthersOnDeactivation); active = false }
        if let previous {
            try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
            self.previous = nil
        }
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
    }
}
