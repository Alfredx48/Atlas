import SwiftUI
import UIKit
import WidgetKit

@main
struct LightSwitchApp: App {
    @UIApplicationDelegateAdaptor(AtlasNotifications.self) private var notifications
    @StateObject private var conversation = Conversation()
    @StateObject private var hue = HueController.shared
    @Environment(\.scenePhase) private var phase
    init() {
        RouteChoice.migratePairedPhone(in: .standard)
        _ = ProStore.shared
        LightShortcuts.updateAppShortcutParameters()
    }
    var body: some Scene { WindowGroup {
        UnifiedHome(phone: hue)
            .environmentObject(conversation)
            .preferredColorScheme(.dark).tint(Color.amber)
            .task(id:phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    conversation.refresh()
                    let next = conversation.history.turns.map(\.expires).min()?.timeIntervalSinceNow ?? 60
                    do { try await Task.sleep(for:.seconds(max(0.1,min(next,60)))) }
                    catch { return }
                }
            }
            .onChange(of: phase, initial: true) { _, next in
                if next == .background { conversation.checkpoint() }
                if next != .inactive { NearbyControllers.shared.active(next == .active); NoteSyncHub.shared.active(next == .active) }
                if next == .active { Task { await ProStore.shared.refresh() } }
            }
    } }
}

struct Home: View {
    @ObservedObject var hue: HueController
    let connection: String
    @Binding var dashboardVisible: Bool
    let usePC: (() -> Void)?
    let configure: () -> Void
    private struct EditorTarget: Identifiable {
        let id: String
        let title: String
        let draft: LightLook
    }
    @Environment(\.scenePhase) private var phase
    @State private var refreshedOnEntry = false
    @State private var pendingPower: PowerAction?
    @State private var commandReady = false
    @State private var commandOpen = false
    @State private var showSpeaker = false
    @State private var showClimate = false
    @State private var showTV = false
    @State private var showPro = false
    @ObservedObject private var store = ProStore.shared
    @State private var editor: EditorTarget?
    @State private var editing: Bulb?
    @State private var name = ""
    @State private var room = ""
    @State private var removing: Bulb?

    @Environment(\.dynamicTypeSize) private var typeSize

    @SceneStorage("atlas.orbit.tab") private var tab = 0
    @AppStorage("desktopAddress") private var host = ""
    @State private var scenes: [LightScene] = []

    @State private var syncOpen = false
    @State private var stationOpen = false
    @State private var galleryOpen = false
    @State private var spokenLighting: VoiceLighting?
    @State private var lightingOpen = false

    @State private var devicesAtRoot = false
    @State private var sceneIdle = true
    @State private var connectAfterSheet = false
    private func finishSheet() {
        if connectAfterSheet { connectAfterSheet = false; configure() }
    }
    private var canSwitch: Bool {
        guard !commandOpen, !stationOpen, !showSpeaker, !showClimate, !showTV, !lightingOpen, !galleryOpen, !syncOpen, !showPro else { return false }
        return tab == 0 || (tab == 1 && devicesAtRoot && sceneIdle && editor == nil && editing == nil && removing == nil)
    }

    var body: some View {
        TabView(selection: $tab) {
            dashboard.tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
            lights.tabItem { Label("Devices", systemImage: "switch.2") }.tag(1)
            Intelligence(connect: configure) { lightingOpen = true }
                .tabItem { Label("Intelligence", systemImage: "sparkles") }.tag(2)
            Workspace()
                .tabItem { Label("Workspace", systemImage: "square.stack") }.tag(3)
            NavigationStack { settings }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }.tag(4)
        }
        .fontDesign(.rounded).tint(Color.amber)
        .onChange(of: canSwitch, initial:true) { dashboardVisible = canSwitch }
        .sensoryFeedback(.selection, trigger: tab)
        .sheet(isPresented: $showPro) { ProSheet() }
        .task(id: phase) {
            guard !hue.throughPC, phase == .active, !refreshedOnEntry else { return }
            refreshedOnEntry = true
            await refresh()
        }
        .task {
            if let marker = Diagnostics.directory?.appendingPathComponent("artwork-build"),
               (try? String(contentsOf: marker, encoding: .utf8)) != Diagnostics.build {
                WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
                try? Diagnostics.build.write(to: marker, atomically: true, encoding: .utf8)
            }
        }
        .sheet(isPresented: $showSpeaker) { AtlasSpeaker() }
        .sheet(isPresented: $showClimate) { AtlasClimate() }
        .sheet(isPresented: $showTV, onDismiss: finishSheet) { AtlasTVRemote { connectAfterSheet = true; showTV = false } }
        .sheet(isPresented: $stationOpen, onDismiss: finishSheet) { Station { connectAfterSheet = true; stationOpen = false } }
        .sheet(isPresented: $galleryOpen) { NavigationStack { SceneGallery(hue: hue, scenes: $scenes).toolbar { ToolbarItem(placement:.cancellationAction) { Button("Done") { galleryOpen = false } } } } }
        .sheet(isPresented: $lightingOpen, onDismiss: { spokenLighting = nil; finishSheet() }) { LightingAssistant(hue: hue, scenes: $scenes, connect: { connectAfterSheet = true; lightingOpen = false }, voice: spokenLighting).id(host) }
        .sheet(isPresented: $syncOpen) { LightShows(host: host, lamps: nil, palette: nil).id(host) }
        .onAppear { if let saved = try? LightScene.read() { scenes = saved } }
    }

    private func openSync() {
        if host.isEmpty { configure() } else { syncOpen = true }
    }

    private var dashboard: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    OrbitBanner(caption: Date.now.formatted(.dateTime.weekday(.wide).month().day()),
                                title: "Atlas", detail: connection)
                    CommandHome(speaker: { showSpeaker = true }, lights: { tab = 1 },
                                desktop: { stationOpen = true }, presenting: $commandOpen, ready: $commandReady) { request in
                        spokenLighting = request
                        lightingOpen = true
                    }
                    Text("Quick access").font(.title2.bold()).padding(.vertical, 6).accessibilityAddTraits(.isHeader)
                    if !commandReady {
                        Portal(icon: "lightbulb.2.fill", title: "Lights", detail: hue.bulbs.isEmpty ? "Set up a light" : "\(hue.bulbs.filter { $0.isOn }.count) of \(hue.bulbs.count) on · Last known") { tab = 1 }
                    }
                    Portal(icon: "thermometer.medium", title: "Climate", detail: "Thermostats in Apple Home") { showClimate = true }
                    if !commandReady {
                        Portal(icon: "hifispeaker.2.fill", title: "Speaker", detail: "Spotify volume and Light Sync") { showSpeaker = true }
                    }
                    Portal(icon: "tv", title: "TV remote", detail: "LG webOS via Atlas Core") { showTV = true }
                    if !commandReady {
                        Portal(icon: "desktopcomputer", title: "Workstation", detail: "PC controls and T3 Code") { stationOpen = true }
                    }
                    Portal(icon: "waveform", title: "Sync", detail: host.isEmpty ? "Connect a controller" : "Music, shows and screen") { openSync() }
                    Portal(icon: "swatchpalette", title: "Scenes", detail: "Browse the gallery") { galleryOpen = true }
                }.padding(20)
            }.background(Color.midnight)
        }
    }

    private var adaptiveHeader: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout())
    }

    private var lights: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    adaptiveHeader {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Devices").accessibilityAddTraits(.isHeader).font(.system(.largeTitle, design: .rounded, weight: .bold))
                            Button(action: configure) {
                                Label(connection, systemImage: hue.throughPC ? (hue.desktop?.isCore == true ? "server.rack" : "desktopcomputer") : "iphone")
                                    .font(.caption.weight(.semibold)).foregroundStyle(Color.amber)
                                    .frame(minHeight:44)
                            }.disabled(hue.busy || hue.draining).accessibilityHint("Choose a connection")
                        }
                        if !typeSize.isAccessibilitySize { Spacer() }
                        if !hue.bulbs.isEmpty {
                            Button { Task { await refresh() } } label: {
                                Image(systemName: "arrow.clockwise").font(.system(size:21,weight:.semibold))
                                    .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
                            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1).accessibilityLabel("Refresh all lights")
                        }
                    }
                    DeviceShortcuts(sync:openSync, television:{ showTV = true },
                                    assistant:{ lightingOpen = true }, station:{ stationOpen = true })
                    if hue.throughPC && hue.bulbs.isEmpty {
                        ContentUnavailableView {
                            Label(connection, systemImage: "desktopcomputer")
                        } description: {
                            Text(hue.desktop == nil ? "Check controller sharing or choose Phone to use nearby lights." : "Add lights on your controller, then refresh.")
                        } actions: { Button("Connection settings", action: configure).foregroundStyle(Color.amber) }
                    } else if hue.bulbs.isEmpty {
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
                        ScenesSection(hue: hue, dashboardVisible: $sceneIdle, scenes: $scenes)
                        VStack(spacing: 10) {
                            HStack {
                                Text("Atlas Lights").accessibilityAddTraits(.isHeader).font(.title2.bold())
                                Spacer()
                                NavigationLink { settings } label: {
                                    Image(systemName: "plus").frame(width: 44, height: 44)
                                }.accessibilityLabel("Add a light")
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 102), spacing: 10)], spacing: 10) {
                                ForEach(hue.bulbs) { bulb in bulbRow(bulb) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Color.midnight)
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
            .confirmationDialog("Remove from Atlas?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { bulb in
                Button("Remove \(bulb.name)", role: .destructive) { hue.edit(bulb, name: nil) }
            }
            .refreshable { await refresh() }
            .onAppear { devicesAtRoot = true; Diagnostics.log("App view appeared") }
            .onDisappear { devicesAtRoot = false }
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
                if hue.needsBluetooth, let usePC, !hue.busy {
                    Text("iPhone Bluetooth is off.").font(.footnote)
                    Button("Use controller", action: usePC)
                        .buttonStyle(.borderedProminent).foregroundStyle(Color.ink).disabled(hue.draining)
                } else {
                    Text(hue.message).font(.footnote).lineLimit(4)
                }
                Spacer()
                if hue.busy && !hue.throughPC { Button("Stop") { hue.cancel() }.disabled(hue.stopping) }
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
            Group {
            Section {
                Button(action: configure) { Label("Connection · " + connection, systemImage: "antenna.radiowaves.left.and.right") }
                    .disabled(hue.busy || hue.draining)
            }
            Section("Atlas Core") {
                NavigationLink { RoutineDesk() } label: { Label("Automations",systemImage:"clock.arrow.circlepath") }
                NavigationLink { NetworkDashboard() } label: { Label("Network", systemImage:"network") }
                NavigationLink { AtlasWatchView() } label: {
                    Label("Watch & device access", systemImage:"waveform.path.ecg")
                }
            }
            Section("Personalize") {
                NavigationLink { LayoutEditor(bulbs: hue.bulbs) } label: {
                    Label("Widget layout", systemImage: "square.grid.2x2")
                }
                NavigationLink { SiriGuide() } label: {
                    Label("Siri & Shortcuts", systemImage: "waveform")
                }
            }
            if !hue.throughPC {
            discovery
            Section("Experimental") {
                NavigationLink { NetworkSetup(hue: hue) } label: {
                    Label("Add network light", systemImage: "wifi")
                }
                Text("WiZ, LIFX and Govee LAN • Hue Bridge and Matter via Home Assistant")
                    .font(.caption).foregroundStyle(.secondary)
            }
            } else {
                Section("Controller lights") { Text("Add and manage lamps on your controller. Match them under Connection to use your phone’s names and rooms.") }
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
                        Label("Atlas Pro", systemImage: "sparkles").font(.headline)
                        Spacer()
                        Text(store.isPro ? "Active" : "One-time upgrade").font(.caption)
                    }
                }
            } footer: {
                Text("Atlas is an independent app for compatible Philips Hue Bluetooth lights. It is not affiliated with Signify.")
            }
            Section {
                NavigationLink { DebugLog() } label: {
                    Label("Debug log", systemImage: "stethoscope")
                }
            } footer: { Text("Atlas  ·  Build \(Diagnostics.build)") }
                    }.listRowBackground(Color.ink)
        }.scrollContentBackground(.hidden).background(Color.midnight).navigationTitle("More")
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
                    PowerIcon(lit: lit, color: glow, size: 64, pending: pendingPower != nil)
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
        .modifier(LightPanelStyle(lit: lit, glow: glow, second: second))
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

    private func power(_ id: String, title: String, lit: Bool, color: Color, size: CGFloat) -> some View {
        Button { Task { await hue.run(.toggle, id: id) } } label: {
            PowerIcon(lit: lit, color: color, size: size)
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
        return VStack(spacing: 5) {
            Button {
                editor = EditorTarget(id: id, title: title, draft: bulb.editorLook)
            } label: {
                VStack(spacing: 6) {
                    LampMark(color: bulb.glow, lit: bulb.isOn, size: 42)
                    Text(title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .minimumScaleFactor(0.8).multilineTextAlignment(.center)
                    if hue.unreachable.contains(bulb.id) {
                        Text("Last known").foregroundStyle(Color.amber)
                        Text(bulb.confirmed, style: .relative)
                    } else if bulb.isOn, let brightness = bulb.brightness {
                        Text("\(Int(brightness.rounded()))%")
                    } else { Text(bulb.isOn ? "On" : "Off") }
                }.font(.caption).frame(maxWidth: .infinity, minHeight: 104).contentShape(Rectangle())
            }.disabled(hue.busy).accessibilityHint("Adjust color and brightness")
            Divider()
            HStack(spacing: 0) {
                Menu {
                    Button("Turn on") { Task { await hue.run(.on, id: id) } }
                    Button("Turn off") { Task { await hue.run(.off, id: id) } }
                    if !hue.throughPC { Button("Rename or set room") { name = bulb.name; room = bulb.room ?? ""; editing = bulb } }
                    NavigationLink("Set scene") {
                        SceneGallery(hue: hue, scenes: .constant([]), target: bulb.id)
                    }
                    if let names = hue.desktop?.scenes, !names.isEmpty {
                        Menu("Saved on controller") {
                            ForEach(names, id: \.self) { name in
                                Button(name) { Task { await hue.applySavedPC(name, to: bulb.id) } }
                            }
                        }
                    }
                    Button("Check power") { Task { await hue.run(.on, id: id, capture: true) } }
                    if !hue.throughPC { Button("Remove", role: .destructive) { removing = bulb } }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(.secondary)
                }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1).accessibilityLabel("Manage \(title)")
                power(id, title: title, lit: bulb.isOn, color: bulb.glow, size: 44)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 5)
        .background(LinearGradient(colors: [bulb.glow.opacity(bulb.isOn ? 0.38 : 0.12), .white.opacity(0.065)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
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
        .scrollContentBackground(.hidden).background(Color.midnight).navigationTitle("Debug log")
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
