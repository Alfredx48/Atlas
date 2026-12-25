import Foundation

struct LightLook: Codable, Equatable {
    var hue = 0.08
    var saturation = 0.85
    var kelvin = 3000.0
    var brightness = 80.0
    var white = false
    var capturedTone: Data?

    static func pair(_ value: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }

    var level: Data { Data([UInt8(max(1, min(254, (brightness * 2.54).rounded())))]) }

    var tone: Data {
        if let capturedTone { return capturedTone }
        if white { return Data(Self.pair(Int((1_000_000 / max(2000, min(6500, kelvin))).rounded()))) }
        // HSV at full value -> linear RGB -> Hue wide RGB D65 chromaticity.
        func channel(_ n: Double) -> Double {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            let v = 1 - saturation * max(0, min(k, 4 - k, 1))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let r = channel(5), g = channel(3), b = channel(1)
        let x = 0.664511*r + 0.154324*g + 0.162028*b
        let y = 0.283881*r + 0.668433*g + 0.047685*b
        let z = 0.000088*r + 0.072310*g + 0.986039*b
        let total = x + y + z
        let point = HuePoint(x: x / total, y: y / total).bounded
        return Data(Self.pair(Int(point.x * 65535)) + Self.pair(Int(point.y * 65535)))
    }

    func accepts(_ data: Data, levelOnly: Bool) -> Bool {
        if levelOnly { return data.count == 1 && abs(Int(data.first!) - Int(level.first!)) <= 1 }
        let bytes = Array(data), requested = Array(tone)
        guard bytes.count == requested.count else { return false }
        func word(_ values: [UInt8], _ i: Int) -> Int { Int(values[i]) + 256 * Int(values[i+1]) }
        // Allow small device quantization differences. Reject unrelated color readings.
        return stride(from: 0, to: bytes.count, by: 2).allSatisfy {
            abs(word(bytes, $0) - word(requested, $0)) <= (white ? 2 : 900)
        }
    }
}

struct LookFields: OptionSet {
    let rawValue: Int
    static let tone = Self(rawValue: 1)
    static let level = Self(rawValue: 2)
    static let both: Self = [.tone, .level]
}

// One pending snapshot per editor. Moving two controls before the next
// Bluetooth round preserves both changes without replaying old positions.
struct LiveEdit {
    var look: LightLook
    var fields: LookFields

    mutating func merge(_ next: LightLook, changes: LookFields) {
        let level = look.brightness
        if changes.contains(.tone) { look = next }
        look.brightness = changes.contains(.level) ? next.brightness : level
        fields.formUnion(changes)
    }
}

// Only adjacent samples for the same target can be coalesced.
struct EditQueue {
    private var items: [(id: String, edit: LiveEdit)] = []
    var isEmpty: Bool { items.isEmpty }

    mutating func append(id: String, look: LightLook, changes: LookFields) {
        if items.last?.id == id {
            items[items.count - 1].edit.merge(look, changes: changes)
        } else {
            items.append((id, LiveEdit(look: look, fields: changes)))
        }
    }

    mutating func pop() -> (id: String, edit: LiveEdit)? {
        items.isEmpty ? nil : items.removeFirst()
    }

    mutating func supersede(id: String, previous: LightLook, fields: LookFields) -> Bool {
        guard items.first?.id == id else { return false }
        var combined = LiveEdit(look: previous, fields: fields)
        combined.merge(items[0].edit.look, changes: items[0].edit.fields)
        items[0].edit = combined
        return true
    }
}

// Common Hue Gamut C coordinates. Only generated colors are bounded.
// Raw coordinates captured from a physical lamp always round-trip verbatim.
struct HuePoint {
    let x: Double
    let y: Double
    static let vertices = [HuePoint(x: 0.692, y: 0.308), HuePoint(x: 0.17, y: 0.7), HuePoint(x: 0.153, y: 0.048)]

    var bounded: HuePoint {
        var best = self
        var distance = Double.infinity
        var outside = false
        for i in Self.vertices.indices {
            let a = Self.vertices[i], b = Self.vertices[(i + 1) % 3]
            let dx = b.x - a.x, dy = b.y - a.y
            if dx * (y - a.y) - dy * (x - a.x) < 0 { outside = true }
            let t = max(0, min(1, ((x-a.x)*dx + (y-a.y)*dy) / (dx*dx + dy*dy)))
            let p = HuePoint(x: a.x + t*dx, y: a.y + t*dy)
            let d = hypot(p.x - x, p.y - y)
            if d < distance { best = p; distance = d }
        }
        return outside ? best : self
    }
}
