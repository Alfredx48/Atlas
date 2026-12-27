import Foundation

struct SceneLamp: Identifiable, Codable {
    let id: UUID
    var on: Bool
    var tone: LightLook?
    var brightness: Double?

    init(_ bulb: Bulb) {
        id = bulb.id
        on = bulb.isOn
        tone = bulb.look
        brightness = bulb.brightness
    }

    var fields: LookFields {
        guard on else { return [] }
        var result: LookFields = []
        if tone != nil { result.insert(.tone) }
        if brightness != nil { result.insert(.level) }
        return result
    }

    var settings: LightLook? {
        guard !fields.isEmpty else { return nil }
        var value = tone ?? LightLook()
        if let brightness { value.brightness = brightness }
        return value
    }
}

struct LightScene: Identifiable, Codable {
    var id = UUID()
    var name = ""
    var favorite = true
    var lamps: [SceneLamp]

    static func read() throws -> [LightScene] {
        guard let url = Diagnostics.directory?.appendingPathComponent("scenes.json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Self].self, from: Data(contentsOf: url))
    }

    static func save(_ scenes: [LightScene]) throws {
        guard let url = Diagnostics.directory?.appendingPathComponent("scenes.json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        try JSONEncoder().encode(scenes).write(to: url, options: .atomic)
    }
}

extension LightScene {
    func available(on bulbs: [Bulb]) -> Bool {
        let ids = Set(bulbs.map(\.id))
        return !lamps.isEmpty && lamps.allSatisfy { ids.contains($0.id) }
    }
}
