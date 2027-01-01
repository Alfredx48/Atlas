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
            if choice == .automatic && !host.isEmpty && pc.offline { return "Automatic · Controllers offline · Phone" }
            if choice == .automatic && !host.isEmpty { return "Automatic · Bluetooth" }
            return phone.bulbs.contains { $0.network != nil } ? "Phone" : "Phone · Bluetooth"
        }
        let preferred = DesktopClient.routes.title(host)
        if pc.offline { return choice == .pc ? "\(preferred) offline" : "Controllers offline" }
        guard let state = pc.desktop else { return "Connecting to \(preferred)…" }
        let connected = state.contactedHost ?? host
        let network = state.usedHomeWiFi == true ? "Home Wi-Fi" : (NetworkLight.tailscaleAddress(connected) ? "Tailscale" : "Home network")
        let prefix = choice == .automatic ? "Automatic · " : ""
        let fallback = connected != host || choice == .phone ? " fallback" : ""
        return prefix + state.controllerName + fallback + " · " + network
    }

    var body: some View {
        Group {
            if initialized {
                Home(hue: selected, connection: connection, dashboardVisible: $dashboardVisible,
                     usePC: !usingPC && !host.isEmpty ? switchToPC : nil) {
                    settings = true
                }.id(usingPC)
            } else { ProgressView("Connecting…") }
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
    @State private var adding = false
    @State private var openSpeaker = false
    @ObservedObject private var discovery = NearbyControllers.shared
    @State private var approval = ""
    @State private var invitation: Task<Void,Never>?
    private var available: [NearbyControllers.Candidate] {
        discovery.found.filter { $0.core ? DesktopClient.coreHost == nil : DesktopClient.desktopHost == nil }
    }
    @State private var homeIP = ""
    private func loadHomeIP() {
        homeIP = UserDefaults.standard.string(forKey: DesktopClient.routes.homeKey(host)) ?? ""
    }
    @State private var forgetting = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                if !error.isEmpty { Text(error).foregroundStyle(Color.amber) }
                if !approval.isEmpty {
                    Section("Approve on your PC") {
                        Text(approval).font(.title.monospaced().bold()).textSelection(.enabled)
                        Text("Only approve if Windows shows this same number. This grants this phone access to PC controls, lights and desktop AI.")
                        Button("Cancel request",role:.cancel) { invitation?.cancel() }
                    }.listRowBackground(Color.ink)
                } else {
                Section {
                    Button { openSpeaker = true } label: {
                        Label("Atlas Speaker · Pair or manage a Pi", systemImage: "hifispeaker.2.fill")
                    }.disabled(working)
                }.listRowBackground(Color.ink)
                if DesktopClient.routes.hosts.count < 2 {
                    Section("Nearby on Wi-Fi") {
                        ForEach(available) { device in
                            Button {
                                if device.core {
                                    adding = true
                                    address = device.address
                                    tailscale = false
                                    code = ""
                                    error = "Enter your private Atlas Core code below."
                                } else { invite(device.address) }
                            } label: {
                                VStack(alignment:.leading,spacing:6) {
                                    Label(device.core ? "Pair Atlas Core" : "Pair Atlas Desktop",
                                          systemImage:device.core ? "server.rack" : "desktopcomputer")
                                    Text(device.address).font(.caption).foregroundStyle(.secondary)
                                }.frame(minHeight:48)
                            }.disabled(working)
                        }
                        if available.isEmpty {
                            Text(discovery.unavailable ? "Check Local Network access for Atlas in Settings." : "Looking for controllers on this Wi-Fi network…")
                            Button("Search again") { discovery.active(true) }
                        }
                    }.listRowBackground(Color.ink)
                }
                if host.isEmpty || adding {
                    pairing
                    if adding { Button("Cancel pairing") { adding = false; error = ""; code = "" } }
                } else {
                    Section {
                        Picker("Connection", selection: $choice) {
                            ForEach(RouteChoice.allCases, id: \.self) { Text($0 == .pc ? "Remote" : $0.rawValue) }
                        }.pickerStyle(.segmented)
                        ForEach(DesktopClient.routes.hosts, id: \.self) { candidate in
                            Button {
                                choice = .pc
                                select(candidate)
                            } label: {
                                HStack {
                                    Label(DesktopClient.routes.title(candidate), systemImage: candidate == DesktopClient.coreHost ? "server.rack" : "desktopcomputer")
                                    Spacer()
                                    Text(candidate).font(.caption)
                                    if candidate == host { Image(systemName: "checkmark") }
                                }
                            }
                        }
                        if NetworkLight.tailscaleAddress(host) {
                            TextField("Home Wi-Fi IP (optional)", text: $homeIP)
                                .keyboardType(.decimalPad)
                                .onChange(of: homeIP) { _, address in
                                    UserDefaults.standard.set(address, forKey: DesktopClient.routes.homeKey(host))
                                }
                            Text(homeIP.isEmpty ? "Atlas looks for this controller automatically. Enter a Wi-Fi address only if needed." :
                                 (NetworkLight.privateAddress(homeIP) ? "Uses home Wi-Fi first, then Tailscale." : "Enter a private IPv4 address."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Check selected connection") { check() }
                        if choice == .phone {
                            Text("Phone prefers direct control and switches to a controller if Bluetooth disconnects.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Automatic prefers matched Bluetooth lights, then Atlas Core, then Atlas Desktop. Tap a controller to use only that remote.")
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
                        } header: { Text("Match controller lights to phone lights") } footer: {
                            Text(links.complete(for: phone.bulbs.map(\.id)) ?
                                 "All lights matched. Both connections use your phone’s names, rooms and scenes." :
                                 "Choose the same physical light on each device. Each phone light can only be matched once.")
                        }
                    }
                    Section {
                        if DesktopClient.routes.hosts.count < 2 {
                            Button("Pair another controller") { adding = true; error = ""; address = ""; code = "" }
                        }
                        Button("Forget " + DesktopClient.routes.title(host), role: .destructive) { forgetting = true }
                            .confirmationDialog("Remove the selected controller and its saved code?", isPresented: $forgetting) {
                                Button("Forget controller", role: .destructive) {
                                    do {
                                        try DesktopClient.forget(host)
                                        UserDefaults.standard.removeObject(forKey: AssistantUndo.storageKey)
                                        choice = .automatic
                                        select(DesktopClient.routes.active)
                                        if host.isEmpty { LampLinks.saved = LampLinks() }
                                        dismiss()
                                    } catch { self.error = "Unlock your phone and try again." }
                                }
                            }
                    } footer: { Text("Widgets and Siri use this connection too. Unlock your iPhone for remote control.") }
                }
                }
                if working && approval.isEmpty { ProgressView("Contacting controller…") }
            }
            .sheet(isPresented: $openSpeaker) { AtlasSpeaker() }
            .onAppear { loadHomeIP() }
            .onChange(of: choice) { _, route in
                if route != .pc, let core = DesktopClient.coreHost, host != core { select(core) }
            }
            .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Connection")
            .toolbar { Button("Done") { dismiss() }.disabled(working) }
            .disabled(working && approval.isEmpty)
            .onDisappear { invitation?.cancel() }
            .interactiveDismissDisabled(working)
        }
    }

    private var pairing: some View {
        Section {
            Picker("Network", selection: $tailscale) {
                Text("Home network").tag(false)
                Text("Tailscale").tag(true)
            }.pickerStyle(.segmented)
            TextField(tailscale ? "Tailscale IP (100.x.x.x)" : "Local IP address", text: $address).keyboardType(.decimalPad)
            SecureField("32-character pairing code", text: $code)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Connect") { check() }
                .disabled(!(tailscale ? NetworkLight.tailscaleAddress(address) : NetworkLight.privateAddress(address)) || DesktopClient.key(code) == nil)
        } header: { Text("Connect to PC or Raspberry Pi") } footer: {
            Text("Use Phone remote on Windows or the phone sharing code on your Raspberry Pi. Each controller has its own address and code.")
        }
    }

    private func select(_ destination: String) {
        host = destination
        loadHomeIP()
        pc.configurePC(destination)
        error = ""
    }

    private func invite(_ ip:String) {
        guard !working else { return }
        working = true
        error = ""
        invitation = Task { @MainActor in
            defer { approval = ""; working = false; invitation = nil }
            do {
                let request = try DesktopInvitation()
                approval = request.number
                let (key,tunnel) = try await request.request(ip)
                try Task.checkCancellation()
                let snapshot = try await DesktopClient.send(DesktopRequest(action:"list"),host:ip,key:key,allowFallback:false)
                try Task.checkCancellation()
                guard !snapshot.isCore, snapshot.homeAddress == ip else { throw LinkError.auth }
                let destination = tunnel ?? ip
                try DesktopClient.pair(key,host:destination,state:snapshot)
                choice = .automatic
                select(DesktopClient.coreHost ?? destination)
                adding = false
                code = ""
                error = "Atlas Desktop connected over Wi-Fi."
            } catch {
                self.error = Task.isCancelled ? "Pairing canceled." : "Pairing didn’t finish. Check the desktop prompt or use the manual code."
            }
        }
    }

    private func check() {
        let pairingNew = host.isEmpty || adding
        var destination = pairingNew ? address : host
        guard let key = pairingNew ? DesktopClient.key(code) : DesktopClient.savedKey(for: destination) else {
            error = "Unlock your phone or enter the pairing code again."
            return
        }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                let state = try await DesktopClient.send(DesktopRequest(action: "list"), host: destination, key: key, allowFallback: false)
                if pairingNew {
                    if let tunnel = state.tunnelAddress, NetworkLight.tailscaleAddress(tunnel),
                       state.homeAddress == destination { destination = tunnel }
                    guard DesktopClient.routes.canPair(destination, isCore: state.isCore) else {
                        error = "Already paired. Forget the existing controller of this type before replacing it."
                        return
                    }
                    try DesktopClient.pair(key, host: destination, state: state)
                    choice = .automatic
                    select(DesktopClient.coreHost ?? DesktopClient.routes.pending ?? destination)
                    code = ""
                    adding = false
                }
                loadHomeIP()
                if destination == host { try pc.applySnapshot(state) }
                links = LampLinks.saved
                let network = state.usedHomeWiFi == true ? "Home Wi-Fi" : (NetworkLight.tailscaleAddress(destination) ? "Tailscale" : "Home network")
                error = state.controllerName + " connected · " + network
            } catch { self.error = "Check the controller address, code and network connection." }
        }
    }
}
