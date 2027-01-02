import Foundation

@main enum PhoneVoiceTests {
    static func main() {
        func parse(_ text: String) -> PhoneVoice? { PhoneVoice.parse(text, continuous: false) }
        precondition(parse("What's my home city?") == PhoneVoice(setting: .city, enabled: nil))
        precondition(parse("What is my connection mode?")?.setting == .route)
        precondition(parse("What does notify when ready do?") == PhoneVoice(setting: .ready, enabled: nil))
        precondition(parse("Turn off Open T three Code on iPhone.") == PhoneVoice(setting: .launch, enabled: false))
        precondition(parse("Enable notify when ready")?.enabled == true)
        precondition(PhoneVoice.parse("Hey Atlas, disable Hey Atlas", continuous: true)?.enabled == false)
        precondition(PhoneVoice.parse("Enable notify when ready", continuous: true) == nil)
        for phrase in ["Don't enable notify when ready", "Turn on the lights", "Enable watch alerts",
                       "Enable notify when ready and disable Hey Atlas", "Is it safe to disable Hey Atlas?"] {
            precondition(parse(phrase) == nil)
        }
        print("Phone voice tests passed")
    }
}
