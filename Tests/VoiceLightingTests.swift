import Foundation

@main enum VoiceLightingTests {
    static func main() {
        func match(_ text: String) -> VoiceLighting { VoiceLighting.parse(text, continuous: false)! }
        precondition(VoiceLighting.unhandled(["Turn lights red", "Lamp 1: red."], continuous: false) == nil)
        precondition(VoiceLighting.unhandled(["Give me a bright evening vibe.", "I didn’t match that command. Try something else."], continuous: false)?.action == .run)
        let vibe = match("Give me a bright evening vibe.")
        precondition(vibe.mode == "Recommend" && vibe.action == .run)
        precondition(match("Create a sunset scene").mode == "Scene")
        precondition(match("Set lamp one to blue and lamp two to red").action == .run)
        precondition(match("Lighting AI, neon ocean").prompt == "neon ocean")
        precondition(match("Undo last assistant change.").action == .undo)
        precondition(match("Surprise me!").action == .surprise)
        precondition(VoiceLighting.parse("Surprise me", continuous: true) == nil)
        precondition(VoiceLighting.parse("Hey Atlas, surprise me!", continuous: true)?.action == .surprise)
        for phrase in ["Why are the lights off?", "Don't change my lights", "Make a scene without blue",
                       "What is the forecast?", "Set my lights to blue and then wake my computer", "Neon ocean", "Set lights to -25%", "Turn off lamp two and mute"] {
            precondition(match(phrase).action == .review)
        }
        print("Voice Lighting AI routing passed")
    }
}
