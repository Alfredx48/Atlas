import Foundation

enum SpotifyEQ: String, Codable, CaseIterable {
    case classic, dynamic
}

struct SpeakerChange: Encodable, Equatable {
    var volume: Int?
    var startupVolume: Int?
    var remoteVolume: Int?
    var startRemote: Bool?
    var endRemote: Bool?
    var muted: Bool?
    var reconnect: Bool?
    var sync: Bool?
    var targets: [String]?
    var brightness: Int?
    var sensitivity: Int?
    var palette: [String]?
    var lightDelayMs: Int?
    var spotifyEQ: SpotifyEQ?
}

struct SpeakerState: Decodable {
    let volume, startupVolume: Int
    let muted, connected, playing, sync: Bool
    let targets: [String]
    let brightness, sensitivity: Int
    let palette: [String]
    let lightDelayMs: Int?
    let commandHost: String?
    private let spotifyEQ: String?
    var profile: SpotifyEQ? { spotifyEQ.flatMap(SpotifyEQ.init(rawValue:)) }
    let error: String?
    let remoteVolume: Int?
    let remoteActive: Bool?

    func confirmsRemoteStart(expected: Int) -> Bool {
        valid && connected && error == nil && remoteActive == true &&
            remoteVolume == expected && volume == expected && (1...100).contains(expected)
    }

    var valid: Bool {
        (lightDelayMs.map { (0...1000).contains($0) } ?? true) &&
        (remoteVolume.map { (1...100).contains($0) } ?? true) && (0...100).contains(volume) && [startupVolume, brightness, sensitivity].allSatisfy { (1...100).contains($0) }
        && palette.count == 3 && palette.allSatisfy { $0.utf8.count == 6 && $0.allSatisfy(\.isHexDigit) }
    }
}

struct SpeakerLighting: Equatable {
    var enabled: Bool
    var targets: Set<String>
    var brightness: Int
    var sensitivity: Int
    var palette: [String]
    var lightDelayMs: Int

    init(_ state: SpeakerState) {
        enabled = state.sync
        targets = Set(state.targets)
        brightness = state.brightness
        sensitivity = state.sensitivity
        palette = state.palette
        lightDelayMs = state.lightDelayMs ?? 0
    }

    func change(available: Set<String>, supportsDelay: Bool = false) -> SpeakerChange? {
        let chosen = targets.intersection(available).sorted()
        guard !enabled || !chosen.isEmpty else { return nil }
        return SpeakerChange(sync: enabled, targets: chosen, brightness: brightness,
                             sensitivity: sensitivity, palette: palette,
                             lightDelayMs: supportsDelay ? lightDelayMs : nil)
    }
}

// An owner code grants control of the Pi. Only accept the exact versioned
// payload produced by the installer. Never interpret the QR as a URL.
struct SpeakerOwner: Codable, Equatable {
    let host: String
    let key: Data
    var speakerID: String?

    static func scan(_ payload: String, isLocal: (String) -> Bool) -> Self? {
        guard payload.utf8.count <= 80 else { return nil }
        let fields = payload.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "atlas-speaker", fields[1] == "v1" else { return nil }
        return parse(host: String(fields[2]), code: String(fields[3]), isLocal: isLocal)
    }

    static func parse(host: String, code: String, isLocal: (String) -> Bool) -> Self? {
        guard isLocal(host), code.utf8.count == 32, code.allSatisfy(\.isHexDigit) else { return nil }
        var key = Data()
        for i in stride(from: 0, to: 32, by: 2) {
            guard let byte = UInt8(code.dropFirst(i).prefix(2), radix: 16) else { return nil }
            key.append(byte)
        }
        return Self(host: host, key: key)
    }

    func authenticates(_ id: String?) -> Bool {
        guard let id, id.utf8.count == 16, id.allSatisfy(\.isHexDigit) else { return false }
        return speakerID == nil || speakerID == id
    }

    // Only retry reads. An interrupted write may have already reached the Pi.
    func candidates(nearby: [String], writing: Bool) -> [String] {
        if writing { return [host] }
        var choices = [host]
        for ip in nearby where choices.count < 4 && !choices.contains(ip) { choices.append(ip) }
        return choices
    }
}
