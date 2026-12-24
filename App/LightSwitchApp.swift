import SwiftUI
import UIKit

@main
struct LightSwitchApp: App {
    @StateObject private var hue = HueController.shared
    var body: some Scene { WindowGroup { Home(hue: hue) } }
}

struct Home: View {
    @ObservedObject var hue: HueController
    @State private var editing: Bulb?
    @State private var name = ""
    @State private var removing: Bulb?

    var body: some View {
        NavigationStack {
            List {
                if !hue.bulbs.isEmpty {
                    Section {
                        HStack {
                            Label("All lights", systemImage: "lightbulb.2.fill").font(.headline)
                            Spacer()
                            Text("\(hue.bulbs.filter(\.isOn).count) of \(hue.bulbs.count) on")
                                .foregroundStyle(.secondary)
                        }
                        actions("all")
                    }
                    Section("Last confirmed") {
                        ForEach(hue.bulbs) { bulb in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: bulb.isOn ? "lightbulb.fill" : "lightbulb")
                                        .foregroundStyle(bulb.isOn ? Color.orange : .secondary)
                                    VStack(alignment: .leading) {
                                        Text(bulb.name).font(.headline)
                                        Text("\(bulb.isOn ? "On" : "Off") · \(bulb.confirmed.formatted())")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Menu {
                                        Button("Rename") { name = bulb.name; editing = bulb }
                                        Button("Check power") { hue.control(bulb, nil) }
                                        Button("Remove", role: .destructive) { removing = bulb }
                                    } label: {
                                        Image(systemName: "ellipsis.circle").font(.title2).padding(6)
                                    }.disabled(hue.busy).accessibilityLabel("Manage \(bulb.name)")
                                }
                                actions(bulb.id.uuidString)
                            }.padding(.vertical, 4)
                        }
                    }
                }
                Section("Add a Hue bulb") {
                    Button { hue.scan() } label: {
                        Label("Scan for bulbs", systemImage: "plus.circle")
                    }.disabled(hue.busy)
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
                } footer: { Text("Keep wall power on, close Hue and stay near the bulb. Tap Pair if asked.") }
                Section {
                    NavigationLink("Debug log") { DebugLog() }
                } footer: { Text("Build \(Diagnostics.build)") }
            }
            .navigationTitle("Light Switch")
            .safeAreaInset(edge: .bottom) {
                if !hue.message.isEmpty {
                    HStack {
                        if hue.busy { ProgressView() }
                        Text(hue.message).font(.footnote).lineLimit(4)
                        Spacer()
                        if hue.busy && !hue.running { Button("Stop") { hue.cancel() } }
                    }.padding().background(.regularMaterial)
                }
            }
            .alert("Rename bulb", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { bulb in
                TextField("Name", text: $name)
                Button("Save") { hue.edit(bulb, name: name) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove from Light Switch?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { bulb in
                Button("Remove \(bulb.name)", role: .destructive) { hue.edit(bulb, name: nil) }
            }
            .onAppear { Diagnostics.log("App view appeared") }
        }
    }

    private func actions(_ id: String) -> some View {
        HStack {
            Button { Task { await hue.run(.on, id: id) } } label: {
                Text("On").frame(maxWidth: .infinity)
            }.tint(.orange)
            Button { Task { await hue.run(.off, id: id) } } label: {
                Text("Off").frame(maxWidth: .infinity)
            }.tint(.indigo)
            Button { Task { await hue.run(.toggle, id: id) } } label: {
                Text("Toggle").frame(maxWidth: .infinity)
            }.tint(.teal)
        }.buttonStyle(.borderedProminent).disabled(hue.busy)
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
