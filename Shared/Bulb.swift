import Foundation

struct Bulb: Codable, Identifiable {
    let id: UUID
    var name: String
    let isOn: Bool
    let confirmed: Date
    var look: LightLook?
    var confirmedBrightness: Double?
    var toneOnly: Bool?
    var room: String?

    var brightness: Double? { confirmedBrightness ?? (toneOnly == true ? nil : look?.brightness) }
    var editorLook: LightLook {
        var draft = look ?? LightLook()
        draft.capturedTone = nil
        draft.brightness = max(1, draft.brightness)
        if let brightness { draft.brightness = max(1, brightness) }
        return draft
    }

    // Only the main app writes, on the main queue. Extensions read atomic snapshots.
    static func loadAll() -> [Bulb] {
        guard let directory = Diagnostics.directory else { return [] }
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: directory.appendingPathComponent("bulbs.json")) {
            return (try? decoder.decode([Bulb].self, from: data)) ?? []
        }
        // Keep the paired bulb when updating from the single-bulb builds.
        if let data = try? Data(contentsOf: directory.appendingPathComponent("bulb.json")),
           let existing = try? decoder.decode(Bulb.self, from: data) { return [existing] }
        return []
    }

    static func save(_ bulbs: [Bulb]) throws {
        guard let directory = Diagnostics.directory else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(bulbs).write(to: directory.appendingPathComponent("bulbs.json"), options: .atomic)
    }
}

enum PowerAction: String { case on, off, toggle }

extension Bulb {
    func belongs(to scope: String) -> Bool {
        if scope == "all" || scope == "lamp:" + id.uuidString { return true }
        guard let room, !room.isEmpty else { return false }
        return scope == "room:" + room
    }
}
