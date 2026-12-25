import SwiftUI
import UIKit

@main
struct LightSwitchApp: App {
    @StateObject private var hue = HueController.shared
    init() { LightShortcuts.updateAppShortcutParameters() }
    var body: some Scene { WindowGroup { Home(hue: hue) } }
}

struct Home: View {
    @ObservedObject var hue: HueController
    private struct EditorTarget: Identifiable {
        let id: String
        let title: String
        let draft: LightLook
    }
    @State private var editor: EditorTarget?
    @State private var editing: Bulb?
    @State private var name = ""
    @State private var room = ""
    @State private var removing: Bulb?

    var body: some View {
        NavigationStack {
            List {
                if !hue.bulbs.isEmpty {
                    Section {
                        allLights
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    ScenesSection(hue: hue)
                    NavigationLink {
                        LayoutEditor(bulbs: hue.bulbs)
                    } label: {
                        Label("Widget layout", systemImage: "square.grid.2x2")
                    }
                    Section("My lights") {
                        ForEach(hue.bulbs) { bulb in
                            bulbRow(bulb)
                        }
                    }
                }
                discovery
                Section {
                    NavigationLink("Siri & Shortcuts") { SiriGuide() }
                    NavigationLink("Debug log") { DebugLog() }
                } footer: { Text("Build \(Diagnostics.build)") }
            }
            .navigationTitle("Light Switch")
            .listSectionSpacing(18)
            .sheet(item: $editor) { item in
                LightEditor(hue: hue, id: item.id, title: item.title, draft: item.draft)
            }
            .safeAreaInset(edge: .bottom) {
                if hue.busy || (!hue.message.isEmpty && !hue.message.hasSuffix(" confirmed")) {
                    HStack {
                        if hue.busy { ProgressView() }
                        Text(hue.message).font(.footnote).lineLimit(4)
                        Spacer()
                        if hue.busy && !hue.running { Button("Stop") { hue.cancel() } }
                    }.padding().background(.regularMaterial)
                }
            }
            .alert("Lamp details", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { bulb in
                TextField("Name", text: $name)
                TextField("Room (optional)", text: $room)
                Button("Save") { hue.edit(bulb, name: name, room: room) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove from Light Switch?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { bulb in
                Button("Remove \(bulb.name)", role: .destructive) { hue.edit(bulb, name: nil) }
            }
            .onAppear { Diagnostics.log("App view appeared") }
        }
    }

    private var allLights: some View {
        let active = hue.bulbs.filter(\.isOn)
        let color = active.first?.glow ?? Color.amber
        return VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("All lights").font(.title2.bold())
                    Text("\(active.count) of \(hue.bulbs.count) on").font(.subheadline).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                HStack(spacing: -7) {
                    ForEach(hue.bulbs.prefix(5)) { bulb in
                        Circle().fill(bulb.isOn ? bulb.glow : Color.gray)
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Color.ink, lineWidth: 2))
                    }
                }
            }
            actions("all")
            Button {
                editor = EditorTarget(id: "all", title: "All lights", draft: active.first?.editorLook ?? hue.bulbs.first?.editorLook ?? LightLook())
            } label: {
                Label("Color & brightness", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(.white.opacity(0.13), in: Capsule())
            }.buttonStyle(.plain).disabled(hue.busy)
        }
        .foregroundStyle(.white).padding(20)
        .background(RadialGradient(colors: [color.opacity(0.36), .clear], center: .topTrailing, startRadius: 0, endRadius: 245))
        .background(Color.ink).clipShape(RoundedRectangle(cornerRadius: 26))
    }

    private func bulbRow(_ bulb: Bulb) -> some View {
        let title = bulb.label(in: hue.bulbs)
        return VStack(spacing: 12) {
            HStack {
                Button {
                    editor = EditorTarget(id: bulb.id.uuidString, title: title, draft: bulb.editorLook)
                } label: {
                    HStack(spacing: 12) {
                        LampMark(color: bulb.glow, lit: bulb.isOn)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.headline).lineLimit(1)
                            HStack(spacing: 4) {
                                Text(bulb.isOn ? "On" : "Off")
                                if bulb.isOn, let brightness = bulb.brightness { Text("· \(Int(brightness.rounded()))%") }
                                Text("·")
                                Text(bulb.confirmed, style: .time)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(hue.busy).accessibilityHint("Adjust color and brightness")
                Menu {
                    Button("Rename or set room") { name = bulb.name; room = bulb.room ?? ""; editing = bulb }
                    Button("Check power") { hue.control(bulb, nil) }
                    Button("Remove", role: .destructive) { removing = bulb }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2).frame(width: 36, height: 44)
                }.disabled(hue.busy).accessibilityLabel("Manage \(title)")
            }
            actions(bulb.id.uuidString)
        }.padding(.vertical, 6)
    }

    private var discovery: some View {
        Section {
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
        } header: { Text("Add a Hue bulb") } footer: {
            Text("Keep wall power on, close Hue and stay near the bulb. Tap Pair if asked.")
        }
    }

    private func actions(_ id: String) -> some View {
        HStack(spacing: 8) {
            powerButton(.on, "On", id)
            powerButton(.off, "Off", id)
            powerButton(.toggle, "Toggle", id)
        }.disabled(hue.busy)
    }

    private func powerButton(_ command: PowerAction, _ title: String, _ id: String) -> some View {
        Button { Task { await hue.run(command, id: id) } } label: {
            Text(title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(command == .on ? Color.ink : (id == "all" ? .white : .primary))
                .background(command == .on ? Color.amber : Color.gray.opacity(0.20), in: Capsule())
        }.buttonStyle(.plain)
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
