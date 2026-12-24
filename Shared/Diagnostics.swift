import Foundation

enum Diagnostics {
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.alfredx48.lightswitch")
    }

    // Separate files keep the two processes from overwriting each other's events.
    static func log(_ message: String) {
        guard let directory else { return }
        let file = directory.appendingPathComponent("event-\(UUID().uuidString).txt")
        let line = "\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon))) [\(build)] \(message)"
        try? line.write(to: file, atomically: true, encoding: .utf8)
    }

    static func read() -> String {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return "Shared storage unavailable" }
        let events = files.filter { $0.lastPathComponent.hasPrefix("event-") }
            .compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { ($0, url) } }
            .sorted { $0.0 > $1.0 }
        for event in events.dropFirst(200) { try? FileManager.default.removeItem(at: event.1) }
        return events.prefix(200).map { $0.0 }.joined(separator: "\n")
    }
}
