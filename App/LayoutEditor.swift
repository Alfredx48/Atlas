import SwiftUI
import WidgetKit

struct LayoutEditor: View {
    let bulbs: [Bulb]
    @ObservedObject private var store = ProStore.shared
    @State private var size: LayoutSize
    @State private var ids: [String]
    @State private var scenes = (try? LightScene.read()) ?? []
    @State private var picking = false
    @State private var showPro = false
    @State private var search = ""
    @State private var failure = false

    @MainActor
    init(bulbs: [Bulb]) {
        self.bulbs = bulbs
        let initial: LayoutSize = ProStore.shared.isPro ? .medium : .small
        _size = State(initialValue: initial)
        _ids = State(initialValue: initial.read())
    }

    private var locked: Bool { size.requiresPro && !store.isPro }

    private func update(_ next: [String]) {
        guard !locked else {
            showPro = true
            return
        }
        do {
            try size.save(next)
            ids = next
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
        } catch { failure = true }
    }

    var body: some View {
        let options = TileChoice.list(bulbs, scenes)
        List {
            Picker("Widget size", selection: $size) {
                Text("Small").tag(LayoutSize.small)
                Text(store.isPro ? "Medium" : "Medium · Pro").tag(LayoutSize.medium)
                Text(store.isPro ? "Large" : "Large · Pro").tag(LayoutSize.large)
            }.pickerStyle(.segmented)
            if locked {
                Section {
                    Button { showPro = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.black)
                                .frame(width: 36, height: 36)
                                .background(Color.amber, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Unlock Glowharp Pro")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("Customize up to \(size.rawValue) actions on \(size == .medium ? "Medium" : "Large") widgets.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            Section {
                ForEach(ids, id: \.self) { id in
                    if let choice = options.first(where: { $0.id == id }) {
                        row(choice)
                    } else {
                        Label("Unavailable", systemImage: "questionmark.circle")
                    }
                }
                .onMove { offsets, destination in
                    guard !locked else { showPro = true; return }
                    var next = ids
                    next.move(fromOffsets: offsets, toOffset: destination)
                    update(next)
                }
                .onDelete { offsets in
                    guard !locked else { showPro = true; return }
                    var next = ids
                    next.remove(atOffsets: offsets)
                    if !next.isEmpty { update(next) }
                }
                .moveDisabled(locked)
                .deleteDisabled(locked || ids.count == 1)
                .opacity(locked ? 0.6 : 1)
            } header: {
                Text(locked ? "Pro layout preview" : "\(ids.count) of \(size.rawValue) actions")
            } footer: {
                if locked {
                    Text("On and Off are free on larger widgets. Pro lets you customize this layout.")
                } else {
                    Text("Changes save automatically. Widgets with their own Actions keep those choices. Clear Actions in Edit Widget or add a fresh widget to use this layout.")
                }
            }
            Button {
                if locked {
                    showPro = true
                } else {
                    search = ""
                    picking = true
                }
            } label: {
                Label("Add action", systemImage: "plus.circle")
            }.disabled(!locked && ids.count >= size.rawValue)
            Button("Restore defaults") {
                if locked {
                    showPro = true
                } else {
                    update(size.defaults)
                }
            }
        }
        .navigationTitle("Widget layout")
        .environment(\.editMode, .constant(locked ? .inactive : .active))
        .task { await store.refresh() }
        .onChange(of: size) { _, newSize in
            ids = newSize.read()
            if newSize.requiresPro && !store.isPro {
                picking = false
                showPro = true
            }
        }
        .onChange(of: store.isPro) { _, isPro in
            if !isPro && size.requiresPro {
                picking = false
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                List(options.filter { choice in
                    !ids.contains(choice.id) && (search.isEmpty || choice.name.localizedCaseInsensitiveContains(search)
                        || choice.detail.localizedCaseInsensitiveContains(search))
                }, id: \.id) { choice in
                    Button {
                        update(ids + [choice.id])
                        picking = false
                    } label: { row(choice) }
                }
                .navigationTitle("Add action")
                .searchable(text: $search)
                .toolbar { Button("Cancel") { picking = false } }
            }
        }
        .alert("Couldn’t save widget layout", isPresented: $failure) { Button("OK") {} }
        .sheet(isPresented: $showPro) { ProSheet() }
    }

    private func row(_ choice: TileChoice) -> some View {
        HStack(spacing: 12) {
            if let data = choice.swatchPNG, let icon = UIImage(data: data) {
                Image(uiImage: icon).resizable().frame(width: 32, height: 32)
            } else {
                ActionBadge(choice: choice, scenes: scenes)
            }
            VStack(alignment: .leading) {
                Text(choice.name)
                Text(choice.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
