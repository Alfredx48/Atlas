import AppIntents
import SwiftUI

struct LightShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecallSceneIntent(), phrases: [
            "\(.applicationName) scene \(\.$scene)",
            "Run \(\.$scene) with \(.applicationName)"
        ], shortTitle: "Run Scene", systemImageName: "sparkles")
        // Avoid generic home automation commands that Siri routes to Apple Home.
        AppShortcut(intent: TurnOnIntent(), phrases: [
            "\(.applicationName) glow",
            "Run glow in \(.applicationName)",
            "Glow with \(.applicationName)"
        ], shortTitle: "Glow", systemImageName: "lightbulb.fill")
        AppShortcut(intent: TurnOffIntent(), phrases: [
            "\(.applicationName) blackout",
            "Run blackout in \(.applicationName)",
            "Blackout with \(.applicationName)"
        ], shortTitle: "Blackout", systemImageName: "lightbulb.slash")
        AppShortcut(intent: SwitchIntent(), phrases: [
            "\(.applicationName) flip",
            "Run flip in \(.applicationName)",
            "Flip with \(.applicationName)"
        ], shortTitle: "Flip", systemImageName: "power")
    }
}

struct SiriGuide: View {
    var body: some View {
        List {
            Section("Connection") {
                Text("Siri and widgets follow your Glowharp connection. For PC control, unlock your iPhone and keep Glowharp running on Windows. Windows scenes require the PC.")
            }
            Section("Say one of these to Siri") {
                command("Glowharp glow", "Turn all bulbs on")
                command("Glowharp blackout", "Turn all bulbs off")
                command("Glowharp flip", "Turn the group off if any light is on, otherwise turn it on")
            }
            Section("Saved scenes") {
                Text("For a scene named Sunset, try “Siri, Glowharp scene Sunset”. You can also pick Run Scene in Shortcuts.")
            }
            Section("If Siri opens Apple Home") {
                Text("Try “Run glow in Glowharp”. If Siri still chooses Home, give the action a personal shortcut name.")
                Text("In Shortcuts, tap + and search for Glowharp. Choose Turn On, Turn Off or Toggle. Select a bulb or leave Light empty for all.")
                Text("Rename the shortcut to something distinct, like “Firefly time”. Save it, run it once, then say “Siri, Firefly time”.")
                ShortcutsLink()
            }
        }
        .navigationTitle("Siri & Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func command(_ phrase: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(phrase)”").font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
