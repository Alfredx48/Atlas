import SwiftUI
import UIKit

@main
struct LightSwitchApp: App {
    @StateObject private var hue = HueController.shared
    var body: some Scene { WindowGroup { Home(hue: hue) } }
}

struct Home: View {
    @ObservedObject var hue: HueController
    @State private var removing = false

    var body: some View {
        NavigationStack {
            List {
                if let bulb = hue.bulb {
                    Section {
                        Label(bulb.name, systemImage: bulb.isOn ? "lightbulb.fill" : "lightbulb")
                            .font(.title2.bold()).foregroundStyle(bulb.isOn ? Color.orange : .primary)
                        Text("Last confirmed \(bulb.isOn ? "on" : "off") · \(bulb.confirmed.formatted())")
                            .font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            Button { hue.control(true) } label: {
                                Label("On", systemImage: "sun.max.fill").frame(maxWidth: .infinity)
                            }.tint(.orange)
                            Button { hue.control(false) } label: {
                                Label("Off", systemImage: "power").frame(maxWidth: .infinity)
                            }.tint(.indigo)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                        Button("Check power") { hue.control(nil) }
                    }.disabled(hue.busy)
                } else {
                    Section {
                        Label("Add a Hue bulb", systemImage: "lightbulb").font(.headline)
                        Text("Keep the wall switch on, close the Hue app and stand near the bulb. Allow Bluetooth and tap Pair if asked.")
                        Button("Scan for bulbs") { hue.scan() }.disabled(hue.busy)
                    }
                    if !hue.nearby.isEmpty {
                        Section("Choose one bulb") {
                            ForEach(hue.nearby) { item in
                                Button { hue.add(item) } label: {
                                    HStack {
                                        Text(item.name)
                                        Spacer()
                                        Text(String(item.id.uuidString.suffix(4)))
                                        if let signal = item.signal { Text("\(signal) dBm") }
                                    }
                                }.disabled(hue.busy && hue.stage != .scanning)
                            }
                        }
                    }
                }
                if !hue.message.isEmpty {
                    Section {
                        HStack {
                            if hue.busy { ProgressView() }
                            Text(hue.message)
                        }
                        if hue.busy { Button("Stop") { hue.cancel() } }
                    }
                }
                Section {
                    NavigationLink("Debug log") { DebugLog() }
                    if hue.bulb != nil {
                        Button("Remove bulb", role: .destructive) { removing = true }
                            .disabled(hue.busy)
                            .confirmationDialog("Remove from Light Switch only?", isPresented: $removing) {
                                Button("Remove bulb", role: .destructive) { hue.forget() }
                            }
                    }
                } footer: { Text("Build \(Diagnostics.build) · Widget test") }
            }
            .navigationTitle("Light Switch")
            .onAppear { Diagnostics.log("App view appeared, pid \(ProcessInfo.processInfo.processIdentifier)") }
        }
    }
}

struct DebugLog: View {
    @State private var events = ""
    @State private var copied = false
    var body: some View {
        ScrollView {
            Text(events).font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Debug log")
        .toolbar {
            Button("Refresh") { refresh() }
            Button(copied ? "Copied" : "Copy") {
                refresh()
                UIPasteboard.general.string = events
                copied = true
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        copied = false
        events = Diagnostics.read()
    }
}
