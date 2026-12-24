import Foundation

@main
struct PowerBatchTests {
    static func main() {
        let a = UUID(), b = UUID(), c = UUID()
        var calls: [UUID] = []
        var sizes: [Int] = []
        let group = PowerBatch(ids: [a, b, c]) { n, _ in sizes.append(n) }
        group.ready(a) { calls.append(a) }
        group.ready(b) { calls.append(b) }
        precondition(calls.isEmpty)
        group.ready(c) { calls.append(c) }
        precondition(calls.count == 3 && Set(calls) == [a, b, c] && sizes == [3])

        calls = []
        let retry = PowerBatch(ids: [a, b, c]) { n, _ in sizes.append(n) }
        retry.ready(a) { fatalError("Used a disconnected peripheral") }
        retry.reconnecting(a)
        retry.finished(b)
        retry.ready(c) { calls.append(c) }
        precondition(calls.isEmpty)
        retry.ready(a) { calls.append(a) }
        precondition(Set(calls) == [a, c] && sizes.last == 2)

        calls = []
        let timeout = PowerBatch(ids: [a, b], maxWait: 0.02) { n, _ in sizes.append(n) }
        timeout.ready(b) { calls.append(b) }
        precondition(calls.isEmpty)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(calls == [b])
        timeout.ready(a) { calls.append(a) }
        precondition(calls == [b, a])

        calls = []
        let single = PowerBatch(ids: [a]) { _, _ in }
        single.ready(a) { calls.append(a) }
        precondition(calls == [a])
        var look = LightLook(hue: 0, saturation: 1, brightness: 100)
        precondition(look.level == Data([254]))
        precondition(look.tone.count == 4 && look.tone[1] > 170)
        precondition(look.accepts(look.tone, levelOnly: false))
        precondition(!look.accepts(Data([0,0,0,0]), levelOnly: false))
        look.white = true
        look.kelvin = 2000
        precondition(look.tone == Data([244, 1]))
        look.kelvin = 6500
        precondition(look.tone == Data([154, 0]))
        var edit = LiveEdit(look: look, fields: .tone)
        for percent in 1...100 {
            look.brightness = Double(percent)
            edit.merge(look, changes: .level)
        }
        precondition(edit.fields == .both && edit.look.brightness == 100)
        var level = LiveEdit(look: look, fields: .level)
        look.brightness = 17
        level.merge(look, changes: .level)
        precondition(level.fields == .level && level.look.brightness == 17)
        print("Live edit checks passed")
        print("Color encoding checks passed")
        print("Power batch checks passed")
    }
}
