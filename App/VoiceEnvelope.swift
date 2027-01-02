import Foundation

// One 32 ms RMS level per bar from the same 16 kHz samples sent for recognition.
struct VoiceEnvelope {
    static let width = 44
    private(set) var levels = Array(repeating: 0.0, count: width)
    private(set) var position = 0
    private var energy = 0.0
    private var frames = 0

    mutating func append(_ sample: Double) {
        energy += sample * sample
        frames += 1
        guard frames == 512 else { return }
        let db = 10 * log10(max(energy / Double(frames), 1e-10))
        levels[position] = min(1, max(0, (db + 60) / 48))
        position = (position + 1) % Self.width
        frames = 0
        energy = 0
    }

    var bars: [Double] { Array(levels[position...]) + Array(levels[..<position]) }
}
