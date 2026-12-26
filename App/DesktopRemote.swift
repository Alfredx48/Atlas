import SwiftUI

struct DesktopRemote: View {
    @AppStorage("desktopMode") private var enabled = false
    @AppStorage("desktopAddress") private var savedAddress = ""
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var tailscale = false
    @State private var reconnecting = false
    @State private var revision = 0
    @State private var uncertain = false
    @State private var code = ""
    @State private var state: DesktopState?
    @State private var activeScene: SceneMatch?
    @State private var needsRefresh = true
    @State private var busy = false
    @State private var notice = ""

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSettings = false
    @State private var forgetting = false
    @State private var pendingPower: String?
    @State private var pendingLevel: DesktopRequest?

    var body: some View {
        NavigationStack {
            if let snapshot = state {
                dashboard(snapshot)
                    .navigationDestination(for: String.self) { id in
                        if let current = state, let lamp = current.lamps.first(where: { $0.id == id }) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 24) {
                                    panel([lamp], title: lamp.name, id: id)
                                    scenes(current, title: lamp.name, id: id)
                                }.padding(20)
                            }.background(Color.ink).navigationTitle("Light").navigationBarTitleDisplayMode(.inline)
                        } else {
                            ContentUnavailableView("Light unavailable", systemImage: "lightbulb.slash")
                        }
                    }
            } else {
                settings
            }
        }
        .safeAreaInset(edge: .bottom) { statusBar }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                settings.toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showSettings = false }
                    }
                }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await checkConnection()
                do { try await Task.sleep(for: .seconds(reconnecting || needsRefresh ? 6 : 20)) }
                catch { return }
            }
        }
    }

    private var settings: some View {
        List {
            if state != nil || reconnecting {
                Section("Connected PC") {
                    Label(NetworkLight.tailscaleAddress(savedAddress) ? "Tailscale · " + savedAddress : savedAddress,
                          systemImage: "desktopcomputer")
                    if reconnecting { Text("Reconnecting to PC…").foregroundStyle(.secondary) }
                    Button("Reconnect") { showSettings = false; send("list") }
                    Button("Forget PC", role: .destructive) { forgetting = true }
                        .confirmationDialog("Remove the saved PC address and pairing code?", isPresented: $forgetting) {
                            Button("Forget PC", role: .destructive) {
                                revision += 1
                                reconnecting = false
                                uncertain = false
                                savedAddress = ""
                                try? DesktopClient.remember(nil)
                                state = nil
                                activeScene = nil
                                needsRefresh = true
                                notice = ""
                                address = ""
                                showSettings = false
                            }
                        }
                }
            } else {
                Section {
                    Picker("Connection", selection: $tailscale) {
                        Text("Home network").tag(false)
                        Text("Tailscale").tag(true)
                    }.pickerStyle(.segmented)
                    TextField(tailscale ? "PC Tailscale IP (100.x.x.x)" : "PC address", text: $address).keyboardType(.decimalPad)
                    SecureField("32-character pairing code", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Connect") { send("list", pairingKey: DesktopClient.key(code)) }
                        .disabled(!(tailscale ? NetworkLight.tailscaleAddress(address) : NetworkLight.privateAddress(address)) || DesktopClient.key(code) == nil)
                } header: {
                    Text("Connect to Windows")
                } footer: {
                    Text(tailscale ? "Connect both devices to the same Tailscale network. In Glowharp on Windows, choose Phone remote → Share via Tailscale. Enter the displayed address and code." : "Use the same home network. In Glowharp on your PC, choose Phone remote and share on your home address. Enter the address and code shown there. Allow Local Network access when asked.")
                }
            }
            Section {
                Button("Return to phone controls") { enabled = false }
            } footer: {
                Text("Widgets and Siri still use lights set up on this phone.")
            }
        }
        .disabled(busy)
        .navigationTitle("Desktop mode")
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Glowharp").font(.system(.largeTitle, design: .rounded, weight: .bold)).accessibilityAddTraits(.isHeader)
                Label("Desktop mode", systemImage: "desktopcomputer").font(.caption.weight(.medium)).foregroundStyle(Color.amber)
            }
            Spacer()
            Button { send("refresh") } label: {
                Image(systemName: "arrow.clockwise").font(.title3)
                    .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
            }.disabled(busy).accessibilityLabel("Refresh all lights")
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.title3)
                    .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
            }.disabled(busy).accessibilityLabel("Desktop settings")
        }
    }

    private func dashboard(_ snapshot: DesktopState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if snapshot.lamps.isEmpty {
                    ContentUnavailableView("No lights on PC", systemImage: "lightbulb",
                                           description: Text("Add lights in Glowharp on Windows, then refresh."))
                } else {
                    panel(snapshot.lamps, title: "All lights", id: nil)
                    scenes(snapshot, title: "All lights", id: nil)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("My lights").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        ForEach(snapshot.lamps) { lamp in row(lamp) }
                    }
                }
            }.padding(.horizontal, 20).padding(.vertical, 16)
        }
        .background(Color(red: 0.045, green: 0.048, blue: 0.063))
        .toolbar(.hidden, for: .navigationBar)
        .buttonStyle(.plain)
        .refreshable { send("refresh") }
    }

    private func scenes(_ snapshot: DesktopState, title: String, id: String?) -> some View {
        DesktopScenes(snapshot: snapshot, title: title, activeScene: id == nil ? activeScene : nil) { action, value in
            send(action, target: id, scene: value)
        }.disabled(busy || reconnecting)
    }

    private var adaptiveRow: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
            AnyLayout(HStackLayout(spacing: 8))
    }

    private func panel(_ lamps: [DesktopState.Lamp], title: String, id: String?) -> some View {
        let active = lamps.filter { $0.on == true }
        let glow = active.first?.look?.color ?? Color.amber
        let missing = lamps.filter(\.failed).count
        return VStack(spacing: 20) {
            adaptiveRow {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(.title, design: .rounded, weight: .bold)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Circle().fill(active.isEmpty ? Color.gray : glow).frame(width: 7, height: 7)
                        Text(id == nil ? "\(active.count) of \(lamps.count) on" : status(lamps[0]))
                            .font(.subheadline.weight(.medium))
                    }.foregroundStyle(.white.opacity(0.8))
                    if missing > 0 && id == nil {
                        Text("\(missing) unreachable").font(.caption.bold()).foregroundStyle(Color.amber)
                    }
                    Text("Last known on PC").font(.caption).foregroundStyle(.white.opacity(0.78))
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                power(id, title: title, lit: !active.isEmpty, color: glow, size: 64)
            }
            DesktopBrightness(levels: active.compactMap(\.level), count: active.count, title: title,
                              pending: pendingLevel?.target == id ? pendingLevel?.level : nil) {
                send("level", target: id, level: $0)
            }
        }
        .modifier(LightPanelStyle(lit: !active.isEmpty, glow: glow, second: active.last?.look?.color ?? glow))
        .disabled(busy || reconnecting)
    }

    private func power(_ id: String?, title: String, lit: Bool, color: Color, size: CGFloat) -> some View {
        Button { send(lit ? "off" : "on", target: id) } label: {
            PowerIcon(lit: lit, color: color, size: size, pending: pendingPower == (id ?? "all"))
        }.buttonStyle(.plain)
        .contextMenu {
            Button("Turn off") { send("off", target: id) }
            Button("Turn on") { send("on", target: id) }
        }
        .accessibilityLabel("Toggle \(title)")
        .accessibilityValue(lit ? "On" : "Off")
        .accessibilityAction(named: "Turn off") { send("off", target: id) }
        .accessibilityAction(named: "Turn on") { send("on", target: id) }
    }

    private func row(_ lamp: DesktopState.Lamp) -> some View {
        let lit = lamp.on == true
        let glow = lamp.look?.color ?? Color.amber
        return adaptiveRow {
            NavigationLink(value: lamp.id) {
                HStack(spacing: 12) {
                    LampMark(color: lit ? glow : .secondary, lit: lit)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lamp.name).font(.headline)
                        Text(status(lamp)).font(.caption).foregroundStyle(lamp.failed ? Color.amber : .secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.accessibilityHint("Adjust brightness or set a scene for this light")
            Menu {
                Button("Turn on") { send("on", target: lamp.id) }
                Button("Turn off") { send("off", target: lamp.id) }
                Button("Check power") { send("refresh", target: lamp.id) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(.secondary)
            }.accessibilityLabel("Manage \(lamp.name)")
            power(lamp.id, title: lamp.name, lit: lit, color: glow, size: 44)
        }
        .padding(15).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 23))
        .disabled(busy || reconnecting)
    }

    @ViewBuilder private var statusBar: some View {
        if busy || reconnecting || uncertain || !notice.isEmpty {
            HStack {
                if busy || reconnecting { ProgressView() }
                if busy { Text("Waiting for PC…") }
                else if reconnecting { Text("Reconnecting to PC…") }
                else if uncertain { Text("Last change unconfirmed. Refresh before repeating it.") }
                else { Text(notice) }
                Spacer()
                if !busy && !reconnecting && !uncertain {
                    Button { notice = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("Dismiss message")
                }
            }.font(.footnote).padding(.horizontal).frame(minHeight: 52).background(.regularMaterial)
        }
    }

    private func status(_ lamp: DesktopState.Lamp) -> String {
        if lamp.failed { return "Unreachable" }
        guard let on = lamp.on else { return "Unknown" }
        return on ? lamp.level.map { "On · \($0)%" } ?? "On" : "Off"
    }

    private func updateScene(_ snapshot: DesktopState, applied: (key: String, name: String)? = nil) {
        guard !snapshot.lamps.contains(where: { $0.failed || $0.on == nil }) else {
            activeScene = nil
            return
        }
        let readings = snapshot.lamps.map {
            SceneMatch.Reading(on: $0.on == true, level: $0.level, tone: $0.tone)
        }
        activeScene = SceneMatch.resolve(readings, applied: applied)
    }

    // Read bulbs on entry and after a disconnect. Normal polls only read the PC cache.
    @MainActor private func checkConnection() async {
        guard !busy, !savedAddress.isEmpty, let key = DesktopClient.savedKey() else { return }
        let started = revision
        if state == nil { reconnecting = true }
        do {
            let refresh = needsRefresh || reconnecting
            let snapshot = try await DesktopClient.send(DesktopRequest(action: refresh ? "refresh" : "list"), host: savedAddress, key: key)
            guard !Task.isCancelled, revision == started else { return }
            if refresh {
                needsRefresh = snapshot.message.contains("busy")
                notice = snapshot.message == "\(snapshot.lamps.count) of \(snapshot.lamps.count) confirmed" ? "" : snapshot.message
            }
            if !needsRefresh { updateScene(snapshot) } else { activeScene = nil }
            state = snapshot
            reconnecting = false
        } catch {
            if !Task.isCancelled && revision == started { reconnecting = true; activeScene = nil }
        }
    }

    private func send(_ action: String, target: String? = nil, level: Int? = nil, scene: String? = nil, pairingKey: Data? = nil) {
        guard !busy, !reconnecting || action == "list" || action == "refresh" else { return }
        guard let key = pairingKey ?? DesktopClient.savedKey() else {
            state = nil
            notice = "Enter the PC’s pairing code again."
            return
        }
        revision += 1
        let host = pairingKey == nil ? savedAddress : address
        busy = true
        if action == "on" || action == "off" { pendingPower = target ?? "all" }
        let request = DesktopRequest(action: action == "list" ? "refresh" : action, target: target,
                                     level: level, scene: scene)
        if action == "level" { pendingLevel = request }
        Task { @MainActor in
            defer { busy = false; pendingPower = nil; pendingLevel = nil }
            do {
                let snapshot = try await DesktopClient.send(request, host: host, key: key)
                if pairingKey != nil && key != DesktopClient.savedKey() { try DesktopClient.remember(key) }
                savedAddress = host
                reconnecting = false
                code = ""
                state = snapshot
                let expected = target == nil ? snapshot.lamps.count : 1
                let confirmed = snapshot.message == "\(expected) of \(expected) confirmed"
                var applied: (key: String, name: String)?
                if confirmed && target == nil, let scene {
                    if action == "recipe", let recipe = snapshot.recipes.first(where: { String($0.id) == scene }) {
                        applied = ("preset-\(scene)", recipe.name)
                    } else if action == "scene" { applied = ("pc-\(scene)", scene) }
                }
                if request.action == "refresh" && target == nil {
                    needsRefresh = snapshot.message.contains("busy")
                    if confirmed { uncertain = false }
                }
                if confirmed { updateScene(snapshot, applied: applied) }
                else { activeScene = nil }
                notice = action == "list" || confirmed ? "" : snapshot.message
                if confirmed && (action == "scene" || action == "recipe") {
                    notice = snapshot.message
                    let sent = revision
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        if revision == sent && notice == snapshot.message { notice = "" }
                    }
                }
            } catch {
                if pairingKey == nil {
                    reconnecting = true
                    activeScene = nil
                    if action != "refresh" && action != "list" { uncertain = true }
                }
                notice = "No confirmation. Check the PC address, sharing code and local network access. Refresh before repeating a change."
            }
        }
    }
}

// Track a drag locally so a status poll cannot move the thumb underneath the user.
private struct DesktopBrightness: View {
    let levels: [Int]
    let count: Int
    let title: String
    let pending: Int?
    let commit: (Int) -> Void
    @State private var editing = false
    @State private var draft: Double?

    private var value: Double {
        if let draft { return draft }
        if let pending { return Double(pending) }
        return max(1, min(100, Double(levels.reduce(0, +)) / Double(max(1, levels.count))))
    }

    private var label: String {
        if let draft { return "\(Int(draft))%" }
        if let pending { return "Setting \(pending)%" }
        if count == 0 { return "Off" }
        if count != levels.count { return "Unknown" }
        return Set(levels).count > 1 ? "Mixed" : "\(Int(value))%"
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Label("Brightness", systemImage: "sun.max.fill")
                Spacer()
                Text(label).monospacedDigit().contentTransition(.numericText())
            }.font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { draft = $0 }),
                   in: 1...100, step: 1, onEditingChanged: { dragging in
                editing = dragging
                if !dragging { applyDraft() }
            })
            // Keyboard and track taps can change the binding without an editing-end callback.
            .task(id: draft) {
                guard draft != nil, !editing else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                if !editing && !Task.isCancelled { applyDraft() }
            }
            .tint(.white).accessibilityLabel("\(title) brightness").accessibilityValue(label)
            .accessibilityAdjustableAction { direction in
                commit(max(1, min(100, Int(value) + (direction == .increment ? 1 : -1))))
            }
        }
    }

    private func applyDraft() {
        guard let draft else { return }
        self.draft = nil
        commit(Int(draft.rounded()))
    }
}
