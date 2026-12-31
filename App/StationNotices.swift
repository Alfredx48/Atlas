import Foundation

struct StationNotices: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: String
        let text: String
        let date: Date
        var expires: Date { date.addingTimeInterval(12 * 3600) }
    }

    private(set) var entries: [Entry] = []
    // Keep the last event identifiers after dismissal. Desktop repeats them every five seconds.
    private var seen: [String: Int64] = [:]

    mutating func removeExpired(now: Date = .now) {
        entries.removeAll { $0.expires <= now }
    }

    mutating func dismiss(_ id: String) {
        entries.removeAll { $0.id == id }
    }

    mutating func post(_ text: String, now: Date = .now) {
        guard !text.isEmpty else { return }
        entries.insert(Entry(id: UUID().uuidString, text: text, date: now), at: 0)
    }

    mutating func receive(_ kind: String, text: String?, milliseconds: Int64?, now: Date = .now) {
        guard let text, let milliseconds, seen[kind] != milliseconds else { return }
        seen[kind] = milliseconds
        let date = min(now, Date(timeIntervalSince1970: Double(milliseconds) / 1000))
        guard now.timeIntervalSince(date) < 12 * 3600 else { return }
        entries.append(Entry(id: UUID().uuidString, text: text, date: date))
        entries.sort { $0.date > $1.date }
    }
}
