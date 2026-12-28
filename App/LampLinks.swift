import Foundation

// PC addresses and CoreBluetooth UUIDs are different namespaces. A name or
// discovery order is not sufficient evidence that two bulbs are the same.
struct LampLinks: Codable {
    var links: [String: UUID] = [:]
    var lastPC: [String] = []

    static func standalone(_ address: String) -> UUID? {
        guard address.utf8.count == 16 else { return nil }
        return UUID(uuidString: "00000000-0000-4000-\(address.prefix(4))-\(address.suffix(12))")
    }

    func identity(_ address: String) -> UUID? { links[address] ?? Self.standalone(address) }

    func complete(for phone: [UUID]) -> Bool {
        let paired = lastPC.compactMap { links[$0] }
        return !phone.isEmpty && paired.count == lastPC.count && paired.count == phone.count &&
            Set(paired) == Set(phone)
    }

    mutating func link(_ address: String, to id: UUID?) {
        if let id { links = links.filter { $0.value != id } }
        links[address] = id
    }

    static var saved: Self {
        get {
            guard let data = UserDefaults.standard.data(forKey: "lampLinks"),
                  let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
            return value
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "lampLinks")
        }
    }
}

enum RouteChoice: String, CaseIterable {
    static func ready<ID: Hashable>(_ targets: Set<ID>, connected: (ID) -> Bool) -> Bool {
        !targets.isEmpty && targets.allSatisfy(connected)
    }

    enum ProbeResult { case direct, computer, stop }

    static func afterProbe(readable: Bool, stillConnected: Bool, cancelled: Bool) -> ProbeResult {
        if cancelled { return .stop }
        return readable && stillConnected ? .direct : .computer
    }

    case automatic = "Automatic", phone = "Phone", pc = "PC"

    static var saved: Self { load(from: .standard) }

    // Builds 36–38 could persist Phone from the former desktop-mode toggle.
    // Reset it once for paired installations, before SwiftUI reads @AppStorage.
    static func migratePairedPhone(in defaults: UserDefaults) {
        let marker = "didMigratePCPreference"
        guard !defaults.bool(forKey: marker) else { return }
        if let host = defaults.string(forKey: "desktopAddress"), !host.isEmpty,
           defaults.string(forKey: "routeChoice") == phone.rawValue {
            defaults.set(automatic.rawValue, forKey: "routeChoice")
        }
        defaults.set(true, forKey: marker)
    }

    static func load(from defaults: UserDefaults) -> Self {
        migratePairedPhone(in: defaults)
        return defaults.string(forKey: "routeChoice").flatMap(Self.init(rawValue:)) ?? .automatic
    }

    func usesPC(host: String, offline: Bool, linked: Bool, bluetoothReady: Bool = false) -> Bool {
        guard !host.isEmpty else { return false }
        switch self {
        case .phone: return !bluetoothReady && !offline
        case .pc: return true
        case .automatic: return !(linked && (bluetoothReady || offline))
        }
    }
}

// Only addresses and roles live in preferences. A pre-upgrade installation keeps
// its original Keychain item until the user explicitly forgets that controller.
struct ControllerRoutes {
    var defaults: UserDefaults = .standard
    var active: String { defaults.string(forKey: "desktopAddress") ?? "" }
    var core: String? { defaults.string(forKey: "atlasCoreHost") }
    var desktop: String? { defaults.string(forKey: "atlasDesktopHost") }
    var pending: String? { defaults.string(forKey: "atlasUnidentifiedHost") }
    var hosts: [String] {
        var saved = [core, desktop, pending].compactMap { $0 }
        if !active.isEmpty && !saved.contains(active) { saved.append(active) }
        return saved
    }
    func account(_ host: String) -> String? {
        guard hosts.contains(host) else { return nil }
        return defaults.string(forKey: "controllerAccount.\(host)") ?? "remote"
    }
    func title(_ host: String) -> String {
        if core == host { return "Atlas Core" }
        if desktop == host { return "Atlas Desktop" }
        return "Controller"
    }
    func canPair(_ host: String, isCore: Bool) -> Bool {
        !hosts.contains(host) && hosts.count < 2 && (isCore ? core : desktop) == nil
    }
    func preserveLegacy() {
        if !active.isEmpty && active != core && active != desktop {
            defaults.set(active, forKey: "atlasUnidentifiedHost")
        }
    }
    func identify(_ host: String, isCore: Bool) {
        // A Pi running an older bridge may have omitted its kind before the upgrade.
        if isCore && core == nil && desktop == host { defaults.removeObject(forKey: "atlasDesktopHost") }
        guard (isCore ? core : desktop) == nil, (isCore ? desktop : core) != host else { return }
        if pending == host { defaults.removeObject(forKey: "atlasUnidentifiedHost") }
        defaults.set(host, forKey: isCore ? "atlasCoreHost" : "atlasDesktopHost")
    }
    func fallback(from host: String, action: String, route: RouteChoice) -> String? {
        guard route != .pc, active == host, ["list", "refresh", "apply"].contains(action) else { return nil }
        return hosts.first { $0 != host }
    }
    func homeKey(_ host: String) -> String {
        account(host) == "remote" ? "desktopHomeAddress" : "controllerHome.\(host)"
    }
    func forget(_ host: String) {
        defaults.removeObject(forKey: homeKey(host))
        defaults.removeObject(forKey: "controllerAccount.\(host)")
        defaults.removeObject(forKey: "controllerPort.\(host)")
        if core == host { defaults.removeObject(forKey: "atlasCoreHost") }
        if desktop == host { defaults.removeObject(forKey: "atlasDesktopHost") }
        if pending == host { defaults.removeObject(forKey: "atlasUnidentifiedHost") }
        if active == host { defaults.set(core ?? desktop ?? pending ?? "", forKey: "desktopAddress") }
    }
}
