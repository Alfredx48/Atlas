import SwiftUI
import UIKit
import WidgetKit

@main
struct LightSwitchApp: App {
    @StateObject private var hue = HueController.shared
    @AppStorage("desktopMode") private var desktopMode = false
    @Environment(\.scenePhase) private var phase
    init() {
        _ = ProStore.shared
        LightShortcuts.updateAppShortcutParameters()
    }
    var body: some Scene { WindowGroup {
        Group {
            if desktopMode { DesktopRemote() }
            else { Home(hue: hue) }
        }.preferredColorScheme(.dark).tint(Color.amber)
            .onChange(of: phase, initial: true) { _, next in
                if next != .inactive { hue.setForeground(next == .active && !desktopMode) }
                if next == .active { Task { await ProStore.shared.refresh() } }
            }
            .onChange(of: desktopMode) { _, enabled in hue.setForeground(phase == .active && !enabled) }
    } }
}

struct Home: View {
    @ObservedObject var hue: HueController
    @AppStorage("desktopMode") private var desktopMode = false
    private struct EditorTarget: Identifiable {
        let id: String
        let title: String
        let draft: LightLook
    }
    @State private var pendingPower: PowerAction?
    @State private var showPro = false
    @ObservedObject private var store = ProStore.shared
    @State private var editor: EditorTarget?
    @State private var editing: Bulb?
    @State private var name = ""
    @State private var room = ""
    @State private var removing: Bulb?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text("Glowharp").accessibilityAddTraits(.isHeader).font(.system(.largeTitle, design: .rounded, weight: .bold))
                        Spacer()
                        if !hue.bulbs.isEmpty {
                            Button { Task { await refresh() } } label: {
                                Image(systemName: "arrow.clockwise").font(.title3)
                                    .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
                            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1).accessibilityLabel("Refresh all lights")
                        }
                        NavigationLink { settings } label: {
                            Image(systemName: "gearshape").font(.title3)
                                .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
                        }.accessibilityLabel("Settings")
                    }
                    if hue.bulbs.isEmpty {
                        VStack(spacing: 18) {
                            LampMark(color: .amber, lit: true, size: 86)
                            Text("Add your first light").font(.title2.bold())
                            Text("Add a nearby Hue Bluetooth bulb or set up a network light.")
                                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                            NavigationLink { settings } label: {
                                Label("Set up lights", systemImage: "plus")
                                    .font(.headline).padding(.horizontal, 22).padding(.vertical, 14)
                                    .background(Color.amber, in: Capsule()).foregroundStyle(Color.black)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 60)
                    } else {
                        allLights
                        ScenesSection(hue: hue)
                        VStack(spacing: 10) {
                            HStack {
                                Text("My lights").accessibilityAddTraits(.isHeader).font(.title2.bold())
                                Spacer()
                                NavigationLink { settings } label: {
                                    Image(systemName: "plus").frame(width: 44, height: 44)
                                }.accessibilityLabel("Add a light")
                            }
                            ForEach(hue.bulbs) { bulb in bulbRow(bulb) }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Color(red: 0.045, green: 0.048, blue: 0.063))
            .toolbar(.hidden, for: .navigationBar)
            .buttonStyle(.plain)
            .safeAreaInset(edge: .bottom) { status }
            .sheet(item: $editor) { item in
                LightEditor(hue: hue, id: item.id, title: item.title, draft: item.draft)
            }
            .alert("Lamp details", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { bulb in
                TextField("Name", text: $name)
                TextField("Room (optional)", text: $room)
                Button("Save") { hue.edit(bulb, name: name, room: room) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove from Glowharp?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { bulb in
                Button("Remove \(bulb.name)", role: .destructive) { hue.edit(bulb, name: nil) }
            }
            .refreshable { await refresh() }
            .onAppear { Diagnostics.log("App view appeared") }
        }
        .sheet(isPresented: $showPro) { ProSheet() }
        .task {
            if let marker = Diagnostics.directory?.appendingPathComponent("artwork-build"),
               (try? String(contentsOf: marker, encoding: .utf8)) != Diagnostics.build {
                WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
                try? Diagnostics.build.write(to: marker, atomically: true, encoding: .utf8)
            }
        }
    }

    @MainActor private func refresh() async {
        guard !hue.busy, !hue.bulbs.isEmpty else { return }
        _ = await hue.run(.on, capture: true)
    }

    @ViewBuilder private var status: some View {
        if hue.busy || (!hue.message.isEmpty && !hue.message.hasSuffix(" confirmed")) {
            HStack {
                if hue.busy { ProgressView() }
                Text(hue.message).font(.footnote).lineLimit(4)
                Spacer()
                if hue.busy { Button("Stop") { hue.cancel() }.disabled(hue.stopping) }
                if !hue.busy {
                    Button { hue.dismissMessage() } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("Dismiss message")
                }
            }.padding().background(.regularMaterial)
        }
    }

    private var settings: some View {
        List {
            Section {
                Button { desktopMode = true } label: { Label("Desktop mode", systemImage: "desktopcomputer") }
                    .disabled(hue.busy)
            } footer: { Text("Use lights connected to Glowharp on your Windows PC.") }
            discovery
            Section("Experimental") {
                NavigationLink { NetworkSetup(hue: hue) } label: {
                    Label("Add network light", systemImage: "wifi")
                }
                Text("WiZ, LIFX and Govee LAN • Hue Bridge and Matter via Home Assistant")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !hue.bulbs.isEmpty {
                Section("Detected controls") {
                    ForEach(hue.bulbs) { bulb in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(bulb.label(in: hue.bulbs)).font(.headline)
                            Text(bulb.controls?.summary ?? bulb.network?.kind.rawValue ?? "Refresh lights to check")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Button { showPro = true } label: {
                    HStack {
                        Label("Glowharp Pro", systemImage: "sparkles").font(.headline)
                        Spacer()
                        Text(store.isPro ? "Active" : "One-time upgrade").font(.caption)
                    }
                }
            } footer: {
                Text("Glowharp is an independent app for compatible Philips Hue Bluetooth lights. It is not affiliated with Signify.")
            }
            Section("Personalize") {
                NavigationLink { LayoutEditor(bulbs: hue.bulbs) } label: {
                    Label("Widget layout", systemImage: "square.grid.2x2")
                }
                NavigationLink { SiriGuide() } label: {
                    Label("Siri & Shortcuts", systemImage: "waveform")
                }
            }
            Section {
                NavigationLink { DebugLog() } label: {
                    Label("Debug log", systemImage: "stethoscope")
                }
            } footer: { Text("Glowharp  ·  Build \(Diagnostics.build)") }
        }.navigationTitle("Settings")
            .safeAreaInset(edge: .bottom) { status }
    }

    private var allLights: some View {
        let active = hue.bulbs.filter(\.isOn)
        let lit = !active.isEmpty
        let glow = active.first?.glow ?? Color.amber
        let second = active.last?.glow ?? glow
        let levels = active.compactMap(\.brightness)
        let mean = levels.reduce(0,+) / Double(max(1, levels.count))
        let level = hue.pendingLevel
        let value = max(1, min(100, level ?? (levels.isEmpty ? 1 : mean)))
        let label = level != nil ? "Setting \(Int(value))%" :
            (!lit ? "Off" : (levels.count != active.count ? "Unknown" :
                (Set(levels.map { Int($0.rounded()) }).count > 1 ? "Mixed" : "\(Int(mean.rounded()))%")))
        let missing = hue.bulbs.filter { hue.unreachable.contains($0.id) }.count
        return VStack(spacing: 20) {
            adaptiveRow {
                VStack(alignment: .leading, spacing: 5) {
                    Text("All lights").accessibilityAddTraits(.isHeader).font(.system(.title, design: .rounded, weight: .bold))
                    HStack(spacing: 6) {
                        Circle().fill(lit ? glow : .gray).frame(width: 7, height: 7)
                        Text("\(active.count) of \(hue.bulbs.count) on").font(.subheadline.weight(.medium))
                    }.foregroundStyle(.white.opacity(0.8))
                    if missing > 0 {
                        Text("\(missing) unreachable").font(.caption.bold()).foregroundStyle(Color.amber)
                    }
                    if let oldest = hue.bulbs.map(\.confirmed).min() {
                        HStack(spacing: 4) {
                            Text("Last known")
                            Text(oldest, style: .relative)
                        }.font(.caption).foregroundStyle(.white.opacity(0.78))
                    }
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button { setAll(.toggle) } label: {
                    powerIcon(lit: lit, color: glow, size: 64, pending: pendingPower != nil)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Turn all lights off") { setAll(.off) }
                    Button("Turn all lights on") { setAll(.on) }
                }
                .accessibilityLabel("Toggle all lights")
                .accessibilityValue(pendingPower == nil ? "\(active.count) of \(hue.bulbs.count) on" : "Updating")
                .accessibilityHint("If any lights are on, turns all off. Otherwise, turns all on.")
                .accessibilityAction(named: "Turn all lights off") { setAll(.off) }
                .accessibilityAction(named: "Turn all lights on") { setAll(.on) }
                .disabled(hue.busy || pendingPower != nil)
                .opacity(hue.busy && pendingPower == nil ? 0.5 : 1)
            }
            VStack(spacing: 2) {
                HStack {
                    Label("Brightness", systemImage: "sun.max.fill")
                    Spacer()
                    Text(label).monospacedDigit().contentTransition(.numericText())
                }.font(.subheadline.weight(.semibold)).accessibilityHidden(true)
                Slider(value: Binding(get: { value }, set: { newValue in
                    hue.editLive(id: "all", look: LightLook(brightness: newValue), changes: .level)
                }), in: 1...100, step: 1)
                .accessibilityValue(label)
                .tint(.white).accessibilityLabel("All lights brightness")
                .accessibilityHint("Turns on all lights and keeps their colors")
                .disabled(!hue.acceptsEdits)
            }
            Button {
                editor = EditorTarget(id: "all", title: "All lights",
                                      draft: active.first?.editorLook ?? hue.bulbs.first?.editorLook ?? LightLook())
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(AngularGradient(colors: [.pink,.orange,.yellow,.mint,.cyan,.purple,.pink], center: .center))
                        .frame(width: 20, height: 20)
                    Text("Color")
                }.padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 44).background(.white.opacity(0.12), in: Capsule())
            }.font(.subheadline.bold()).disabled(hue.busy).opacity(hue.busy ? 0.5 : 1)
        }
        .padding(22)
        .background {
            ZStack {
                Color(red: 0.105, green: 0.11, blue: 0.145)
                RadialGradient(colors: [second.opacity(lit ? 0.29 : 0.04), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 245)
                RadialGradient(colors: [glow.opacity(lit ? 0.52 : 0.08), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 295)
            }.animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: active.map(\.glow))
        }
        .clipShape(RoundedRectangle(cornerRadius: 32))
        .overlay(RoundedRectangle(cornerRadius: 32).stroke(.white.opacity(0.13)).allowsHitTesting(false))
    }

    private func setAll(_ action: PowerAction) {
        guard pendingPower == nil, !hue.busy else { return }
        pendingPower = action
        Diagnostics.log("Home: all lights \(action.rawValue) tapped")
        Task { @MainActor in
            defer { pendingPower = nil }
            let success = await hue.run(action, id: "all")
            Diagnostics.log("Home: all lights \(action.rawValue) confirmed=\(success)")
        }
    }

    private func powerIcon(lit: Bool, color: Color, size: CGFloat, pending: Bool = false) -> some View {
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

    private func power(_ id: String, title: String, lit: Bool, color: Color, size: CGFloat) -> some View {
        Button { Task { await hue.run(.toggle, id: id) } } label: {
            powerIcon(lit: lit, color: color, size: size)
        }
        .disabled(hue.busy).opacity(hue.busy ? 0.5 : 1)
        .accessibilityLabel("Toggle \(title)")
        .accessibilityValue(lit ? "On" : "Off")
    }

    private var adaptiveRow: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
            AnyLayout(HStackLayout(spacing: 8))
    }

    private func bulbRow(_ bulb: Bulb) -> some View {
        let title = bulb.label(in: hue.bulbs)
        let id = bulb.id.uuidString
        return adaptiveRow {
            Button {
                editor = EditorTarget(id: id, title: title, draft: bulb.editorLook)
            } label: {
                HStack(spacing: 12) {
                    LampMark(color: bulb.glow, lit: bulb.isOn)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        HStack(spacing: 4) {
                            Text(bulb.isOn ? "On" : "Off")
                            if bulb.isOn, let brightness = bulb.brightness { Text("· \(Int(brightness.rounded()))%") }
                            if !typeSize.isAccessibilitySize {
                                Text("·")
                                Text(bulb.confirmed, style: .relative)
                            }
                        }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                        if hue.unreachable.contains(bulb.id) {
                            Label("Last known", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(Color.amber)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1).accessibilityHint("Adjust color and brightness")
            Menu {
                Button("Turn on") { Task { await hue.run(.on, id: id) } }
                Button("Turn off") { Task { await hue.run(.off, id: id) } }
                Button("Rename or set room") { name = bulb.name; room = bulb.room ?? ""; editing = bulb }
                Button("Check power") { Task { await hue.run(.on, id: id, capture: true) } }
                Button("Remove", role: .destructive) { removing = bulb }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(.secondary)
            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1).accessibilityLabel("Manage \(title)")
            power(id, title: title, lit: bulb.isOn, color: bulb.glow, size: 44)
        }
        .padding(15).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 23))
    }

    private var discovery: some View {
        Section {
            Button { hue.scan() } label: {
                Label("Scan for bulbs", systemImage: "plus.circle")
            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1)
            ForEach(hue.nearby) { item in
                Button { hue.add(item) } label: {
                    HStack {
                        Text(item.name)
                        Spacer()
                        Text(String(item.id.uuidString.suffix(4)))
                        if let signal = item.signal { Text("\(signal) dBm") }
                    }
                }.disabled(hue.busy && hue.stage != .scanning)
            }
        } header: { Text("Add a Hue bulb") } footer: {
            Text("Check for Bluetooth on the packaging. Keep wall power on, close Hue, stay nearby and tap Pair if asked. Zigbee-only bulbs need a bridge. A Matter logo alone does not confirm Bluetooth light control.")
        }
    }

}

struct DebugLog: View {
    @State private var events = ""
    @State private var copied = false
    var body: some View {
        ScrollView {
            Text(events).font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Debug log")
        .toolbar {
            Button("Refresh") { refresh() }
            Button(copied ? "Copied" : "Copy") {
                refresh()
                UIPasteboard.general.string = events
                copied = true
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        copied = false
        events = Diagnostics.read()
    }
}
