import Foundation

@main struct VoiceEnvelopeTests {
    static func main() {
        var meter = VoiceEnvelope()
        func push(_ value: Double, _ count: Int = 512) {
            for _ in 0..<count { meter.append(value) }
        }
        push(0)
        precondition(meter.bars.allSatisfy { $0 == 0 })
        push(0.01, 511)
        precondition(meter.bars.last == 0)
        push(0.01, 1)
        let soft = meter.bars.last!
        push(-0.1)
        let loud = meter.bars.last!
        precondition(soft > 0 && soft < loud && loud <= 1)
        push(1)
        precondition(meter.bars.suffix(3).elementsEqual([soft, loud, 1]))
        push(0, 512 * VoiceEnvelope.width)
        precondition(meter.bars.count == VoiceEnvelope.width && meter.bars.allSatisfy { $0 == 0 })
        print("Live meter silence, cadence, level, clipping and decay passed")
    }
}
