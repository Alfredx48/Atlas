import Foundation

/// IDs, brightness and color values are stable across display-name changes.
struct GalleryRecipe: Identifiable {
    let id: Int
    let name: String
    let percent: Int
    let colors: [UInt32]

    let collection: String

    private struct PaletteRecord: Decodable {
        let id, percent: Int
        let name, collection: String
        let colors: [String]
    }

    static let additions: [Self] = {
        let url = Bundle.main.bundleURL.appendingPathComponent("ExtraScenes.json")
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([PaletteRecord].self, from: data) else { return [] }
        return records.compactMap { record in
            let colors = record.colors.compactMap { UInt32($0.dropFirst(), radix: 16) }
            guard colors.count == 3, (1...100).contains(record.percent) else { return nil }
            return GalleryRecipe(record.id, record.name, record.percent, colors, collection: record.collection)
        }
    }()

    private init(_ id: Int, _ name: String, _ percent: Int, _ colors: [UInt32], collection: String = "Originals") {
        self.collection = collection
        self.id = id
        self.name = name
        self.percent = percent
        self.colors = colors
    }

    static let all: [Self] = [
        Self(0, "Ember Dunes", 45, [0xfeb26a, 0xffa857, 0xfe9c41, 0xff8731, 0xfd6f28]),
        Self(1, "Rose Drift", 50, [0xff9951, 0xff7c4a, 0xff645a, 0xff6b80, 0xfe819e]),
        Self(2, "Violet Windows", 56, [0xff8b44, 0xff6954, 0xff8280, 0xffa0cf, 0xaa87ff]),
        Self(3, "Coral Crossing", 38, [0x72fee8, 0xcbfeff, 0xfeadc0, 0xfe8a83, 0xff6546]),
        Self(4, "Vermilion Peak", 39, [0xff263c, 0xfd5c51, 0xff6541, 0xff7f28, 0xffc651]),
        Self(5, "Stillwater Blue", 30, [0xff7d6a, 0xff9887, 0xfeaca7, 0xc3d6fe, 0x78b0ff]),
        Self(6, "Page Light", 100, [0xfee3a0]),
        Self(7, "Lantern Walk", 69, [0xffd581, 0xfec96c, 0xffbd56, 0xfeac3b, 0xff9725]),
        Self(8, "Orchard Sky", 80, [0xb6e7fe, 0xd5f4ff, 0xffeca1, 0xffd678, 0xfeae33]),
        Self(9, "First Thaw", 80, [0xf5ff90, 0xfef394, 0xffd29a, 0xffc190, 0xfdaf7d]),
        Self(10, "Honey Arcade", 87, [0xfddf8a, 0xffd772, 0xffcb64, 0xffc152, 0xffb742]),
        Self(11, "Copper Grove", 80, [0xfdb86e, 0xffc36f, 0xffcd83, 0xffda6f, 0xffda57]),
        Self(12, "Iris Meadow", 80, [0xd3fe5e, 0xffe785, 0xfece9e, 0xedc6ff, 0x9c6afe]),
        Self(13, "Sugar Prism", 80, [0xf6fe8e, 0xffcc87, 0xffd5b9, 0xffa0dd, 0xff7cd4]),
        Self(14, "Lilac Harbor", 65, [0xffcead, 0xfeb1a1, 0xfec4c4, 0xc7daff, 0xa9bdfe]),
        Self(15, "Golden Ascent", 80, [0xfeb34e, 0xffbc5c, 0xfec189, 0xccd8ff, 0x82d1fe]),
        Self(16, "Glow Reef", 54, [0x90fe47, 0x00fd7a, 0x00fdc5, 0x5ffddb, 0x00b3fe]),
        Self(17, "Night Arcade", 78, [0x586bff, 0xc50fff, 0xff40b2, 0xff9900, 0xffcd49]),
        Self(18, "Neon Rain", 50, [0xc000ff, 0xff37b5, 0xfe86c8, 0xd388ff, 0x00e5ff]),
        Self(19, "Glass Dahlia", 63, [0x00fed3, 0x91fefc, 0xff47bb, 0xff3f74, 0xff002e]),
        Self(20, "Spectrum Tide", 88, [0x2287ff, 0x01c7fe, 0x38fde7, 0xedfe3c, 0xffb300]),
        Self(21, "Signal Spiral", 76, [0x00eeff, 0x92dbff, 0xff4a50, 0xff6356, 0xfec936]),
        Self(24, "Daybreak", 100, [0xffdf94, 0xfff3e6, 0xffedcf]),
    ]

    func look(at index: Int) -> LightLook {
        if id == 6 { return LightLook(kelvin: 2700, brightness: Double(percent), white: true) }
        if let kelvin = [25: 4000.0, 29: 6500, 30: 4300, 31: 2200, 32: 2000, 34: 3500][id] {
            return LightLook(kelvin: kelvin, brightness: Double(percent), white: true)
        }
        let rgb = colors[index]
        let r = Double(rgb >> 16), g = Double((rgb >> 8) & 255), b = Double(rgb & 255)
        let peak = max(r,g,b)
        let span = peak - min(r,g,b)
        var h = 0.0
        if span > 0 {
            if peak == r { h = (g-b)/span }
            else if peak == g { h = (b-r)/span + 2 }
            else { h = (r-g)/span + 4 }
        }
        return LightLook(hue: (h/6 + 1).truncatingRemainder(dividingBy: 1),
                         saturation: peak == 0 ? 0 : span/peak, brightness: Double(percent))
    }

    func lampLook(_ index: Int, count: Int, offset: Int = 0) -> LightLook {
        let span = max(1, min(colors.count, count))
        let position = Double(index % span) / Double(max(1, span - 1))
        let slot = Int((position * Double(colors.count - 1)).rounded())
        return look(at: (slot + offset) % colors.count)
    }

    func scene(for bulbs: [Bulb], offset: Int = 0) -> LightScene {
        let lamps = bulbs.enumerated().map { i, bulb -> SceneLamp in
            let value = lampLook(i, count: bulbs.count, offset: offset)
            var lamp = SceneLamp(bulb)
            lamp.on = true
            lamp.tone = value
            lamp.brightness = value.brightness
            return lamp
        }
        return LightScene(name: name, lamps: lamps)
    }
}

// Additional static presets in the action picker.
extension GalleryRecipe {
    static let actionExtras: [Self] = [
        Self(22, "Tangerine", 85, [0xff851d]),
        Self(23, "Apricot Lane", 75, [0xffcc80, 0xffecbb, 0xffda99]),
        Self(25, "Porcelain", 100, [0xffffff]),
        Self(26, "Citrus Pop", 75, [0xffeb62, 0x39e3bf, 0x329eff]),
        Self(27, "Pumpkin Sparks", 65, [0xff6700, 0xf53417, 0xffac32]),
        Self(28, "Laser Bloom", 70, [0x7300ff, 0xff40b3, 0x7540ff]),
        Self(29, "Polar Beam", 100, [0xcceaff]),
        Self(30, "Drafting Desk", 100, [0xedf6ff]),
        Self(31, "Candle Hour", 55, [0xffb657]),
        Self(32, "Quiet Ember", 30, [0xff8b30]),
        Self(33, "Bedside Glow", 1, [0xff6723]),
        Self(34, "Soft Linen", 90, [0xfff4de]),
        Self(35, "Floodlights", 80, [0xcdff65, 0x38df90, 0x73c6ff]),
        Self(36, "Indigo Velvet", 20, [0x1831ac, 0x8844ff, 0xff533e]),
        Self(37, "Drowsy Plum", 20, [0xff5900, 0xff8b23, 0xa82f56]),
        Self(38, "Pearl Petals", 75, [0xffe4dc, 0xf6fff0, 0xfff2da]),
        Self(39, "Aegean Glass", 85, [0x307aff, 0xfff5e2, 0x7ee0ff]),
        Self(40, "Saffron Silk", 70, [0xff791f, 0xffbb2f, 0xff5233]),
        Self(41, "Wild Nectar", 70, [0xc7ec76, 0xffd879, 0xffab50]),
        Self(42, "Fireside Wool", 60, [0xff9842, 0xffbe64, 0xff8050]),
        Self(43, "Cedar Song", 55, [0x418e78, 0xbc73ed, 0xffac70])
    ]
}
