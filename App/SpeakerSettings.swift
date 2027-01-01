import Foundation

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
}

struct SpeakerState: Decodable {
    let volume, startupVolume: Int
    let muted, connected, playing, sync: Bool
    let targets: [String]
    let brightness, sensitivity: Int
    let palette: [String]
    let error: String?
    let remoteVolume: Int?
    let remoteActive: Bool?

    func confirmsRemoteStart(expected: Int) -> Bool {
        valid && connected && error == nil && remoteActive == true &&
            remoteVolume == expected && volume == expected && (1...100).contains(expected)
    }

    var valid: Bool {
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

    init(_ state: SpeakerState) {
        enabled = state.sync
        targets = Set(state.targets)
        brightness = state.brightness
        sensitivity = state.sensitivity
        palette = state.palette
    }

    func change(available: Set<String>) -> SpeakerChange? {
        let chosen = targets.intersection(available).sorted()
        guard !enabled || !chosen.isEmpty else { return nil }
        return SpeakerChange(sync: enabled, targets: chosen, brightness: brightness,
                             sensitivity: sensitivity, palette: palette)
    }
}
