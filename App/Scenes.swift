import SwiftUI
import WidgetKit
import AppIntents

struct ScenesSection: View {
    @ObservedObject var hue: HueController
    @State private var scenes: [LightScene] = []
    @State private var editing: LightScene?
    @State private var error = ""

    var body: some View {
        Section {
            if !scenes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(scenes) { scene in
                            VStack(alignment: .leading, spacing: 4) {
                                Button {
                                    Task { await hue.run(.on, scene: scene) }
                                } label: {
                                    SceneSwatch(scene: scene).frame(width: 132, height: 78)
                                }.buttonStyle(.plain).disabled(hue.busy)
                                HStack {
                                    if scene.favorite { Image(systemName: "star.fill").foregroundStyle(.orange) }
                                    Spacer()
                                    Button("Edit") { editing = scene }.buttonStyle(.borderless)
                                }.font(.caption.bold()).frame(width: 126)
                            }
                        }
                    }
                }
            }
            NavigationLink {
                SceneGallery(hue: hue, scenes: $scenes)
            } label: {
                Label("Scene gallery", systemImage: "photo.stack")
                Spacer()
                Text("\(GalleryRecipe.all.count)").foregroundStyle(.secondary)
            }.disabled(hue.busy || !error.isEmpty)
            Button { editing = LightScene(lamps: hue.bulbs.map(SceneLamp.init)) } label: {
                Label("Create scene", systemImage: "sparkles")
            }.disabled(hue.busy || !error.isEmpty)
            Button {
                Task {
                    if await hue.run(.on, capture: true) {
                        editing = LightScene(lamps: hue.bulbs.map(SceneLamp.init))
                    }
                }
            } label: {
                Label("Capture Hue Scene", systemImage: "camera.aperture")
            }.disabled(hue.busy || !error.isEmpty)
            if !error.isEmpty { Text(error).font(.footnote) }
        } header: { Text("Scenes") }
        .onAppear {
            do { scenes = try LightScene.read() }
            catch { self.error = "Couldn’t read saved scenes." }
        }
        .sheet(item: $editing) { scene in
            SceneEditor(draft: scene, bulbs: hue.bulbs, scenes: $scenes)
        }
    }
}

struct SceneEditor: View {
    @State var draft: LightScene
    let bulbs: [Bulb]
    @Binding var scenes: [LightScene]
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var error = ""

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var exists: Bool { scenes.contains { $0.id == draft.id } }
    private var duplicate: Bool {
        scenes.contains { $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Scene name", text: $draft.name)
                    Toggle("Show in Scenes widget", isOn: $draft.favorite)
                    if duplicate { Text("Choose another name.").foregroundStyle(.red) }
                }
                Section {
                    Menu("Start from a template") {
                        Button("Sunset") { template("Sunset", [6, 4, 3]) }
                        Button("Lagoon") { template("Lagoon", [2, 5, 7]) }
                        Button("Cinema") { template("Cinema", [3, 7, 4], dim: true) }
                        Button("Current lights") { draft.lamps = bulbs.map(SceneLamp.init) }
                    }
                } footer: {
                    Text("Current lights uses the last confirmed settings. Unknown values stay unchanged when the scene runs. Editing here won’t change the lights.")
                }
                Section("Lights") {
                    ForEach($draft.lamps) { $lamp in
                        if let bulb = bulbs.first(where: { $0.id == lamp.id }) {
                            SceneLampEditor(lamp: $lamp, name: bulb.label(in: bulbs))
                        }
                    }
                    ForEach(bulbs.filter { bulb in !draft.lamps.contains { $0.id == bulb.id } }) { bulb in
                        Button("Include \(bulb.label(in: bulbs))") { draft.lamps.append(SceneLamp(bulb)) }
                    }
                }
                if exists {
                    Button("Delete scene", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete this scene?", isPresented: $deleting) {
                            Button("Delete scene", role: .destructive) { save(delete: true) }
                        }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(exists ? "Edit scene" : "New scene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(delete: false) }.disabled(name.isEmpty || duplicate || draft.lamps.isEmpty)
                }
            }
            .onAppear { draft.lamps.removeAll { lamp in !bulbs.contains { $0.id == lamp.id } } }
        }
    }

    private func template(_ title: String, _ indices: [Int], dim: Bool = false) {
        if name.isEmpty { draft.name = title }
        draft.lamps = bulbs.enumerated().map { index, bulb in
            var lamp = SceneLamp(bulb)
            let choice = ColorPreset.choices[indices[index % indices.count]].look
            lamp.on = true
            lamp.tone = choice
            lamp.brightness = dim ? 15 : choice.brightness
            return lamp
        }
    }

    private func save(delete: Bool) {
        var next = scenes
        draft.name = name
        if delete { next.removeAll { $0.id == draft.id } }
        else if let index = next.firstIndex(where: { $0.id == draft.id }) { next[index] = draft }
        else { next.append(draft) }
        do {
            try LightScene.save(next)
            scenes = next
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch.Scenes")
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch.Actions")
            LightShortcuts.updateAppShortcutParameters()
            dismiss()
        } catch { self.error = "Couldn’t save scenes. Try again." }
    }
}

private struct SceneLampEditor: View {
    @Binding var lamp: SceneLamp
    let name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(name, isOn: $lamp.on)
            if lamp.on {
                HStack {
                    ForEach(ColorPreset.choices) { choice in
                        Button { lamp.tone = choice.look } label: {
                            Circle().fill(choice.look.color).frame(maxWidth: 32)
                                .overlay(Circle().stroke(.primary, lineWidth: lamp.tone?.tone == choice.look.tone ? 2 : 0))
                        }.buttonStyle(.plain).accessibilityLabel(choice.id)
                    }
                }
                HStack {
                    Circle().fill(lamp.tone?.color ?? Color.secondary).frame(width: 18, height: 18)
                    Slider(value: Binding(get: { lamp.brightness ?? 80 }, set: { lamp.brightness = $0 }),
                           in: 1...100, step: 1).accessibilityLabel("Brightness")
                    Text(lamp.brightness.map { "\(Int($0.rounded()))%" } ?? "Keep").font(.caption.monospacedDigit())
                }
            }
        }.padding(.vertical, 4)
    }
}
