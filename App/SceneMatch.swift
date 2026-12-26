import Foundation

// Bluetooth identifiers belong to each controller. Match the full set of lamp
// readings instead of assuming the PC and phone discovered them in the same order.
struct SceneMatch: Codable {
    struct Reading: Codable {
        let on: Bool
        let level: Int?
        let tone: Data?

        func matches(_ other: Reading) -> Bool {
            guard on == other.on else { return false }
            if !on { return true }
            guard let level, let actual = other.level, abs(level - actual) <= 1,
                  let tone, let measured = other.tone,
                  tone.count == 2 || tone.count == 4 else { return false }
            return LightLook(white: tone.count == 2, capturedTone: tone).accepts(measured, levelOnly: false)
        }
    }

    let key: String
    let name: String
    let readings: [Reading]

    static func readings(_ bulbs: [Bulb]) -> [Reading] {
        bulbs.map { Reading(on: $0.isOn, level: $0.brightness.map { Int($0.rounded()) }, tone: $0.look?.tone) }
    }

    func matches(_ actual: [Reading]) -> Bool {
        guard readings.count == actual.count, !actual.isEmpty else { return false }
        // Assign each reading once, including repeated colors and overlapping tolerances.
        var owner = [Int?](repeating: nil, count: actual.count)
        func assign(_ index: Int, _ seen: inout Set<Int>) -> Bool {
            for i in actual.indices where !seen.contains(i) && readings[index].matches(actual[i]) {
                seen.insert(i)
                if let previous = owner[i], !assign(previous, &seen) { continue }
                owner[i] = index
                return true
            }
            return false
        }
        for index in readings.indices {
            var seen = Set<Int>()
            if !assign(index, &seen) { return false }
        }
        return true
    }

    private static let storageKey = "lastConfirmedGroupScene"
    private static let recipes = GalleryRecipe.all + GalleryRecipe.actionExtras + GalleryRecipe.additions

    // Remember the actual result so custom scenes and rotated palettes can cross modes.
    static func resolve(_ actual: [Reading], applied: (key: String, name: String)? = nil,
                        defaults: UserDefaults = .standard) -> SceneMatch? {
        guard !actual.isEmpty, actual.contains(where: { $0.on }) else { return nil }
        if let applied {
            let scene = Self(key: applied.key, name: applied.name, readings: actual)
            if let data = try? JSONEncoder().encode(scene) { defaults.set(data, forKey: storageKey) }
            return scene
        }
        if let data = defaults.data(forKey: storageKey),
           let last = try? JSONDecoder().decode(Self.self, from: data), last.matches(actual) {
            return last
        }
        guard actual.allSatisfy({ $0.on && $0.level != nil && $0.tone != nil }) else { return nil }
        var result: Self?
        for recipe in recipes where actual.allSatisfy({ abs(($0.level ?? 0) - recipe.percent) <= 1 }) {
            let expected = actual.indices.map { i in
                Reading(on: true, level: recipe.percent, tone: recipe.lampLook(i, count: actual.count).tone)
            }
            let candidate = Self(key: "preset-\(recipe.id)", name: recipe.name, readings: expected)
            if candidate.matches(actual) {
                if result != nil { return nil } // No confirmed selection to break the tie.
                result = candidate
            }
        }
        return result
    }
}
