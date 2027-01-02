import Foundation

/// Only exact, single-setting requests qualify for an on-device confirmation.
struct PhoneVoice: Equatable {
    enum Setting: String, CaseIterable {
        case ready = "Notify when ready"
        case launch = "Open T3 Code on iPhone"
        case wake = "Listen for Hey Atlas"
        case city = "Home city"
        case route = "Connection mode"
        case watch = "Watch alerts"

        var names: [String] {
            switch self {
            case .ready: return ["notify when ready", "workstation notifications", "ready notifications"]
            case .launch: return ["open t3 code on iphone", "open t3 code", "open t3", "automatic t3 launch"]
            case .wake: return ["hey atlas", "listen for hey atlas", "wake word"]
            case .city: return ["home city", "weather city"]
            case .route: return ["connection mode", "connection preference", "connection settings"]
            case .watch: return ["watch alerts", "atlas watch notifications"]
            }
        }

        var detail: String {
            switch self {
            case .ready: return "Workstation can notify you when your desktop is ready. iPhone notification permission is required."
            case .launch: return "Workstation can open T3 Code when the desktop is ready and Atlas is in front."
            case .wake: return "When you start listening, Atlas sends speech to your desktop to detect the wake phrase while this screen is open."
            case .city: return "Outdoor weather uses this saved location. Edit it in Climate."
            case .route: return "Automatic chooses an available controller. Phone prefers direct control. PC prefers the paired controller. Edit this in Connection."
            case .watch: return "A subscription lets Atlas Watch send device alerts. Review alert types in Watch and permissions in iPhone Settings."
            }
        }
    }

    let setting: Setting
    let enabled: Bool?

    static func parse(_ transcript: String, continuous: Bool) -> Self? {
        var text = transcript.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'", with: "")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            .replacingOccurrences(of: "t three", with: "t3")
            .replacingOccurrences(of: "t 3", with: "t3")
        if let prefix = ["hey atlas ", "hi atlas ", "okay atlas ", "atlas "].first(where: { text.hasPrefix($0) }) {
            text.removeFirst(prefix.count)
        } else if continuous { return nil }
        if text.hasPrefix("please ") { text.removeFirst(7) }
        for setting in Setting.allCases {
            for name in setting.names {
                for article in ["", "my ", "the "] {
                    let topic = article + name
                    if ["", "explain ", "what is ", "whats ", "tell me about ", "check "].contains(where: { text == $0 + topic })
                        || ["is \(topic) on", "is \(topic) enabled", "what does \(topic) do", "how does \(topic) work", "are \(topic) on"].contains(text) {
                        return Self(setting: setting, enabled: nil)
                    }
                    guard [.ready, .launch, .wake].contains(setting) else { continue }
                    for state in [true, false] {
                        let verb = state ? "enable" : "disable"
                        let toggle = state ? "on" : "off"
                        if ["\(verb) \(topic)", "turn \(toggle) \(topic)", "turn \(topic) \(toggle)", "set \(topic) to \(toggle)"].contains(text) {
                            return Self(setting: setting, enabled: state)
                        }
                    }
                }
            }
        }
        return nil
    }
}
