import Foundation

@main struct SpeakerTests {
    static func main() throws {
        let json = #"{"volume":15,"startupVolume":20,"muted":false,"connected":true,"playing":true,"sync":false,"targets":["a","gone"],"brightness":60,"sensitivity":50,"palette":["FF0000","00ff00","112233"]}"#
        func decode(_ text: String) throws -> SpeakerState {
            try JSONDecoder().decode(SpeakerState.self, from: Data(text.utf8))
        }
        let state = try decode(json)
        precondition(state.valid)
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
        let patch = try JSONEncoder().encode(SpeakerChange(volume: 0))
        precondition(String(decoding: patch, as: UTF8.self) == #"{"volume":0}"#)
        print("Speaker settings checks passed")
    }
}
