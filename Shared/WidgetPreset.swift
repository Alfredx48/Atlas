import Foundation

/// Stable recipe IDs, ordered so the smaller grids keep the signature looks.
enum WidgetPreset: String, CaseIterable {
    case custom = "Custom"
    case everyday = "Everyday"
    case morning = "Morning Light"
    case focus = "Focus"
    case garden = "Secret Garden"
    case coast = "Ocean Air"
    case sunset = "Golden Hour"
    case dinner = "Dinner Party"
    case cinema = "Movie Night"
    case arcade = "Neon Arcade"
    case sleep = "Wind Down"

    private var recipes: [Int] {
        switch self {
        case .custom: return []
        case .everyday: return [24, 6, 32, 30, 56, 67, 119, 25, 34, 102, 46, 109, 152, 94, 33]
        case .morning: return [54, 114, 80, 24, 116, 67, 83, 74, 79, 81, 82, 115, 118, 52, 44]
        case .focus: return [129, 130, 6, 131, 132, 133, 30, 29, 25, 34, 99, 101, 50, 106, 118]
        case .garden: return [56, 55, 75, 58, 85, 84, 54, 74, 86, 87, 88, 116, 136, 175, 12]
        case .coast: return [65, 67, 90, 49, 93, 66, 89, 53, 64, 68, 91, 155, 189, 190, 191]
        case .sunset: return [0, 48, 60, 45, 61, 78, 1, 44, 57, 59, 72, 76, 79, 81, 154]
        case .dinner: return [94, 95, 109, 96, 97, 111, 98, 100, 110, 112, 113, 134, 139, 143, 31]
        case .cinema: return [119, 121, 123, 120, 122, 36, 149, 73, 92, 109, 113, 138, 151, 167, 182]
        case .arcade: return [144, 162, 178, 145, 146, 147, 148, 152, 160, 170, 172, 173, 179, 181, 188]
        case .sleep: return [108, 125, 128, 124, 126, 127, 103, 33, 37, 98, 113, 123, 189, 192, 193]
        }
    }

    /// nil preserves the widget's own actions or the app's per-size layout.
    func actions(capacity: Int) -> [String]? {
        guard self != .custom, capacity > 0 else { return nil }
        return ["toggle"] + recipes.prefix(capacity - 1).map { "recipe:\($0)" }
    }
}

enum BrightnessAction {
    static func settings(_ id: String, scope: String, bulbs: [Bulb]) -> [UUID: LightLook] {
        guard id.hasPrefix("level:"), let level = Int(id.dropFirst(6)), (1...100).contains(level) else { return [:] }
        let look = LightLook(brightness: Double(level))
        return bulbs.reduce(into: [:]) { settings, bulb in
            if bulb.belongs(to: scope) { settings[bulb.id] = look }
        }
    }
}
