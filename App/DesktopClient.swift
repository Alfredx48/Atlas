import Foundation
import Network
import CryptoKit
import Security

struct DesktopState: Decodable {
    struct Lamp: Decodable, Identifiable {
        let id, name: String
        let on: Bool?
        let level: Int?
        let failed: Bool
        let tone: Data?
        let seen: String?

        var look: LightLook? {
            guard let tone else { return nil }
            return HueStatus.capture(level: UInt8(max(1, min(254, Double(level ?? 100) * 2.54))), tone: tone)
        }
    }
    struct Recipe: Decodable, Identifiable {
        let id: Int
        let name: String
    }
    let message: String
    let lamps: [Lamp]
    let scenes: [String]
    let recipes: [Recipe]
    let proposal: AssistantProposal?
}

struct DesktopRequest: Encodable {
    let action: String
    var target: String? = nil
    var level: Int? = nil
    var scene: String? = nil
    struct Change: Codable {
        let power: Bool
        var level: Int?
        var tone: Data?
    }
    var changes: [String: Change]? = nil
    var assistant: AssistantQuery? = nil
}

enum DesktopClient {
    static func key(_ code: String) -> Data? {
        let bytes = Array(code.utf8)
        guard bytes.count == 32 else { return nil }
        var key = Data()
        for i in stride(from: 0, to: 32, by: 2) {
            guard let value = UInt8(String(decoding: bytes[i...i+1], as: UTF8.self), radix: 16) else { return nil }
            key.append(value)
        }
        return key
    }

    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Glowharp.Desktop",
        kSecAttrAccount as String: "remote"
    ]

    static func remember(_ key: Data?) throws {
        SecItemDelete(item as CFDictionary)
        guard let key else { return }
        var attributes = item
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw LinkError.auth }
    }

    static func savedKey() -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess else { return nil }
        return value as? Data
    }

    static func send(_ request: DesktopRequest, host: String, key: Data) async throws -> DesktopState {
        guard NetworkLight.privateAddress(host) || NetworkLight.tailscaleAddress(host), key.count == 16 else { throw LinkError.address }
        let prefersAlternate = UserDefaults.standard.bool(forKey: "desktopAlternatePort")
        do {
            return try await exchange(request, host: host, key: key, alternate: prefersAlternate)
        } catch ConnectionError.noChallenge {
            try Task.checkCancellation()
            return try await exchange(request, host: host, key: key, alternate: !prefersAlternate)
        }
    }

    private enum ConnectionError: Error { case noChallenge }

    private static func exchange(_ request: DesktopRequest, host: String, key: Data, alternate: Bool) async throws -> DesktopState {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: alternate ? 43821 : 47821, using: .tcp)
        let queue = DispatchQueue(label: "Glowharp.Desktop")
        connection.start(queue: queue)
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 8, execute: timeout)
        defer { timeout.cancel(); connection.cancel() }

        func receive(_ count: Int) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    guard error == nil, let data, data.count == count else {
                        continuation.resume(throwing: LinkError.response)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
        }

        let secret = SymmetricKey(data: key)
        // Fail over only before sending a command. A lost reply must never repeat a write.
        let challenge: Data
        do { challenge = try await receive(32) }
        catch { throw ConnectionError.noChallenge }
        try Task.checkCancellation()
        let box = try AES.GCM.seal(JSONEncoder().encode(request), using: secret, authenticating: challenge)
        guard let packet = box.combined, packet.count <= 4096 else { throw LinkError.address }
        var frame = withUnsafeBytes(of: UInt32(packet.count).bigEndian) { Data($0) }
        frame.append(packet)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
        timeout.cancel()
        let replyTimeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + (request.action == "preview" ? 135 : (request.action == "list" ? 8 : 48)), execute: replyTimeout)
        defer { replyTimeout.cancel() }
        let header = try await receive(4)
        let size = header.reduce(0) { $0 * 256 + Int($1) }
        guard (29...1048576).contains(size) else { throw LinkError.response }
        let reply = try await receive(size)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: reply), using: secret, authenticating: packet.prefix(12))
        let result = try JSONDecoder().decode(DesktopState.self, from: data)
        UserDefaults.standard.set(alternate, forKey: "desktopAlternatePort")
        return result
    }
}
