import Foundation

struct Bulb: Codable {
    let id: UUID
    let name: String
    let isOn: Bool
    let confirmed: Date

    static var file: URL {
        get throws {
            guard let directory = Diagnostics.directory else { throw CocoaError(.fileNoSuchFile) }
            return directory.appendingPathComponent("bulb.json")
        }
    }

    static func load() -> Bulb? {
        try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func save() throws {
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}
