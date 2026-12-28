import SwiftUI

struct LightPanelStyle: ViewModifier {
    let lit: Bool
    let glow: Color
    let second: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(22)
            .background {
                ZStack {
                    Color.ink
                    RadialGradient(colors: [second.opacity(lit ? 0.29 : 0.04), .clear],
                                   center: .bottomLeading, startRadius: 0, endRadius: 245)
                    RadialGradient(colors: [glow.opacity(lit ? 0.52 : 0.08), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 295)
                }.animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: [glow, second, lit ? Color.white : Color.clear])
            }
            .clipShape(RoundedRectangle(cornerRadius: 32))
            .overlay(RoundedRectangle(cornerRadius: 32).stroke(.white.opacity(0.13)).allowsHitTesting(false))
    }
}

struct PowerIcon: View {
    let lit: Bool
    let color: Color
    let size: CGFloat
    var pending = false

    var body: some View {
        ZStack {
            if pending {
                ProgressView().tint(lit ? Color.black : .white)
            } else {
                Image(systemName: "power").font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(lit ? Color.black : .white)
            }
        }
        .frame(width: size, height: size)
        .background(lit ? color.mix(with: .white, by: 0.48) : .white.opacity(0.09), in: Circle())
        .overlay(Circle().stroke(.white.opacity(0.22)))
        .shadow(color: lit ? color.opacity(0.32) : .clear, radius: size * 0.22)
        .contentShape(Circle())
    }
}

struct ActiveSceneLabel: View {
    let name: String

    var body: some View {
        Label(name, systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.amber)
            .accessibilityLabel("Active scene: \(name)")
    }
}

struct SceneCard<Artwork: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let name: String
    let palette: [Color]
    let feedback: String?
    var selected = false
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        Color.ink.frame(width: typeSize.isAccessibilitySize ? 245 : 152, height: typeSize.isAccessibilitySize ? 270 : 140)
            .overlay { artwork() }
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.08), .black.opacity(0.87)],
                                    startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: -2) {
                        ForEach(Array(palette.prefix(5).enumerated()), id: \.offset) { _, color in
                            Circle().fill(color).frame(width: 12, height: 12)
                                .overlay(Circle().stroke(.white.opacity(0.48), lineWidth: 0.7))
                        }
                    }
                    Text(name).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 4 : 2).minimumScaleFactor(0.8)
                }.padding(14)
            }
            .overlay {
                if let feedback {
                    Text(feedback).font(.caption.bold()).padding(8)
                        .background(.black.opacity(0.8), in: Capsule())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22)
                .strokeBorder(selected ? Color.amber : .white.opacity(0.14), lineWidth: selected ? 3 : 1))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
    }
}
