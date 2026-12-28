import SwiftUI

struct SceneGallery: View {
    @ObservedObject var hue: HueController
    @Binding var scenes: [LightScene]
    var target: UUID? = nil
    @ObservedObject private var store = ProStore.shared
    @State private var showPro = false
    @State private var collection = "All scenes"
    @State private var search = ""
    @State private var draft: LightScene?
    @State private var offsets: [Int: Int] = [:]
    @State private var selected: Int?
    @State private var applying = false

    private var matches: [GalleryRecipe] {
        (GalleryRecipe.all + GalleryRecipe.actionExtras + GalleryRecipe.additions).filter {
            (collection == "All scenes" || $0.collection == collection) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                Text(hue.bulbs.isEmpty ? "Add a light in Devices to apply a scene." : target != nil ? "Set a scene on this light only." : "Set a scene on all lights, or edit a copy to choose a different color for each lamp.")
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(matches) { recipe in
                    card(recipe)
                }
                if matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }.padding()
        }
        .scrollContentBackground(.hidden).background(Color.midnight)
            .navigationTitle("Scene gallery")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("Collection", selection: $collection) {
                    ForEach(["All scenes", "Originals", "Nature", "At home", "Electric"], id: \.self) { Text($0) }
                }.pickerStyle(.menu)
            }
        }
        .searchable(text: $search, prompt: "Find a scene")
        .sheet(isPresented: $showPro) { ProSheet() }
        .sheet(item: $draft) { scene in
            SceneEditor(draft: scene, bulbs: hue.bulbs, scenes: $scenes)
        }
        .safeAreaInset(edge: .bottom) {
            if selected != nil && !hue.message.isEmpty {
                Text(hue.message).font(.footnote).frame(maxWidth: .infinity).padding().background(.regularMaterial)
            }
        }
    }

    private func card(_ recipe: GalleryRecipe) -> some View {
        let offset = offsets[recipe.id, default: 0]
        return VStack(spacing: 0) {
            Group {
                if GalleryRecipe.all.contains(where: { $0.id == recipe.id }) {
                    Image("gallery\(recipe.id)").resizable().scaledToFit()
                } else {
                    LinearGradient(colors: recipe.colors.indices.map {
                        recipe.look(at: ($0 + offset) % recipe.colors.count).color
                    }, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .aspectRatio(1.9, contentMode: .fit)
                }
            }
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    HStack {
                        if hue.activeScene?.key == "preset-\(recipe.id)" {
                            Image(systemName: "checkmark.circle.fill").accessibilityLabel("Active")
                        }
                        Text(recipe.name)
                    }.font(.title2.bold()).foregroundStyle(.white).padding()
                }
                .accessibilityLabel(recipe.name)
            VStack(spacing: 12) {
                HStack {
                    HStack(spacing: -4) {
                        ForEach(recipe.colors.indices, id: \.self) { i in
                            Circle().fill(recipe.look(at: (i + offset) % recipe.colors.count).color)
                                .frame(width: 27, height: 27)
                                .overlay(Circle().stroke(.black.opacity(0.12)))
                        }
                    }.accessibilityHidden(true)
                    Spacer()
                    Label("\(recipe.percent)%", systemImage: "sun.max").font(.caption.monospacedDigit())
                    if recipe.colors.count > 1 {
                        Button {
                            offsets[recipe.id] = (offset + 1) % recipe.colors.count
                        } label: {
                            Image(systemName: "shuffle").frame(width: 44, height: 44)
                        }.accessibilityLabel("Rotate palette")
                    }
                }.frame(minHeight: 44)
                HStack {
                    Button {
                        let lights = hue.bulbs.filter { target == nil || $0.id == target }
                        guard !lights.isEmpty else { return }
                        let scene = recipe.scene(for: lights, offset: offset)
                        selected = recipe.id
                        applying = true
                        Task {
                            _ = await hue.run(.on, scene: scene, sceneKey: "preset-\(recipe.id)")
                            applying = false
                        }
                    } label: {
                        Text(applying && selected == recipe.id ? "Setting…" : "Set once")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                    if target == nil {
                    Button {
                        guard ProAccess.canSave(count: scenes.count, existing: false, isPro: store.isPro) else {
                            showPro = true
                            return
                        }
                        var copy = recipe.scene(for: hue.bulbs, offset: offset)
                        var number = 2
                        while scenes.contains(where: { $0.name.localizedCaseInsensitiveCompare(copy.name) == .orderedSame }) {
                            copy.name = "\(recipe.name) \(number)"
                            number += 1
                        }
                        draft = copy
                    } label: {
                        Label("Edit copy", systemImage: "pencil").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                    }
                }.controlSize(.large)
            }.padding([.horizontal,.bottom]).padding(.top, 4)
                .disabled(hue.busy || applying || hue.bulbs.isEmpty)
        }
        .background(Color.ink)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
