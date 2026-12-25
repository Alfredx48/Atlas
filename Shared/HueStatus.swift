import Foundation

// Hue's 0007 status is a sequence of byte tag, byte length and payload.
// Validate the whole packet before using tag 1 (power).
enum HueStatus {
    enum PowerStep { case write, mismatch, proceed }

    // The initial pairing read isn't proof of an explicit power command.
    // Live color/level changes can still skip a redundant power write.
    static func powerStep(requested: Bool, observed: Bool, verifying: Bool, hasLook: Bool) -> PowerStep {
        if verifying { return requested == observed ? .proceed : .mismatch }
        return hasLook && requested == observed ? .proceed : .write
    }

    static func power(_ data: Data?, combined: Bool) -> Bool? {
        guard let data else { return nil }
        if !combined {
            guard data.count == 1, let value = data.first, value <= 1 else { return nil }
            return value == 1
        }
        var rest = data[...]
        var state: Bool?
        while !rest.isEmpty {
            guard let tag = rest.popFirst(), let length = rest.popFirst(),
                  Int(length) <= rest.count else { return nil }
            if tag == 1 {
                guard state == nil, length == 1, let value = rest.first,
                      [0, 1, 255].contains(value) else { return nil }
                state = value != 0
            }
            rest = rest.dropFirst(Int(length))
        }
        return state
    }

    static func word(_ bytes: [UInt8]) -> Int? {
        guard bytes.count == 2 else { return nil }
        return Int(bytes[0]) + 256 * Int(bytes[1])
    }

    static func capture(level: UInt8, tone: Data) -> LightLook? {
        guard (1...254).contains(level) else { return nil }
        let brightness = Double(level) / 2.54
        let bytes = Array(tone)
        if let mired = word(bytes), (153...500).contains(mired) {
            return LightLook(kelvin: min(6500, 1_000_000 / Double(mired)), brightness: brightness,
                             white: true, capturedTone: tone)
        }
        guard bytes.count == 4, let x = word(Array(bytes.prefix(2))),
              let y = word(Array(bytes.suffix(2))), y > 0, x + y <= 65535 else { return nil }
        // Invert the editor's wide RGB transform for the swatch only. Recall
        // sends the original coordinates so display gamut clipping is harmless.
        let X = Double(x) / Double(y), Z = Double(65535 - x - y) / Double(y)
        let red = max(0, 1.656492 * X - 0.354851 - 0.255038 * Z)
        let green = max(0, -0.707196 * X + 1.655397 + 0.036152 * Z)
        let blue = max(0, 0.051713 * X - 0.121364 + 1.011530 * Z)
        let peak = max(red, green, blue)
        guard peak > 0 else { return nil }
        func gamma(_ v: Double) -> Double {
            let c = v / peak
            return c <= 0.0031308 ? 12.92*c : 1.055*pow(c, 1/2.4)-0.055
        }
        let r = gamma(red), g = gamma(green), b = gamma(blue)
        let high = max(r,g,b), delta = high - min(r,g,b)
        var h = 0.0
        if delta > 0 {
            if high == r { h = (g-b)/delta }
            else if high == g { h = 2 + (b-r)/delta }
            else { h = 4 + (r-g)/delta }
        }
        return LightLook(hue: (h/6 + 1).truncatingRemainder(dividingBy: 1),
                         saturation: delta/high, brightness: brightness, capturedTone: tone)
    }
}
