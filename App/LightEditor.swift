import SwiftUI

struct LightEditor: View {
    @ObservedObject var hue: HueController
    let id: String
    let title: String
    @State var draft: LightLook
    @Environment(\.dismiss) private var dismiss
    @State private var attempted = false
    private func send(_ changes: LookFields) {
        attempted = true
        hue.editLive(id: id, look: draft, changes: changes)
    }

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
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 10) {
                                ForEach([2200, 2700, 4000, 6500], id: \.self) { k in
                                    let look = LightLook(kelvin: Double(k), white: true)
                                    Button {
                                        if draft.kelvin == look.kelvin { send(.tone) }
                                        else { draft.kelvin = look.kelvin }
                                    } label: {
                                        Text("\(k.formatted(.number.grouping(.never))) K")
                                            .font(.subheadline.bold()).foregroundStyle(.black)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(look.color, in: Capsule())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }.padding(.vertical)
                    } else {
                        ColorWheel(look: $draft)
                        HStack {
                            Text("Saturation").font(.subheadline)
                            Slider(value: $draft.saturation, in: 0...1)
                                .accessibilityLabel("Saturation")
                                .accessibilityValue(draft.saturation.formatted(.percent.precision(.fractionLength(0))))
                            Text(draft.saturation.formatted(.percent.precision(.fractionLength(0))))
                                .font(.caption.monospacedDigit())
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                            ForEach(0..<8, id: \.self) { i in
                                let h = Double(i) / 8
                                Button {
                                    if draft.hue == h && draft.saturation == 0.9 { send(.tone) }
                                    else { draft.hue = h; draft.saturation = 0.9 }
                                } label: {
                                    Circle().fill(Color(hue: h, saturation: 0.9, brightness: 1))
                                        .frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle())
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
                    }.padding().background(Color.ink, in: RoundedRectangle(cornerRadius: 20))
                    Text(attempted ? (hue.busy ? "Adjusting lights…" : hue.message) : "Changes are live and turn on the selected lights.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(22)
            }
            .background(LinearGradient(colors: [draft.color.opacity(0.18), Color.clear], startPoint: .top, endPoint: .center))
            .tint(draft.color.mix(with: .white, by: 0.45))
            .onAppear { hue.prepareConnections(id: id) }
            .onChange(of: draft) { old, new in
                var fields: LookFields = []
                if old.white != new.white || old.tone != new.tone { fields.insert(.tone) }
                if old.level != new.level { fields.insert(.level) }
                if !fields.isEmpty { send(fields) }
            }
            .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hue.busy && !hue.throughPC { Button("Stop") { hue.cancel() }.disabled(hue.stopping) }
                Button("Done") { dismiss() }.bold().tint(Color.amber)
            }
        }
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
        .accessibilityValue("Hue \(Int(look.hue * 360)) degrees, saturation \(Int(look.saturation * 100)) percent")
        .accessibilityAdjustableAction { direction in
            look.hue = (look.hue + (direction == .increment ? 1.04 : 0.96)).truncatingRemainder(dividingBy: 1)
        }
    }
}
