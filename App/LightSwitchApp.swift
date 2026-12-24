import SwiftUI
import UIKit

@main
struct LightSwitchApp: App {
    var body: some Scene { WindowGroup { Home() } }
}

struct Home: View {
    @Environment(\.scenePhase) private var phase
    @State private var events = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Build \(Diagnostics.build)", systemImage: "lightbulb")
                    Text("Add the Light Switch widget to your Home Screen. Check that it shows this build number, then return here.")
                    Text("Bulb control isn’t included in this build.").foregroundStyle(.secondary)
                }
                Section("Debug log") {
                    HStack {
                        Button("Refresh") { refresh() }
                        Spacer()
                        Button(copied ? "Copied" : "Copy") {
                            UIPasteboard.general.string = events
                            copied = true
                        }
                    }.buttonStyle(.borderless)
                    Text(events).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            }
            .navigationTitle("Light Switch")
            .onChange(of: phase, initial: true) {
                if phase == .active {
                    Diagnostics.log("App active")
                    refresh()
                }
            }
        }
    }

    private func refresh() {
        copied = false
        events = Diagnostics.read()
    }
}
