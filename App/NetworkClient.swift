import Foundation
import Security
import Darwin

enum LightToken {
    private static func query(_ light: NetworkLight) -> [String: Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"Glowharp.HomeAssistant",
         kSecAttrAccount as String:light.host + "/" + light.entity]
    }
    static func save(_ token: String, for light: NetworkLight) throws {
        var item = query(light)
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        remove(light)
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw LinkError.auth }
    }
    static func read(_ light: NetworkLight) throws -> String {
        var item = query(light)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary,&result) == errSecSuccess,
              let bytes = result as? Data else { throw LinkError.auth }
        return String(decoding: bytes, as: UTF8.self)
    }
    static func remove(_ light: NetworkLight) { SecItemDelete(query(light) as CFDictionary) }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct NetworkClient {
    let light: NetworkLight
    var token: String?
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private func home(_ power: Bool? = nil, body: Data? = nil) async throws -> Data {
        let path = power.map { "/api/services/light/" + ($0 ? "turn_on" : "turn_off") } ?? "/api/states/" + light.entity
        guard light.valid, let url = URL(string: light.host + path) else { throw LinkError.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        let key = try token ?? LightToken.read(light)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LinkError.auth }
        return data
    }

    func read() async throws -> NetworkReading {
        guard light.valid else { throw LinkError.address }
        try Task.checkCancellation()
        if light.kind == .home { return try NetworkPackets.decode(await home(), kind: .home) }
        let source = (0..<4).map { _ in UInt8.random(in: 2...255) }
        let packet = try light.kind == .lifx ? NetworkPackets.lifx(101, source: source)
            : NetworkPackets.packets(light, power: nil, level: nil, tone: nil)[0]
        let data = try await LightUDP.shared.exchange(light, packet, read: true)
        if light.kind == .lifx { return try NetworkPackets.lifxState(data, source: source) }
        return try NetworkPackets.decode(data, kind: light.kind)
    }

    func apply(_ power: Bool, look: LightLook?, fields: LookFields, previous: NetworkReading?) async throws -> NetworkReading {
        try Task.checkCancellation()
        let tone = power && fields.contains(.tone) ? look : nil
        let level = power && fields.contains(.level) ? look.map { Int($0.brightness.rounded()) } : nil
        if let look, let controls = previous?.controls, !controls.supports(look, fields: fields) {
            throw LinkError.unsupported
        }
        let packets: [Data]
        if light.kind == .lifx {
            guard let state = previous, let old = state.tone else { throw LinkError.response }
            let source: [UInt8] = [71,76,79,87]
            let zero = [UInt8](repeating: 0, count: 4)
            var writes = [Data]()
            if tone != nil || level != nil {
                let color = tone ?? old
                var payload: [UInt8] = [0]
                payload += LightLook.pair(Int(color.hue*65535))
                payload += LightLook.pair(color.white ? 0 : Int(color.saturation*65535))
                payload += LightLook.pair(Int((level.map { Double($0) } ?? state.level ?? 100)*655.35))
                payload += LightLook.pair(color.white ? Int(color.kelvin) : state.kelvin)
                writes.append(NetworkPackets.lifx(102, source: source, target: state.target, payload: payload+zero))
            }
            if state.on != power || writes.isEmpty {
                writes.append(NetworkPackets.lifx(117, source: source, target: state.target,
                                                  payload: LightLook.pair(power ? 65535 : 0)+zero))
            }
            packets = writes
        } else {
            packets = try NetworkPackets.packets(light, power: power, level: level, tone: tone)
        }
        for (index, packet) in packets.enumerated() {
            if index > 0 { try await Task.sleep(for: .milliseconds(120)) }
            if light.kind == .home { _ = try await home(power, body: packet) }
            else { _ = try await LightUDP.shared.exchange(light, packet, read: false) }
        }
        for delay in [160,350,650] {
            try await Task.sleep(for: .milliseconds(delay))
            let state = try await read()
            if state.matches(power, look, fields) { return state }
        }
        throw LinkError.mismatch
    }
}

// Govee always replies to port 4002. Serialize just those status exchanges.
private actor LightUDP {
    static let shared = LightUDP()
    private var receiving = false

    func exchange(_ light: NetworkLight, _ packet: Data, read: Bool) async throws -> Data {
        let fixedPort = light.kind == .govee && read
        if fixedPort {
            while receiving { try await Task.sleep(for: .milliseconds(20)) }
            receiving = true
        }
        defer { if fixedPort { receiving = false } }
        try Task.checkCancellation()
        guard light.valid, light.kind != .home else { throw LinkError.address }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw LinkError.response }
        defer { Darwin.close(fd) }
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var address = sockaddr_in()
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        if fixedPort {
            address.sin_port = UInt16(4002).bigEndian
            let status = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd,$0,length) }
            }
            guard status == 0 else { throw LinkError.response }
        }
        let port: UInt16 = light.kind == .lifx ? 56700 : (light.kind == .wiz ? 38899 : 4003)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET,light.host,&address.sin_addr) == 1 else { throw LinkError.address }
        let sent = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { dest in
                packet.withUnsafeBytes { Darwin.sendto(fd,$0.baseAddress,$0.count,0,dest,length) }
            }
        }
        guard sent == packet.count else { throw LinkError.response }
        guard read else { return Data() }
        var buffer = [UInt8](repeating: 0,count: 4096)
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(20))
            var sender = sockaddr_in()
            var size = length
            let n = withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { from in
                    buffer.withUnsafeMutableBytes { Darwin.recvfrom(fd,$0.baseAddress,$0.count,MSG_DONTWAIT,from,&size) }
                }
            }
            if n > 0 && sender.sin_addr.s_addr == address.sin_addr.s_addr { return Data(buffer.prefix(n)) }
        }
        throw LinkError.response
    }
}
