import AppIntents

struct LightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TurnOnIntent(), phrases: ["Turn on lights with \(.applicationName)"],
                    shortTitle: "Turn On", systemImageName: "lightbulb.fill")
        AppShortcut(intent: TurnOffIntent(), phrases: ["Turn off lights with \(.applicationName)"],
                    shortTitle: "Turn Off", systemImageName: "lightbulb.slash")
        AppShortcut(intent: SwitchIntent(), phrases: ["Toggle lights with \(.applicationName)"],
                    shortTitle: "Toggle", systemImageName: "power")
    }
}
