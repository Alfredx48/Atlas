import SwiftUI

struct LightEditor: View {
    @ObservedObject var hue: HueController
    let id: String
    let title: String
    @State var draft: LightLook
    @Environment(\.dismiss) private var dismiss
    @State private var attempted = false
    @State private var applying = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Picker("Appearance", selection: $draft.white) {
                        Text("Color").tag(false)
                        Text("White").tag(true)
                    }.pickerStyle(.segmented)
                    if draft.white {
                        VStack(spacing: 22) {
                            Circle().fill(draft.color.gradient).frame(width: 120, height: 120)
                                .shadow(color: draft.color.opacity(0.55), radius: 36)
                            Text("\(Int(draft.kelvin)) K").font(.title2.bold().monospacedDigit())
                            Slider(value: $draft.kelvin, in: 2000...6500, step: 100)
                                .accessibilityLabel("Color temperature")
                            HStack { Text("Warm"); Spacer(); Text("Cool") }.font(.caption)
                        }.padding(.vertical)
                    } else {
                        ColorWheel(look: $draft)
                        HStack {
                            ForEach(0..<8, id: \.self) { i in
                                let h = Double(i) / 8
                                Button { draft.hue = h; draft.saturation = 0.9 } label: {
                                    Circle().fill(Color(hue: h, saturation: 0.9, brightness: 1))
                                        .frame(maxWidth: 34).padding(.vertical, 5)
                                }.accessibilityLabel(["Red","Orange","Lime","Green","Cyan","Blue","Purple","Pink"][i])
                            }
                        }
                    }
                    VStack {
                        HStack {
                            Label("Brightness", systemImage: "sun.max.fill")
                            Spacer()
                            Text("\(Int(draft.brightness))%").monospacedDigit()
                        }.font(.headline)
                        Slider(value: $draft.brightness, in: 1...100, step: 1)
                            .accessibilityLabel("Brightness")
                    }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    Text(attempted ? hue.message : "Preview only. Applying turns on the selected lights.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(22).disabled(applying)
            }
            .background(LinearGradient(colors: [draft.color.opacity(0.18), Color.clear], startPoint: .top, endPoint: .center))
            .tint(draft.color)
            .safeAreaInset(edge: .bottom) {
                Button {
                    applying = true
                    attempted = true
                    let settings = Dictionary(uniqueKeysWithValues: hue.bulbs.map { ($0.id, draft) })
                    Task {
                        let ok = await hue.run(.on, id: id, looks: settings)
                        applying = false
                        if ok { dismiss() }
                    }
                } label: {
                    Text(applying ? "Applying…" : "Apply to \(title)")
                        .font(.headline).foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity).padding().background(draft.color, in: Capsule())
                }.padding().disabled(hue.busy || applying)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() }.disabled(applying) }
        }.interactiveDismissDisabled(applying)
    }
}

private struct ColorWheel: View {
    @Binding var look: LightLook
    private let stops = (0...24).map { Color(hue: Double($0)/24, saturation: 1, brightness: 1) }

    var body: some View {
        GeometryReader { box in
            let radius = box.size.width / 2
            let angle = look.hue * .pi * 2
            ZStack {
                Circle().fill(AngularGradient(colors: stops, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().fill(look.color).frame(width: 30, height: 30)
                    .overlay(Circle().stroke(.white, lineWidth: 4)).shadow(radius: 4)
                    .offset(x: Double(radius) * look.saturation * cos(angle), y: Double(radius) * look.saturation * sin(angle))
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let x = Double(value.location.x - radius), y = Double(value.location.y - radius)
                look.hue = (atan2(y, x) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
                look.saturation = min(1, hypot(x,y) / Double(radius))
            })
        }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 242).padding(12)
        .accessibilityLabel("Color wheel")
        .accessibilityAdjustableAction { direction in
            look.hue = (look.hue + (direction == .increment ? 1.04 : 0.96)).truncatingRemainder(dividingBy: 1)
        }
    }
}
