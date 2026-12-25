import SwiftUI
import WidgetKit
import AppIntents

struct ScenesSection: View {
    @ObservedObject var hue: HueController
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var feedbackID = ""
    @State private var feedback = ""
    @State private var scenes: [LightScene] = []
    @State private var editing: LightScene?
    @State private var error = ""
    @ObservedObject private var store = ProStore.shared
    @State private var showPro = false

    private var atLimit: Bool {
        !ProAccess.canSave(count: scenes.count, existing: false, isPro: store.isPro)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scenes").accessibilityAddTraits(.isHeader).font(.title2.bold())
                Spacer()
                NavigationLink {
                    SceneGallery(hue: hue, scenes: $scenes)
                } label: {
                    HStack(spacing: 5) {
                        Text("Gallery")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.font(.subheadline.bold()).foregroundStyle(Color.amber).frame(minHeight: 44)
                }.disabled(!error.isEmpty)
                if atLimit {
                    Button("Pro") { showPro = true }.font(.caption.bold()).foregroundStyle(Color.amber)
                        .accessibilityLabel("Free scene limit reached. See Glowharp Pro")
                }
                Menu {
                    Button {
                        guard !atLimit else { showPro = true; return }
                        editing = LightScene(lamps: hue.bulbs.map(SceneLamp.init))
                    } label: { Label("Create scene", systemImage: "sparkles") }
                    Button {
                        guard !atLimit else { showPro = true; return }
                        Task {
                            if await hue.run(.on, capture: true) {
                                editing = LightScene(lamps: hue.bulbs.map(SceneLamp.init))
                            }
                        }
                    } label: { Label("Capture Current Lights", systemImage: "camera.aperture") }
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                        .background(.white.opacity(0.08), in: Circle())
                }.accessibilityLabel("Add a scene").disabled(hue.busy || !error.isEmpty)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(scenes.filter(\.favorite) + scenes.filter { !$0.favorite }) { scene in
                        let palette = scene.lamps.map { $0.on ? ($0.tone?.color ?? Color.amber) : Color.gray }
                        ZStack(alignment: .topTrailing) {
                            Button {
                                apply(scene, key: scene.id.uuidString)
                            } label: {
                                card(scene.name, key: scene.id.uuidString, palette: palette) {
                                    LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                                    if scene.favorite {
                                        Image(systemName: "star.fill").font(.caption)
                                            .padding(6).background(.black.opacity(0.65), in: Circle()).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(14)
                                    }
                                }
                            }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1)
                            Button { editing = scene } label: {
                                Image(systemName: "pencil").font(.subheadline.bold())
                                    .frame(width: 30, height: 30).background(.black.opacity(0.48), in: Circle())
                                    .frame(width: 44, height: 44)
                            }.accessibilityLabel("Edit \(scene.name)")
                        }
                    }
                    ForEach(GalleryRecipe.all) { recipe in
                        Button {
                            apply(recipe.scene(for: hue.bulbs), key: "preset-\(recipe.id)")
                        } label: {
                            card(recipe.name, key: "preset-\(recipe.id)", palette: recipe.colors.indices.map { recipe.look(at: $0).color }) {
                                Image("gallery\(recipe.id)").resizable().scaledToFill()
                            }
                        }.disabled(hue.busy).opacity(hue.busy ? 0.5 : 1)
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled()
            if !error.isEmpty { Text(error).font(.footnote) }
        }
        .onAppear {
            do { scenes = try LightScene.read() }
            catch { self.error = "Couldn’t read saved scenes." }
        }
        .sheet(isPresented: $showPro) { ProSheet() }
        .sheet(item: $editing) { scene in
            SceneEditor(draft: scene, bulbs: hue.bulbs, scenes: $scenes)
        }
    }
    private func apply(_ scene: LightScene, key: String) {
        guard !hue.busy else { return }
        feedbackID = key
        feedback = "Setting…"
        let count = hue.bulbs.filter { bulb in scene.lamps.contains { $0.id == bulb.id } }.count
        Task { @MainActor in
            let ok = await hue.run(.on, scene: scene)
            feedback = ok ? "Set" : "\(min(count, hue.confirmedCount)) of \(count) set"
            try? await Task.sleep(for: .seconds(2))
            if feedbackID == key && feedback != "Setting…" { feedbackID = "" }
        }
    }

    private func card<Artwork: View>(_ name: String, key: String, palette: [Color], @ViewBuilder artwork: () -> Artwork) -> some View {
        Color.ink.frame(width: typeSize.isAccessibilitySize ? 245 : 152, height: typeSize.isAccessibilitySize ? 270 : 140)
            .overlay { artwork() }
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.08), .black.opacity(0.87)],
                                    startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: -2) {
                        ForEach(Array(palette.prefix(5).enumerated()), id: \.offset) { _, color in
                            Circle().fill(color).frame(width: 12, height: 12)
                                .overlay(Circle().stroke(.white.opacity(0.48), lineWidth: 0.7))
                        }
                    }
                    Text(name).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                }.padding(14)
            }
            .overlay {
                if key == feedbackID {
                    Text(feedback).font(.caption.bold()).padding(8)
                        .background(.black.opacity(0.8), in: Capsule())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.14)))
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
    }
}

struct SceneEditor: View {
    @State var draft: LightScene
    let bulbs: [Bulb]
    @Binding var scenes: [LightScene]
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var error = ""
    @ObservedObject private var store = ProStore.shared
    @State private var showPro = false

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
                    Toggle("Favorite", isOn: $draft.favorite)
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
            .sheet(isPresented: $showPro) { ProSheet() }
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
        guard var next = try? LightScene.read() else {
            error = "Couldn’t read your saved scenes."
            return
        }
        let existing = next.contains { $0.id == draft.id }
        if !delete && !ProAccess.canSave(count: next.count, existing: existing, isPro: store.isPro) {
            showPro = true
            return
        }
        draft.name = name
        if delete { next.removeAll { $0.id == draft.id } }
        else if let index = next.firstIndex(where: { $0.id == draft.id }) { next[index] = draft }
        else { next.append(draft) }
        do {
            try LightScene.save(next)
            scenes = next
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                    ForEach(ColorPreset.choices) { choice in
                        Button { lamp.tone = choice.look } label: {
                            Circle().fill(choice.look.color).frame(width: 32, height: 32)
                                .overlay(Circle().stroke(.primary, lineWidth: lamp.tone?.tone == choice.look.tone ? 2 : 0))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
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
