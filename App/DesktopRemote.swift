import SwiftUI

struct DesktopRemote: View {
    @AppStorage("desktopMode") private var enabled = false
    @AppStorage("desktopAddress") private var address = ""
    @State private var code = ""
    @State private var state: DesktopState?
    @State private var target: String?
    @State private var busy = false
    @State private var notice = ""
    @State private var brightness = 50.0

    var body: some View {
        NavigationStack {
            List {
                if let state {
                    Section {
                        Label(address, systemImage: "desktopcomputer")
                        Button("Refresh lights") { send("refresh") }
                        Button("Forget PC", role: .destructive) {
                            try? DesktopClient.remember(nil)
                            self.state = nil
                            target = nil
                            notice = ""
                            address = ""
                        }
                    }
                    if state.lamps.isEmpty {
                        Text("Add lights in Glowharp on your PC, then refresh.")
                    } else {
                        controls(state)
                    }
                } else {
                    Section {
                        TextField("PC address", text: $address).keyboardType(.decimalPad)
                        SecureField("32-character pairing code", text: $code)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        Button("Connect") { send("list", pairingKey: DesktopClient.key(code)) }
                            .disabled(!NetworkLight.privateAddress(address) || DesktopClient.key(code) == nil)
                    } header: {
                        Text("Connect to Windows")
                    } footer: {
                        Text("Use the same home network. In Glowharp on your PC, choose Phone remote and share on your home address. Enter the address and code shown there. Allow Local Network access when asked.")
                    }
                }
                Section {
                    Button("Return to phone controls") { enabled = false }
                } footer: {
                    Text("Widgets and Siri still use lights set up on this phone.")
                }
            }
            .disabled(busy)
            .safeAreaInset(edge: .bottom) {
                if busy || !notice.isEmpty {
                    HStack {
                        if busy { ProgressView() }
                        Text(busy ? "Waiting for PC…" : notice).font(.footnote)
                    }.padding().frame(maxWidth: .infinity).background(.regularMaterial)
                }
            }
            .navigationTitle("Desktop mode")
            .task {
                if state == nil, !address.isEmpty, let key = DesktopClient.savedKey() {
                    send("list", pairingKey: key)
                }
            }
        }
    }

    @ViewBuilder private func controls(_ state: DesktopState) -> some View {
        Section("Control") {
            Picker("Lights", selection: $target) {
                Text("All lights").tag(String?.none)
                ForEach(state.lamps) { lamp in Text(lamp.name).tag(Optional(lamp.id)) }
            }.onChange(of: target) { _, _ in syncLevel(state) }
            HStack {
                ForEach(["Off", "On"], id: \.self) { title in
                    Button { send(title.lowercased()) } label: {
                        Text(title).frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                }
            }
            Slider(value: $brightness, in: 1...100, step: 1) { Text("Brightness") }
            Button("Set brightness to \(Int(brightness))%") { send("level", level: Int(brightness)) }
            if !state.scenes.isEmpty {
                Menu("Saved scenes") {
                    ForEach(state.scenes, id: \.self) { name in
                        Button(name) { send("scene", scene: name) }
                    }
                }
            }
            NavigationLink("Built-in scenes") {
                List(state.recipes) { recipe in
                    Button(recipe.name) { send("recipe", scene: String(recipe.id)) }
                }
                .disabled(busy)
                .navigationTitle("Built-in scenes")
                .safeAreaInset(edge: .bottom) {
                    Text(busy ? "Waiting for PC…" : notice).padding().background(.regularMaterial)
                }
            }
        }
        Section("Last known on PC") {
            ForEach(state.lamps) { lamp in
                LabeledContent(lamp.name, value: status(lamp))
            }
        }
    }

    private func status(_ lamp: DesktopState.Lamp) -> String {
        if lamp.failed { return "Unreachable" }
        guard let on = lamp.on else { return "Unknown" }
        return on ? lamp.level.map { "On · \($0)%" } ?? "On" : "Off"
    }

    private func syncLevel(_ snapshot: DesktopState) {
        let levels = Set(snapshot.lamps.filter { target == nil || $0.id == target }.compactMap(\.level))
        brightness = levels.count == 1 ? Double(max(1, levels.first ?? 50)) : 50
    }

    private func send(_ action: String, level: Int? = nil, scene: String? = nil, pairingKey: Data? = nil) {
        guard !busy else { return }
        guard let key = pairingKey ?? DesktopClient.savedKey() else {
            state = nil
            notice = "Enter the PC’s pairing code again."
            return
        }
        busy = true
        let request = DesktopRequest(action: action, target: action == "refresh" ? nil : target,
                                     level: level, scene: scene)
        Task { @MainActor in
            defer { busy = false }
            do {
                let snapshot = try await DesktopClient.send(request, host: address, key: key)
                if pairingKey != nil && key != DesktopClient.savedKey() { try DesktopClient.remember(key) }
                code = ""
                state = snapshot
                if !snapshot.lamps.contains(where: { $0.id == target }) { target = nil }
                syncLevel(snapshot)
                notice = snapshot.message
            } catch {
                notice = "No confirmation. Check the PC address, sharing code and local network access. Refresh before repeating a change."
            }
        }
    }
}
