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
    case automatic = "Automatic", phone = "Phone", pc = "PC"

    static var saved: Self {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "routeChoice"), let value = Self(rawValue: raw) { return value }
        return defaults.object(forKey: "desktopMode") as? Bool == false ? .phone : .automatic
    }

    func usesPC(host: String, offline: Bool, linked: Bool) -> Bool {
        !host.isEmpty && self != .phone && !(self == .automatic && offline && linked)
    }
}
