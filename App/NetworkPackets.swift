import Foundation

enum LinkError: String, LocalizedError {
    case address = "Check the device address and setup."
    case response = "No valid light response. Check local network access and device settings."
    case auth = "Check Home Assistant access and the light entity."
    case unsupported = "This light does not report support for that setting."
    case mismatch = "The light did not confirm the requested settings."
    var errorDescription: String? { rawValue }
}

struct NetworkReading {
    var on: Bool
    var level: Double?
    var tone: LightLook?
    var controls: LampControls?
    var target: [UInt8] = []
    var kelvin: Int = 3500

    func matches(_ power: Bool, _ look: LightLook?, _ fields: LookFields) -> Bool {
        guard on == power else { return false }
        guard power, let look else { return true }
        if fields.contains(.level), abs((level ?? -100) - look.brightness) > 2 { return false }
        guard fields.contains(.tone) else { return true }
        guard let tone else { return false }
        if look.white { return tone.white && abs(tone.kelvin - look.kelvin) <= 100 }
        let delta = abs(look.hue - tone.hue)
        return abs(look.saturation - tone.saturation) < 0.12 &&
            (look.saturation < 0.1 || min(delta, 1-delta) < 0.055)
    }
}

enum NetworkPackets {
    typealias Object = [String: Any]
    static func json(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    static func rgb(_ look: LightLook) -> [Int] {
        [5.0,3.0,1.0].map { n in
            let k = (n + look.hue * 6).truncatingRemainder(dividingBy: 6)
            return Int(((1 - look.saturation * max(0,min(k,4-k,1))) * 255).rounded())
        }
    }
    static func tone(_ values: [Int]?) -> LightLook? {
        guard let values, values.count == 3, values.allSatisfy({ (0...255).contains($0) }),
              let peak = values.max(), peak > 0, let low = values.min() else { return nil }
        let r = values[0], g = values[1], b = values[2]
        let d = Double(max(1, peak-low))
        let h = peak == r ? Double(g-b)/d : (peak == g ? 2 + Double(b-r)/d : 4 + Double(r-g)/d)
        return LightLook(hue: (h/6+1).truncatingRemainder(dividingBy: 1), saturation: Double(peak-low)/Double(peak))
    }
    static func decode(_ data: Data, kind: NetworkLight.Kind) throws -> NetworkReading {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object else { throw LinkError.response }
        let values: Object
        let power: Bool
        var level: Double?
        var controls: LampControls?
        switch kind {
        case .home:
            guard let state = root["state"] as? String, ["on","off"].contains(state),
                  let attrs = root["attributes"] as? Object else { throw LinkError.response }
            power = state == "on"
            values = attrs
            level = (attrs["brightness"] as? Double).map { $0 / 2.55 }
            let modes = Set(attrs["supported_color_modes"] as? [String] ?? [])
            controls = LampControls(brightness: !modes.subtracting(["onoff","unknown"]).isEmpty,
                                    temperature: modes.contains("color_temp"),
                                    color: !modes.isDisjoint(with: ["rgb","rgbw","rgbww","xy","hs"]))
        case .wiz:
            guard root["method"] as? String == "getPilot", let result = root["result"] as? Object,
                  let state = result["state"] as? Bool else { throw LinkError.response }
            values = result
            power = state
            level = result["dimming"] as? Double
        case .govee:
            guard let msg = root["msg"] as? Object, msg["cmd"] as? String == "devStatus",
                  let result = msg["data"] as? Object, let state = result["onOff"] as? Int,
                  [0,1].contains(state) else { throw LinkError.response }
            values = result
            power = state == 1
            level = result["brightness"] as? Double
        case .lifx: throw LinkError.response
        }
        let color = values["color"] as? Object ?? values
        let rgb = values["rgb_color"] as? [Int] ?? ["r","g","b"].compactMap { color[$0] as? Int }
        let key = kind == .home ? "color_temp_kelvin" : (kind == .wiz ? "temp" : "colorTemInKelvin")
        var look = tone(rgb)
        if let temp = values[key] as? Double, (1000...12000).contains(temp) {
            look = LightLook(kelvin: temp, white: true)
        }
        if let n = level, !(0...100.01).contains(n) { throw LinkError.response }
        return NetworkReading(on: power, level: level.map { min(100,$0) }, tone: look, controls: controls)
    }

    static func packets(_ light: NetworkLight, power: Bool?, level: Int?, tone: LightLook?) throws -> [Data] {
        let rgb = tone.map(Self.rgb) ?? [0,0,0]
        let color = ["r":rgb[0], "g":rgb[1], "b":rgb[2]]
        let kelvin = tone?.white == true ? Int(tone!.kelvin.rounded()) : 0
        switch light.kind {
        case .home:
            var args: Object = ["entity_id":light.entity]
            args["brightness_pct"] = level
            if kelvin > 0 { args["color_temp_kelvin"] = kelvin }
            else if tone != nil { args["rgb_color"] = rgb }
            return [try json(args)]
        case .wiz:
            var args: Object = [:]
            args["state"] = power
            args["dimming"] = level
            if kelvin > 0 { args["temp"] = kelvin }
            else if tone != nil { for (k,v) in color { args[k] = v } }
            return [try json(["method":power == nil ? "getPilot" : "setPilot","params":args])]
        case .govee:
            func msg(_ cmd: String, _ args: Object) throws -> Data {
                try json(["msg":["cmd":cmd,"data":args]])
            }
            guard let power else { return [try msg("devStatus",[:])] }
            var result = [try msg("turn",["value":power ? 1 : 0])]
            if tone != nil { result.append(try msg("colorwc",["color":color,"colorTemInKelvin":kelvin])) }
            if let level { result.append(try msg("brightness",["value":level])) }
            return result
        case .lifx: throw LinkError.response
        }
    }

    static func lifx(_ type: Int, source: [UInt8], target: [UInt8] = [], payload: [UInt8] = []) -> Data {
        var bytes = [UInt8](repeating: 0, count: 36)
        bytes[0] = UInt8(36 + payload.count)
        bytes[2] = 0; bytes[3] = target.isEmpty ? 0x34 : 0x14
        bytes[4..<8] = source[...]
        if !target.isEmpty { bytes[8..<16] = target[...] }
        bytes[32] = UInt8(type)
        return Data(bytes + payload)
    }

    static func lifxState(_ data: Data, source: [UInt8]) throws -> NetworkReading {
        let b = Array(data)
        guard b.count >= 88, b[4..<8].elementsEqual(source), b[32] == 107, b[33] == 0,
              Int(b[0])+256*Int(b[1]) == b.count else { throw LinkError.response }
        func word(_ i: Int) -> Int { Int(b[i])+256*Int(b[i+1]) }
        let k = word(42)
        let look = LightLook(hue: Double(word(36))/65535, saturation: Double(word(38))/65535,
                             kelvin: Double(k), white: word(38) == 0)
        return NetworkReading(on: word(46) != 0, level: Double(word(40))/655.35,
                              tone: look, target: Array(b[8..<16]), kelvin: k)
    }
}
