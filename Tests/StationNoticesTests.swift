import Foundation

@main struct StationNoticesTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 100000)
        var feed = StationNotices()
        feed.post("Queued", now: now)
        feed.receive("power", text: "Windows error 5", milliseconds: 100001000, now: now.addingTimeInterval(2))
        precondition(feed.entries.map(\.text) == ["Windows error 5", "Queued"])
        feed.dismiss(feed.entries[0].id)
        feed = try JSONDecoder().decode(StationNotices.self, from: JSONEncoder().encode(feed))
        feed.receive("power", text: "Windows error 5", milliseconds: 100001000, now: now.addingTimeInterval(5))
        precondition(feed.entries.count == 1)
        feed.receive("power", text: "Windows error 5", milliseconds: 100006000, now: now.addingTimeInterval(6))
        feed.removeExpired(now: now.addingTimeInterval(43199))
        precondition(feed.entries.count == 2)
        feed.removeExpired(now: now.addingTimeInterval(43200))
        precondition(feed.entries.map(\.text) == ["Windows error 5"])
        feed.removeExpired(now: now.addingTimeInterval(43206))
        feed.receive("script", text: "Old", milliseconds: 100000000, now: now.addingTimeInterval(43206))
        precondition(feed.entries.isEmpty)
    }
}
