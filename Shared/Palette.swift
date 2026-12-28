import SwiftUI

extension LightLook {
    var color: Color {
        if !white { return Color(hue: hue, saturation: saturation, brightness: 1) }
        let t = (kelvin - 2000) / 4500
        return Color(red: 1 - 0.30*t, green: 0.64 + 0.23*t, blue: 0.26 + 0.74*t)
    }
}

extension Bulb {
    var glow: Color { isOn ? (look?.color ?? .amber) : .secondary }
    func label(in bulbs: [Bulb]) -> String {
        guard bulbs.filter({ $0.name == name }).count > 1 else { return name }
        let number = (bulbs.firstIndex { $0.id == id } ?? 0) + 1
        return name == "Hue color lamp" ? "Lamp \(number)" : "\(name) \(number)"
    }
}

extension Color {
    static let amber = Color(red: 0.48, green: 0.95, blue: 0.82)
    static let midnight = Color(red: 0.025, green: 0.055, blue: 0.10)
    static let ink = Color(red: 0.065, green: 0.115, blue: 0.175)
}

struct LampMark: View {
    var color: Color
    var lit: Bool
    var size: CGFloat = 42
    var body: some View {
        Image(systemName: lit ? "lightbulb.fill" : "lightbulb")
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(color)
            .shadow(color: lit ? color.opacity(0.7) : .clear, radius: 9)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
    }
}

struct ColorPreset: Identifiable {
    let id: String
    let look: LightLook
    static let choices = [
        ColorPreset(id: "Honey", look: LightLook(kelvin: 2400, brightness: 55, white: true)),
        ColorPreset(id: "Daylight", look: LightLook(kelvin: 5200, brightness: 100, white: true)),
        ColorPreset(id: "Ocean", look: LightLook(hue: 0.55, brightness: 75)),
        ColorPreset(id: "Orchid", look: LightLook(hue: 0.77, brightness: 65)),
        ColorPreset(id: "Rose", look: LightLook(hue: 0.95, brightness: 70)),
        ColorPreset(id: "Mint", look: LightLook(hue: 0.42, saturation: 0.65, brightness: 80)),
        ColorPreset(id: "Peach", look: LightLook(hue: 0.05, saturation: 0.65, brightness: 65)),
        ColorPreset(id: "Dusk", look: LightLook(hue: 0.63, brightness: 30))
    ]
}

struct SceneSwatch: View {
    let scene: LightScene
    var body: some View {
        let colors = scene.lamps.map { $0.on ? ($0.tone?.color ?? Color.amber) : Color.gray }
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
            Text(scene.name).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(.white).padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
