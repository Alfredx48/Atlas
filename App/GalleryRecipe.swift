import Foundation

/// Sampled from the supplied screen recording. The displayed swatches and
/// slider positions are approximations, not raw device values.
struct GalleryRecipe: Identifiable {
    let id: Int
    let name: String
    let percent: Int
    let colors: [UInt32]

    private init(_ id: Int, _ name: String, _ percent: Int, _ colors: [UInt32]) {
        self.id = id
        self.name = name
        self.percent = percent
        self.colors = colors
    }

    static let all: [Self] = [
        Self(0, "Rolling hills", 45, [0xfeb26a, 0xffa857, 0xfe9c41, 0xff8731, 0xfd6f28]),
        Self(1, "Dreamy dusk", 50, [0xff9951, 0xff7c4a, 0xff645a, 0xff6b80, 0xfe819e]),
        Self(2, "Pensive", 56, [0xff8b44, 0xff6954, 0xff8280, 0xffa0cf, 0xaa87ff]),
        Self(3, "Palm Beach", 38, [0x72fee8, 0xcbfeff, 0xfeadc0, 0xfe8a83, 0xff6546]),
        Self(4, "Honolulu", 39, [0xff263c, 0xfd5c51, 0xff6541, 0xff7f28, 0xffc651]),
        Self(5, "Lake Placid", 30, [0xff7d6a, 0xff9887, 0xfeaca7, 0xc3d6fe, 0x78b0ff]),
        Self(6, "Read", 100, [0xfee3a0]),
        Self(7, "Storybook", 69, [0xffd581, 0xfec96c, 0xffbd56, 0xfeac3b, 0xff9725]),
        Self(8, "Blossom", 80, [0xb6e7fe, 0xd5f4ff, 0xffeca1, 0xffd678, 0xfeae33]),
        Self(9, "Frosty dawn", 80, [0xf5ff90, 0xfef394, 0xffd29a, 0xffc190, 0xfdaf7d]),
        Self(10, "Hazy days", 87, [0xfddf8a, 0xffd772, 0xffcb64, 0xffc152, 0xffb742]),
        Self(11, "Autumn gold", 80, [0xfdb86e, 0xffc36f, 0xffcd83, 0xffda6f, 0xffda57]),
        Self(12, "Crocus", 80, [0xd3fe5e, 0xffe785, 0xfece9e, 0xedc6ff, 0x9c6afe]),
        Self(13, "Precious", 80, [0xf6fe8e, 0xffcc87, 0xffd5b9, 0xffa0dd, 0xff7cd4]),
        Self(14, "Lake mist", 65, [0xffcead, 0xfeb1a1, 0xfec4c4, 0xc7daff, 0xa9bdfe]),
        Self(15, "Sunflare", 80, [0xfeb34e, 0xffbc5c, 0xfec189, 0xccd8ff, 0x82d1fe]),
        Self(16, "Blue Planet", 54, [0x90fe47, 0x00fd7a, 0x00fdc5, 0x5ffddb, 0x00b3fe]),
        Self(17, "Vapor wave", 78, [0x586bff, 0xc50fff, 0xff40b2, 0xff9900, 0xffcd49]),
        Self(18, "Tyrell", 50, [0xc000ff, 0xff37b5, 0xfe86c8, 0xd388ff, 0x00e5ff]),
        Self(19, "Disturbia", 63, [0x00fed3, 0x91fefc, 0xff47bb, 0xff3f74, 0xff002e]),
        Self(20, "Magneto", 88, [0x2287ff, 0x01c7fe, 0x38fde7, 0xedfe3c, 0xffb300]),
        Self(21, "Hal", 76, [0x00eeff, 0x92dbff, 0xff4a50, 0xff6356, 0xfec936]),
    ]

    func look(at index: Int) -> LightLook {
        if name == "Read" { return LightLook(kelvin: 2700, brightness: Double(percent), white: true) }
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

    func scene(for bulbs: [Bulb], offset: Int = 0) -> LightScene {
        // Spread a small room across the full palette. Repeat it in larger rooms.
        let count = min(colors.count, bulbs.count)
        let lamps = bulbs.enumerated().map { i, bulb -> SceneLamp in
            let position = Double(i % count) / Double(max(1, count - 1))
            let slot = Int((position * Double(colors.count - 1)).rounded())
            let value = look(at: (slot + offset) % colors.count)
            var lamp = SceneLamp(bulb)
            lamp.on = true
            lamp.tone = value
            lamp.brightness = value.brightness
            return lamp
        }
        return LightScene(name: name, lamps: lamps)
    }
}
