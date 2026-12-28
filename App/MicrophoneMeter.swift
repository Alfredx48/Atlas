import AVFoundation
import Foundation

// Retain only the strongest short RMS reading since the last lighting update.
private final class LevelWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0
    private var last = 0.0

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var energy: Float = 0
        for i in 0..<Int(buffer.frameLength) {
            let sample = samples[i * buffer.stride]
            energy += sample * sample
        }
        let rms = sqrt(energy / Float(buffer.frameLength))
        guard rms.isFinite else { return }
        lock.withLock {
            peak = max(peak, rms)
            last = ProcessInfo.processInfo.systemUptime
        }
    }

    func take() -> Int? {
        lock.withLock {
            guard ProcessInfo.processInfo.systemUptime - last < 1.5 else { return nil }
            defer { peak = 0 }
            // Encode -90...0 dB as 0...90, without retaining samples.
            let db = 20.0 * log10(max(Double(peak), 0.00001))
            return Int(max(0.0, min(90.0, 90.0 + db)).rounded())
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

    func start() async throws {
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

    func level() -> Int? { engine.isRunning ? window.take() : nil }

    func stop() {
        if installed {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        let session = AVAudioSession.sharedInstance()
        if active { try? session.setActive(false, options: .notifyOthersOnDeactivation); active = false }
        if let previous {
            try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
            self.previous = nil
        }
    }
}
