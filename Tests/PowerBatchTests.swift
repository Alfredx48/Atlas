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
        print("Power batch checks passed")
    }
}
