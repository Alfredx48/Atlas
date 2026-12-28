import SwiftUI

struct UnifiedHome: View {
    @ObservedObject var phone: HueController
    @StateObject private var pc = HueController.pc
    @Environment(\.scenePhase) private var phase
    @AppStorage("desktopAddress") private var host = ""
    @AppStorage("routeChoice") private var choice = RouteChoice.automatic
    @State private var usingPC = false
    @State private var settings = false
    @State private var initialized = false
    @State private var dashboardVisible = true

    private var selected: HueController { usingPC ? pc : phone }
    private var idle: Bool { !phone.busy && !pc.busy && !phone.draining && !pc.draining }
    private var connection: String {
        if !usingPC {
            if choice == .automatic && !host.isEmpty && pc.offline { return "Automatic · PC offline · Phone" }
            if choice == .automatic && !host.isEmpty { return "Automatic · Bluetooth" }
            return phone.bulbs.contains { $0.network != nil } ? "Phone" : "Phone · Bluetooth"
        }
        if pc.offline { return "PC offline" }
        if pc.desktop == nil { return "Connecting to PC…" }
        let network = pc.desktop?.usedHomeWiFi == true ? "Home Wi-Fi" : (NetworkLight.tailscaleAddress(host) ? "Tailscale" : "Home network")
        return (choice == .phone ? "PC fallback · " : choice == .automatic ? "Automatic · PC · " : "PC · ") + network
    }

    var body: some View {
        Group {
            if initialized {
                Home(hue: selected, connection: connection, dashboardVisible: $dashboardVisible,
                     usePC: !usingPC && !host.isEmpty ? switchToPC : nil) {
                    settings = true
                }.id(usingPC)
            } else { ProgressView() }
        }
        .sheet(isPresented: $settings, onDismiss: { selectRoute(manual: true) }) {
            ConnectionSettings(phone: phone, pc: pc, choice: $choice, host: $host)
        }
        .onChange(of: phase, initial: true) { _, next in
            if !initialized {
                if !host.isEmpty && pc.desktopHost != host { pc.configurePC(host) }
                usingPC = wantsPC
                initialized = true
                pc.publishActions()
            }
            if next != .inactive {
                phone.setForeground(next == .active && preparePhone, keepReady: next == .background && choice == .automatic)
            }
        }
        // Worker connect, disconnect and expiry events invalidate the observed
        // controller. Wait for an idle dashboard before changing its identity.
        .onChange(of: phase == .active && dashboardVisible && !settings && idle && wantsPC != usingPC) { _, needed in
            if needed { selectRoute(manual: false) }
        }
        .task(id: "\(phase)-\(host)-\(choice.rawValue)-\(settings)") {
            guard phase == .active, !host.isEmpty, !settings else { return }
            var first = true
            while !Task.isCancelled {
                if pc.desktopHost != host { pc.configurePC(host) }
                guard idle else {
                    do { try await Task.sleep(for: .milliseconds(500)) }
                    catch { return }
                    continue
                }
                if preparePhone && usingPC { phone.setForeground(true) }
                await pc.pollPC(refresh: first && usingPC)
                guard !Task.isCancelled else { return }
                first = false
                selectRoute(manual: false)
                do { try await Task.sleep(for: .seconds(pc.offline ? 6 : 15)) }
                catch { return }
            }
        }
    }

    private var preparePhone: Bool {
        host.isEmpty || choice == .phone || (choice == .automatic && (phone.matched || !usingPC))
    }

    private var wantsPC: Bool {
        if choice == .phone && phone.bulbs.contains(where: { $0.network != nil }) { return false }
        return choice.usesPC(host: host, offline: pc.offline, linked: phone.matched,
                      bluetoothReady: phone.bluetoothReady())
    }

    private func switchToPC() {
        guard idle, !host.isEmpty else { return }
        phone.dismissMessage()
        choice = .pc
        selectRoute(manual: true)
    }

    private func selectRoute(manual: Bool) {
        guard idle, manual || (dashboardVisible && !settings) else { return }
        let next = wantsPC
        pc.publishActions()
        let changed = next != usingPC
        usingPC = next
        if changed || manual { phone.setForeground(phase == .active && preparePhone) }

    }
}

private struct ConnectionSettings: View {
    @ObservedObject var phone: HueController
    @ObservedObject var pc: HueController
    @Binding var choice: RouteChoice
    @Binding var host: String
    @Environment(\.dismiss) private var dismiss
    @State private var links = LampLinks.saved
    @State private var address = ""
    @State private var code = ""
    @State private var tailscale = true
    @State private var working = false
    @AppStorage("desktopHomeAddress") private var homeIP = ""
    @State private var forgetting = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                if host.isEmpty { pairing } else {
                    Section {
                        Picker("Connection", selection: $choice) {
                            ForEach(RouteChoice.allCases, id: \.self) { Text($0.rawValue) }
                        }.pickerStyle(.segmented)
                        Label(host, systemImage: "desktopcomputer")
                        if NetworkLight.tailscaleAddress(host) {
                            TextField("Home Wi-Fi IP (optional)", text: $homeIP).keyboardType(.decimalPad)
                            Text(homeIP.isEmpty ? "Enable home access on Windows, then enter the PC’s local IP or check once over Tailscale." :
                                 (NetworkLight.privateAddress(homeIP) ? "Uses home Wi-Fi first, then Tailscale." : "Enter a private IPv4 address."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Check PC connection") { check() }
                        if choice == .phone {
                            Text("Phone prefers direct control and switches to the PC if Bluetooth disconnects.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Match every light below. Automatic prefers connected Bluetooth lights and uses your PC or Raspberry Pi when the connection is unavailable.")
                    }
                    if let snapshot = pc.desktop, !phone.bulbs.isEmpty {
                        Section {
                            ForEach(snapshot.lamps) { lamp in
                                Picker(lamp.name, selection: Binding<UUID?>(get: {
                                    links.links[lamp.id]
                                }, set: { value in
                                    links.link(lamp.id, to: value)
                                    LampLinks.saved = links
                                    try? pc.applySnapshot(snapshot)
                                })) {
                                    Text("Not matched").tag(UUID?.none)
                                    ForEach(phone.bulbs) { bulb in
                                        Text(bulb.label(in: phone.bulbs)).tag(Optional(bulb.id))
                                    }
                                }
                            }
                        } header: { Text("Match PC lights to phone lights") } footer: {
                            Text(links.complete(for: phone.bulbs.map(\.id)) ?
                                 "All lights matched. Both connections use your phone’s names, rooms and scenes." :
                                 "Choose the same physical light on each device. Each phone light can only be matched once.")
                        }
                    }
                    Section {
                        Button("Forget PC", role: .destructive) { forgetting = true }
                            .confirmationDialog("Remove this PC and its saved code?", isPresented: $forgetting) {
                                Button("Forget PC", role: .destructive) {
                                    try? DesktopClient.remember(nil)
                                    UserDefaults.standard.removeObject(forKey: AssistantUndo.storageKey)
                                    homeIP = ""
                                    host = ""
                                    choice = .automatic
                                    LampLinks.saved = LampLinks()
                                    pc.configurePC("")
                                    dismiss()
                                }
                            }
                    } footer: { Text("Widgets and Siri use this connection too. Unlock your iPhone for PC control.") }
                }
                if !error.isEmpty { Text(error).foregroundStyle(Color.amber) }
                if working { ProgressView("Contacting PC…") }
            }
            .navigationTitle("Connection")
            .toolbar { Button("Done") { dismiss() } }
            .disabled(working)
            .interactiveDismissDisabled(working)
        }
    }

    private var pairing: some View {
        Section {
            Picker("Network", selection: $tailscale) {
                Text("Home network").tag(false)
                Text("Tailscale").tag(true)
            }.pickerStyle(.segmented)
            TextField(tailscale ? "PC Tailscale IP (100.x.x.x)" : "PC address", text: $address).keyboardType(.decimalPad)
            SecureField("32-character pairing code", text: $code)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Connect") { check() }
                .disabled(!(tailscale ? NetworkLight.tailscaleAddress(address) : NetworkLight.privateAddress(address)) || DesktopClient.key(code) == nil)
        } header: { Text("Connect to PC or Raspberry Pi") } footer: {
            Text("Use Phone remote on Windows or the phone sharing code on your Raspberry Pi. Enter the address and code for one computer.")
        }
    }

    private func check() {
        let destination = host.isEmpty ? address : host
        guard let key = host.isEmpty ? DesktopClient.key(code) : DesktopClient.savedKey() else {
            error = "Forget this PC and enter the pairing code again."
            return
        }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                let state = try await DesktopClient.send(DesktopRequest(action: "list"), host: destination, key: key)
                if host.isEmpty {
                    try DesktopClient.remember(key)
                    pc.configurePC(destination)
                    host = destination
                    homeIP = DesktopClient.homeCandidate(host: destination, paired: destination, address: state.homeAddress) ?? ""
                    choice = .automatic
                    code = ""
                }
                try pc.applySnapshot(state)
                links = LampLinks.saved
                let network = state.usedHomeWiFi == true ? "Home Wi-Fi" : (NetworkLight.tailscaleAddress(destination) ? "Tailscale" : "Home network")
                error = "PC connected · " + network
            } catch { self.error = "Check the PC address, code and network connection." }
        }
    }
}
