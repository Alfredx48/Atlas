import Foundation

/// Main-queue barrier for one group command. No waiting once every bulb is ready.
/// A late arrival or retry after release writes immediately.
final class PowerBatch {
    private var pending: Set<UUID>
    private var writes: [UUID: () -> Void] = [:]
    private var released = false
    private var timer: DispatchWorkItem?
    private let maxWait: TimeInterval
    private let measured: (Int, Double) -> Void

    init(ids: [UUID], maxWait: TimeInterval = 1.5, measured: @escaping (Int, Double) -> Void) {
        pending = Set(ids)
        self.maxWait = maxWait
        self.measured = measured
    }

    func ready(_ id: UUID, write: @escaping () -> Void) {
        guard !released else { write(); return }
        guard pending.remove(id) != nil else { return }
        writes[id] = write
        if pending.isEmpty { release() }
        else if timer == nil {
            let timeout = DispatchWorkItem { [weak self] in self?.release() }
            timer = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + maxWait, execute: timeout)
        }
    }

    func reconnecting(_ id: UUID) {
        guard !released else { return }
        writes[id] = nil
        pending.insert(id)
    }

    func finished(_ id: UUID) {
        guard !released else { return }
        writes[id] = nil
        pending.remove(id)
        if pending.isEmpty { release() }
    }

    private func release() {
        guard !released else { return }
        released = true
        timer?.cancel()
        let jobs = writes
        writes.removeAll()
        guard !jobs.isEmpty else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        for write in jobs.values { write() }
        measured(jobs.count, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }
}
