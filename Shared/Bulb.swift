import Foundation

struct Bulb: Codable, Identifiable {
    let id: UUID
    var name: String
    var isOn: Bool
    var confirmed: Date
    var look: LightLook?
    var confirmedBrightness: Double?
    var toneOnly: Bool?
    var room: String?
    var controls: LampControls?
    var network: NetworkLight?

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

// Detected GATT read + acknowledged-write support, not a model-name guess.
struct LampControls: Codable, Equatable {
    let brightness: Bool
    let temperature: Bool
    let color: Bool

    var summary: String {
        var names = ["Power"]
        if brightness { names.append("Brightness") }
        if temperature { names.append("White temperature") }
        if color { names.append("Color") }
        return names.joined(separator: " · ")
    }

    func supports(_ look: LightLook, fields: LookFields) -> Bool {
        if fields.contains(.level) && !brightness { return false }
        return !fields.contains(.tone) || (look.white ? temperature : color)
    }
}

extension Bulb {
    mutating func applyConfirmed(tone: LightLook?, level: Double?) {
        if let tone { look = tone }
        if let level { confirmedBrightness = level }
        toneOnly = confirmedBrightness == nil
    }
}

struct NetworkLight: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case wiz = "WiZ", lifx = "LIFX", govee = "Govee", home = "Home Assistant" }
    let kind: Kind
    let host: String
    let entity: String

    var valid: Bool {
        if kind == .home {
            guard let url = URLComponents(string: host), url.scheme == "https",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil, ["","/"].contains(url.path) else { return false }
            return entity.range(of: #"^light\.[a-z0-9_]+$"#, options: .regularExpression) != nil
        }
        return Self.privateAddress(host)
    }

    // Only the desktop transport accepts Tailscale IPv4 addresses.
    static func tailscaleAddress(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        return parts.count == 4 && parts.map { String($0) }.joined(separator: ".") == host &&
            parts[0] == 100 && (64...127).contains(parts[1])
    }

    static func privateAddress(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, parts.map({ String($0) }).joined(separator: ".") == host,
              (1...254).contains(parts[3]) else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) ||
            (parts[0] == 172 && (16...31).contains(parts[1]))
    }
}

// Only the target catalog crosses into the widget. The app owns the connection
// and authenticates commands. Never replace the phone's Bluetooth pairings.
struct ActionCatalog: Codable, Equatable {
    struct Target: Codable, Equatable {
        let id: UUID
        let name: String
        let room: String?
    }
    let targets: [Target]
    let pcScenes: [String]

    private static var file: URL? { Diagnostics.directory?.appendingPathComponent("pc-actions.json") }
    static var remote: Self? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    static var bulbs: [Bulb] {
        guard let remote else { return Bulb.loadAll() }
        return remote.targets.map {
            Bulb(id: $0.id, name: $0.name, isOn: false, confirmed: .distantPast, room: $0.room)
        }
    }
    static func publish(_ value: Self?) throws -> Bool {
        guard let file, remote != value else { return false }
        if let value { try JSONEncoder().encode(value).write(to: file, options: .atomic) }
        else { try FileManager.default.removeItem(at: file) }
        return true
    }
}
