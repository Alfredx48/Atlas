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
        precondition(match("Undo that.").action == .undo)
        precondition(match("Make it warmer.").action == .adjust(.warmer))
        precondition(match("Make it cooler?").action == .review)
        precondition(VoiceLighting.parse("Hey Atlas, make it a little brighter", continuous: true)?.action == .adjust(.brighter))
        precondition(VoiceLighting.parse("Make it warmer", continuous: true) == nil)
        let white = LightLook(kelvin: 3000, white: true, capturedTone: Data([77, 1]))
        let warmer = VoiceLighting.Adjustment.warmer.adjusted(white)
        precondition(warmer.kelvin == 2600 && warmer.tone != white.tone)
        precondition(VoiceLighting.Adjustment.cooler.adjusted(white).kelvin == 3400)
        precondition(VoiceLighting.Adjustment.brighter.level(98) == 100)
        precondition(VoiceLighting.Adjustment.dimmer.level(8) == 1)
        precondition(VoiceLighting.Adjustment.warmer.adjusted(LightLook(hue: 0.24)).hue < 0.24)
        print("Voice Lighting AI routing passed")
    }
}
