import Foundation

@main struct SpeakerTests {
    static func main() throws {
        let json = #"{"volume":15,"startupVolume":20,"muted":false,"connected":true,"playing":true,"sync":false,"targets":["a","gone"],"brightness":60,"sensitivity":50,"palette":["FF0000","00ff00","112233"]}"#
        func decode(_ text: String) throws -> SpeakerState {
            try JSONDecoder().decode(SpeakerState.self, from: Data(text.utf8))
        }
        let state = try decode(json)
        precondition(state.valid && state.profile == nil)
        for profile in SpotifyEQ.allCases {
            let packet = try JSONEncoder().encode(SpeakerChange(spotifyEQ: profile))
            let fields = try JSONDecoder().decode([String: String].self, from: packet)
            precondition(fields == ["spotifyEQ": profile.rawValue])
            let updated = try decode(json.replacingOccurrences(of: "{", with: "{\"spotifyEQ\":\"\(profile.rawValue)\","))
            precondition(updated.profile == profile && updated.valid)
        }
        let future = try decode(json.replacingOccurrences(of: "{", with: "{\"spotifyEQ\":\"future\","))
        precondition(future.valid && future.profile == nil)
        for bad in [json.replacingOccurrences(of: "FF0000", with: "!!!"),
                    json.replacingOccurrences(of: "15,", with: "115,"),
                    json.replacingOccurrences(of: #""112233""#, with: #""00000X""#)] {
            let invalid = try decode(bad)
            precondition(!invalid.valid)
        }
        var draft = SpeakerLighting(state)
        draft.enabled = true
        precondition(draft.change(available: ["b"]) == nil)
        let change = draft.change(available: ["a","b"])
        precondition(change?.targets == ["a"] && change?.volume == nil)
        draft.enabled = false
        precondition(draft.change(available: [])?.sync == false)
        precondition(state.lightDelayMs == nil && draft.lightDelayMs == 0)
        for delay in [-1, 0, 25, 275, 1000, 1001] {
            let timed = try decode(json.replacingOccurrences(of: "{", with: "{\"lightDelayMs\":\(delay),"))
            precondition(timed.valid == (0...1000).contains(delay))
            guard timed.valid else { continue }
            let timedDraft = SpeakerLighting(timed)
            precondition(timedDraft.lightDelayMs == delay)
            precondition(timedDraft.change(available: ["a"])?.lightDelayMs == nil)
            let request = timedDraft.change(available: ["a"], supportsDelay: true)
            let bytes = try JSONEncoder().encode(request)
            let payload = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            precondition(payload?["lightDelayMs"] as? Int == delay)
        }
        let patch = try JSONEncoder().encode(SpeakerChange(volume: 0))
        precondition(String(decoding: patch, as: UTF8.self) == #"{"volume":0}"#)
        precondition(!state.confirmsRemoteStart(expected: 10))
        let remote = json.replacingOccurrences(of: #""volume":15"#,
            with: #""volume":10,"remoteActive":true,"remoteVolume":10"#)
        let started = try decode(remote)
        precondition(started.confirmsRemoteStart(expected: 10))
        precondition(!started.confirmsRemoteStart(expected: 15))
        for bad in [remote.replacingOccurrences(of: "10", with: "0"),
                    remote.replacingOccurrences(of: "10", with: "101"),
                    remote.replacingOccurrences(of: #""volume":10"#, with: #""volume":80"#),
                    remote.replacingOccurrences(of: #""remoteActive":true"#, with: #""remoteActive":false"#),
                    remote.replacingOccurrences(of: #""connected":true"#, with: #""connected":false"#),
                    remote.replacingOccurrences(of: #""playing":true"#, with: #""playing":true,"error":"busy""#)] {
            let result = try decode(bad)
            precondition(!result.confirmsRemoteStart(expected: 10))
        }
        let start = try JSONEncoder().encode(SpeakerChange(startRemote: true))
        precondition(String(decoding: start, as: UTF8.self) == #"{"startRemote":true}"#)
        let local = "192.168.2.8"
        let allowed: (String) -> Bool = { $0 == local }
        let code = "000102030405060708090a0B0c0D0E0F"
        let qr = "atlas-speaker:v1:\(local):\(code)"
        guard var owner = SpeakerOwner.scan(qr, isLocal: allowed) else { fatalError("Invalid Pi invitation") }
        precondition(owner.host == local && owner.key == Data(0..<16))
        precondition(SpeakerOwner.parse(host: local, code: code, isLocal: allowed) == owner)
        precondition(owner.authenticates("0123456789abcdef") && !owner.authenticates(nil))
        owner.speakerID = "0123456789abcdef"
        precondition(!owner.authenticates("0123456789abcde0"))
        precondition(owner.authenticates("0123456789abcdef"))
        let stored = try JSONDecoder().decode(SpeakerOwner.self, from: JSONEncoder().encode(owner))
        precondition(stored == owner)
        for invalid in ["", qr + ":", qr + "a", String(qr.dropLast()), qr + "\n",
                        qr.replacingOccurrences(of: "v1", with: "v2"),
                        qr.replacingOccurrences(of: local, with: "8.8.8.8"),
                        qr.replacingOccurrences(of: "00", with: "+0"),
                        qr.replacingOccurrences(of: "00", with: "gg"),
                        qr.replacingOccurrences(of: "00", with: "０") ] {
            precondition(SpeakerOwner.scan(invalid, isLocal: allowed) == nil)
        }
        let candidates = [local, "A", "B", "B", "C", "D"]
        precondition(owner.candidates(nearby: candidates, writing: true) == [local])
        precondition(owner.candidates(nearby: candidates, writing: false) == [local, "A", "B", "C"])
        print("Speaker settings and pairing checks passed")
    }
}
