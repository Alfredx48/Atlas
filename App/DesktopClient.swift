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
    let homeAddress: String?
    let showName: String?
    let showID: String?
    struct Monitor: Decodable, Identifiable {
        let id: String
        let label: String
    }
    var monitors: [Monitor]?
    struct Grant: Decodable, Identifiable {
        let id, role: String
        let name, seen: String?
    }
    struct Report: Decodable {
        static func time(_ value:String) -> Date? {
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return parser.date(from:value) ?? ISO8601DateFormatter().date(from:value)
        }
        struct Reading: Decodable {
            let label, state, detail: String
            let at: String?
        }
        let updatedAt: String
        let checks, events: [Reading]
    }
    var watch: Report?
    var automation: ScheduleReply?
    struct Inference:Decodable {
        let ready:Bool
        let model,job,error:String?
        let pending:Bool?
    }
    var ai:Inference?
    var notes:NoteSyncReply?
    var pushReady: Bool?
    var kinds: [String]?
    var clients: [Grant]?
    var shared: Bool?
    var access, client: Grant?
    var key, error: String?
    var chatText: String?
    var speaker: SpeakerState?
    var speakerID: String?
    var tvStatus: String?
    var tvInput: String?
    var tvVolume: Int?
    var tvMuted: Bool?
    var monitorID: String?
    var syncVersion: Int?
    var stepSeconds: Int?
    var syncSettings: SyncSettings?
    var usedHomeWiFi: Bool?
    var tunnelAddress: String?
    var controllerKind: String?
    var contactedHost: String?
    var isCore: Bool { controllerKind == "atlas-core" }
    var controllerName: String { isCore ? "Atlas Core" : "Atlas Desktop" }
}

struct DesktopRequest: Encodable {
    let action: String
    var automation: ScheduleRequest?
    var notes:NoteSyncRequest?
    var name, role: String?
    var token: String?
    var kinds: [String]?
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
    var bands: [Int]? = nil
    var syncSettings: SyncSettings? = nil
    var monitorID: String? = nil
    var chatStream: Bool?
    var speaker: SpeakerChange? = nil
}

// Consume one authenticated payload at a time. Only the first response may
// be a legacy DesktopState. Never replay the prompt to negotiate a version.
struct DesktopChatStream {
    private struct Frame: Decodable {
        let chatSequence: Int?
        let chatDelta: String?
        let chatDone: Bool?
        let chatError: String?
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private var sequence = 0
    private var units = 0
    private var bytes = 0
    private(set) var text = ""

    mutating func consume(_ data: Data) throws -> DesktopState? {
        bytes += data.count
        guard bytes <= 4 * 1024 * 1024 else { throw LinkError.response }
        let decoder = JSONDecoder()
        let frame = try decoder.decode(Frame.self,from:data)
        if sequence == 0 && frame.chatSequence == nil && frame.chatDelta == nil &&
            frame.chatDone == nil && frame.chatError == nil {
            return try decoder.decode(DesktopState.self,from:data)
        }
        guard frame.chatSequence == sequence else { throw LinkError.response }
        if frame.chatDone == true {
            guard frame.chatDelta == nil else { throw LinkError.response }
            if let error = frame.chatError {
                guard !error.isEmpty, error.utf8.count <= 1024 else { throw LinkError.response }
                throw Failure(errorDescription:error)
            }
            guard !text.isEmpty else { throw LinkError.response }
            return DesktopState(message:"Private chat",lamps:[],scenes:[],recipes:[],proposal:nil,
                                homeAddress:nil,showName:nil,showID:nil,chatText:text)
        }
        guard frame.chatDone == nil, frame.chatError == nil,
              let delta = frame.chatDelta, !delta.isEmpty, delta.utf16.count <= 8192 else { throw LinkError.response }
        units += delta.utf16.count
        guard units <= 65536 else { throw LinkError.response }
        sequence += 1
        text += delta
        return nil
    }
}

// One notes sync makes many requests. It checks the home address once and then keeps that answer.
actor HomeRoute {
    private var checked = false
    private var home: String?

    func address(_ candidates: [String], probe: @Sendable (String) async -> Bool) async throws -> String? {
        if checked { return home }
        for local in candidates {
            try Task.checkCancellation()
            guard await probe(local) else { continue }
            home = local
            break
        }
        // A cancelled check says nothing about the address.
        try Task.checkCancellation()
        checked = true
        return home
    }
    // The address stopped answering before anything was sent. Use the saved one from here on.
    func failed() { checked = true; home = nil }
}

enum DesktopClient {
    // Core answers this without reading any lamp. "list" reads them all.
    static let notesProbe = DesktopRequest(action: "notesSync", notes: .init(op: "status"))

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

    static var routes: ControllerRoutes { ControllerRoutes() }
    static var coreHost: String? { routes.core }
    static var desktopHost: String? { routes.desktop }

    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Glowharp.Desktop",
         kSecAttrAccount as String: account]
    }

    static func pair(_ key: Data, host: String, state: DesktopState) throws {
        guard routes.canPair(host, isCore: state.isCore) else { throw LinkError.address }
        let account = UUID().uuidString
        var attributes = item(account)
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw LinkError.auth }
        routes.preserveLegacy()
        routes.defaults.set(account, forKey: "controllerAccount.\(host)")
        routes.identify(host, isCore: state.isCore)
        routes.defaults.set(homeCandidate(host: host, paired: host, address: state.homeAddress), forKey: routes.homeKey(host))
    }

    static func personalizeCore(_ host: String, old: Data, new: Data) throws {
        guard host == coreHost, savedKey(for:host) == old, let account = routes.account(host) else { throw LinkError.auth }
        if account == "remote" {
            let id = UUID().uuidString
            var query = item(id)
            query[kSecValueData as String] = new
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw LinkError.auth }
            routes.defaults.set(id, forKey:"controllerAccount.\(host)")
        } else {
            guard SecItemUpdate(item(account) as CFDictionary, [kSecValueData as String:new] as CFDictionary) == errSecSuccess else { throw LinkError.auth }
        }
    }

    static func forget(_ host: String) throws {
        guard let account = routes.account(host) else { throw LinkError.auth }
        let result = SecItemDelete(item(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw LinkError.auth }
        routes.forget(host)
    }

    static func savedKey(for host: String? = nil) -> Data? {
        guard let account = routes.account(host ?? routes.active) else { return nil }
        var query = item(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess else { return nil }
        return value as? Data
    }

    static func homeCandidate(host: String, paired: String?, address: String?) -> String? {
        guard host == paired, NetworkLight.tailscaleAddress(host),
              let address, NetworkLight.privateAddress(address) else { return nil }
        return address
    }

    typealias Snapshot = @Sendable (String) async -> Void

    static func send(_ request: DesktopRequest, host: String, key: Data, allowFallback: Bool = true, route: HomeRoute? = nil, onSnapshot: Snapshot? = nil) async throws -> DesktopState {
        do { return try await transmit(request, host: host, key: key, route: route,onSnapshot:onSnapshot) }
        catch ConnectionError.noChallenge {
            try Task.checkCancellation()
            guard allowFallback,
                  let other = routes.fallback(from: host, action: request.action, route: RouteChoice.saved),
                  let otherKey = savedKey(for: other) else { throw ConnectionError.noChallenge }
            return try await transmit(request, host: other, key: otherKey,onSnapshot:onSnapshot)
        }
    }

    static func localCandidates(defaults:UserDefaults,core:Bool,cached:String?) -> [String] {
        let age = Date().timeIntervalSince1970 - defaults.double(forKey:"nearbyUpdated")
        let nearby = (0..<90).contains(age) ? defaults.stringArray(forKey:core ? "nearbyCore" : "nearbyDesktop") ?? [] : []
        var candidates = [String]()
        for ip in [cached].compactMap({ $0 }) + nearby where NetworkLight.privateAddress(ip) {
            if !candidates.contains(ip) { candidates.append(ip) }
        }
        return Array(candidates.prefix(3))
    }

    private static func transmit(_ request: DesktopRequest, host: String, key: Data, route: HomeRoute? = nil, onSnapshot: Snapshot? = nil) async throws -> DesktopState {
        guard NetworkLight.privateAddress(host) || NetworkLight.tailscaleAddress(host), key.count == 16 else { throw LinkError.address }
        let defaults = UserDefaults.standard
        // An unfamiliar Wi-Fi network may reuse the PC's IP. Authenticate a read
        // before sending anything else. Never retry a write after transmission.
        if routes.hosts.contains(host) {
            let core = host == routes.core
            let candidates = localCandidates(defaults:defaults,core:core,cached:defaults.string(forKey:routes.homeKey(host)))
            if let route {
                let home = try await route.address(candidates) { local in
                    guard let reply = try? await exchange(notesProbe,host:local,key:key,alternate:true,home:true,probe:true) else { return false }
                    return reply.homeAddress == local && reply.isCore == core
                }
                if let home {
                    defaults.set(home,forKey:routes.homeKey(host))
                    do { return authenticated(try await exchange(request,host:home,key:key,alternate:true,home:true,onSnapshot:onSnapshot),host:host) }
                    catch ConnectionError.noChallenge { await route.failed() }
                }
            } else {
            for local in candidates {
                try Task.checkCancellation()
                guard let snapshot = try? await exchange(DesktopRequest(action:"list"),host:local,key:key,alternate:true,home:true),
                      snapshot.homeAddress == local, snapshot.isCore == core else { continue }
                try Task.checkCancellation()
                defaults.set(local,forKey:routes.homeKey(host))
                if request.action == "list" { return authenticated(snapshot,host:host) }
                do { return authenticated(try await exchange(request,host:local,key:key,alternate:true,home:true,onSnapshot:onSnapshot),host:host) }
                catch ConnectionError.noChallenge { break }
            }
            }
        }
        try Task.checkCancellation()
        let portKey = "controllerPort.\(host)"
        let prefersAlternate = defaults.bool(forKey: portKey)
        let result: DesktopState
        do {
            result = try await exchange(request, host: host, key: key, alternate: prefersAlternate,onSnapshot:onSnapshot)
        } catch ConnectionError.noChallenge {
            try Task.checkCancellation()
            result = try await exchange(request, host: host, key: key, alternate: !prefersAlternate,onSnapshot:onSnapshot)
        }
        if routes.hosts.contains(host), request.chatStream != true || result.homeAddress != nil {
            defaults.set(homeCandidate(host: host, paired: host, address: result.homeAddress), forKey: routes.homeKey(host))
        }
        return authenticated(result, host: host)
    }

    private static func authenticated(_ reply: DesktopState, host: String) -> DesktopState {
        var result = reply
        result.contactedHost = host
        if routes.hosts.contains(host) { routes.identify(host, isCore: result.isCore) }
        return result
    }

    // Standalone speakers never use or update the Desktop/Core route cache.
    static func speaker(_ change: SpeakerChange?, owner: SpeakerOwner, nearby: [String]) async throws -> (DesktopState, SpeakerOwner) {
        guard owner.key.count == 16 else { throw LinkError.auth }
        for host in owner.candidates(nearby: nearby, writing: change != nil) where NetworkLight.privateAddress(host) {
            try Task.checkCancellation()
            do {
                let reply = try await exchange(DesktopRequest(action: "speaker", speaker: change),
                                               host: host, key: owner.key, alternate: false,
                                               home: true, probe: change == nil)
                guard reply.controllerKind == "atlas-speaker", owner.authenticates(reply.speakerID),
                      reply.speaker?.valid == true else { throw LinkError.response }
                return (reply, SpeakerOwner(host: host, key: owner.key, speakerID: reply.speakerID))
            } catch {
                if change != nil { throw error }
            }
        }
        throw ConnectionError.noChallenge
    }

    private enum ConnectionError: Error { case noChallenge }

    private static func exchange(_ request: DesktopRequest, host: String, key: Data, alternate: Bool, home: Bool = false, probe: Bool = false, onSnapshot: Snapshot? = nil) async throws -> DesktopState {
        let parameters = NWParameters.tcp
        if home { parameters.requiredInterfaceType = .wifi }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: alternate ? 43821 : 47821, using: parameters)
        let queue = DispatchQueue(label: "Glowharp.Desktop")
        return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        connection.start(queue: queue)
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + (home ? 1.5 : 8), execute: timeout)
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
        let streaming = request.action == "privateChatModel" && request.chatStream == true
        let seconds: Double
        if streaming { seconds = 310 }
        else if ["preview","privateChat","privateChatModel"].contains(request.action) { seconds = 135 }
        else if request.action == "list" || probe { seconds = home ? 1.5 : 8 }
        else { seconds = 48 }
        queue.asyncAfter(deadline:.now() + seconds,execute:replyTimeout)
        defer { replyTimeout.cancel() }
        var chat = DesktopChatStream()
        var result: DesktopState
        while true {
            try Task.checkCancellation()
            // Allow the legacy server its full response window. Once a
            // delta arrives, the desktop has a 30-second model idle limit.
            let idle = DispatchWorkItem { connection.cancel() }
            if streaming {
                queue.asyncAfter(deadline:.now() + (chat.text.isEmpty ? 135 : 45),execute:idle)
            }
            defer { idle.cancel() }
            let header = try await receive(4)
            let size = header.reduce(0) { $0 * 256 + Int($1) }
            guard (29...1048576).contains(size) else { throw LinkError.response }
            let reply = try await receive(size)
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined:reply),using:secret,authenticating:packet.prefix(12))
            if !streaming {
                result = try JSONDecoder().decode(DesktopState.self,from:data)
                break
            }
            if let complete = try chat.consume(data) {
                result = complete
                break
            }
            await onSnapshot?(chat.text)
        }
        result.usedHomeWiFi = home
        if !home { UserDefaults.standard.set(alternate, forKey: "controllerPort.\(host)") }
        return result
        } onCancel: { connection.cancel() }
    }
}

struct SyncSettings: Codable, Equatable {
    var brightness = 100
    var intensity = 100
    var smooth = true
    var continuous = false
    var restore = false
}

struct ScheduleRequest: Encodable {
    var op:String
    var item:CoreRoutine?
    var id:String?
    var enabled:Bool?
    var settings:ScheduleLocation?
}
struct ScheduleLocation: Codable {
    var timeZone:String
    var latitude,longitude:Double?
}
struct CoreRoutine: Codable, Identifiable, Equatable {
    struct Trigger: Codable, Equatable {
        var kind:String
        var time,event,device,from,to:String?
        var offset,minutes:Int?
        var days:[Int]?
    }
    struct Action: Codable, Equatable {
        var kind:String
        var power:Bool?
        var recipe,seconds:Int?
        var show,command:String?
    }
    var id = UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
    var revision = 0
    var name = ""
    var enabled = true
    var dryRun = true
    var trigger = Trigger(kind:"time",time:"08:00",days:Array(1...7))
    var action = Action(kind:"lights",power:true)
    var next:String?
}
struct ScheduleReply: Decodable {
    struct Health:Decodable {
        let running:Bool
        let storage,clock,watch:String
        var warnings:[String] {
            guard running else { return ["Automations are unavailable."] }
            var rows=[String]()
            if storage=="recovered" {rows.append("Recovered from backup. Review paused schedules.")}
            else if storage != "ok" {rows.append("Check automation storage on Atlas Core before continuing.")}
            if clock != "ok" {rows.append("Waiting for the clock to synchronize.")}
            if watch != "ok" {rows.append("Waiting for Atlas Watch. Device triggers may be delayed.")}
            return rows
        }
    }
    let status:Health
    let error:String?
    struct Device:Decodable, Identifiable { let id,label,state:String }
    struct Options:Decodable {
        let scenes:[DesktopState.Recipe]
        let shows,tv:[String]
        let devices:[Device]
    }
    struct Record:Decodable, Identifiable { let id,name,at,outcome,detail:String }
    struct Preview:Decodable { let summary:String; let next:[String] }
    let ok:Bool
    let message:String
    let settings:ScheduleLocation?
    let items:[CoreRoutine]
    let options:Options
    let history:[Record]
    let preview:Preview?
}
