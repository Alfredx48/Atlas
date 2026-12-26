import SwiftUI

struct DesktopScenes: View {
    let snapshot: DesktopState
    let title: String
    let activeScene: SceneMatch?
    let apply: (String, String) -> Void
    @State private var search = ""
    @State private var collection = "All scenes"
    @Environment(\.dynamicTypeSize) private var typeSize

    // Use the PC's IDs and names for commands, and the phone's bundled artwork for display.
    private static let photos = Set(GalleryRecipe.all.map(\.id))
    private static let artwork = Dictionary(uniqueKeysWithValues:
        (GalleryRecipe.all + GalleryRecipe.actionExtras + GalleryRecipe.additions).map { ($0.id, $0) })

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scenes").accessibilityAddTraits(.isHeader).font(.title2.bold())
                Spacer()
                NavigationLink {
                    gallery
                } label: {
                    HStack(spacing: 5) {
                        Text("Gallery")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.font(.subheadline.bold()).foregroundStyle(Color.amber).frame(minHeight: 44)
                }
            }
            if let activeScene { ActiveSceneLabel(name: activeScene.name) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    savedCards(snapshot.scenes)
                    ForEach(snapshot.recipes.filter { Self.photos.contains($0.id) }) {
                        recipeCard($0)
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled()
        }
    }

    private var gallery: some View {
        let saved = snapshot.scenes.filter {
            ["All scenes", "Saved"].contains(collection) && (search.isEmpty || $0.localizedCaseInsensitiveContains(search))
        }
        let recipes = snapshot.recipes.filter {
            (collection == "All scenes" || Self.artwork[$0.id]?.collection == collection) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
        let width: CGFloat = typeSize.isAccessibilitySize ? 245 : 152
        return ScrollView {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 12)], spacing: 14) {
                savedCards(saved)
                ForEach(recipes) { recipeCard($0) }
            }.padding()
            if saved.isEmpty && recipes.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .background(Color.ink)
        .navigationTitle("Scene gallery")
        .searchable(text: $search, prompt: "Find a scene")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("Collection", selection: $collection) {
                    ForEach(["All scenes", "Saved", "Originals", "Nature", "At home", "Electric"], id: \.self) { Text($0) }
                }.pickerStyle(.menu)
            }
        }
    }

    private func savedCards(_ names: [String]) -> some View {
        ForEach(names, id: \.self) { name in
            Button { apply("scene", name) } label: {
                SceneCard(name: name, palette: [], feedback: nil, selected: activeScene?.key == "pc-\(name)") {
                    LinearGradient(colors: [.amber.opacity(0.65), .ink], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "bookmark.fill").font(.title2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding()
                }
            }.buttonStyle(.plain)
        }
    }

    private func recipeCard(_ item: DesktopState.Recipe) -> some View {
        let recipe = Self.artwork[item.id]
        let palette: [Color] = recipe.map { look in look.colors.indices.map { look.look(at: $0).color } } ?? [.amber, .ink]
        return Button { apply("recipe", String(item.id)) } label: {
            SceneCard(name: item.name, palette: palette, feedback: nil, selected: activeScene?.key == "preset-\(item.id)") {
                if Self.photos.contains(item.id) {
                    Image("gallery\(item.id)").resizable().scaledToFill()
                } else {
                    LinearGradient(colors: palette.count == 1 ? palette + palette : palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
        }.buttonStyle(.plain)
    }
}
