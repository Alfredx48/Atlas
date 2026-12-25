import SwiftUI
import WidgetKit

struct LayoutEditor: View {
    let bulbs: [Bulb]
    @State private var size = LayoutSize.medium
    @State private var ids = LayoutSize.medium.read()
    @State private var scenes = (try? LightScene.read()) ?? []
    @State private var picking = false
    @State private var search = ""
    @State private var failure = false

    private func update(_ next: [String]) {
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
                Text("Medium").tag(LayoutSize.medium)
                Text("Large").tag(LayoutSize.large)
            }.pickerStyle(.segmented)
            Section {
                ForEach(ids, id: \.self) { id in
                    if let choice = options.first(where: { $0.id == id }) {
                        row(choice)
                    } else {
                        Label("Unavailable", systemImage: "questionmark.circle")
                    }
                }
                .onMove { offsets, destination in
                    var next = ids
                    next.move(fromOffsets: offsets, toOffset: destination)
                    update(next)
                }
                .onDelete { offsets in
                    var next = ids
                    next.remove(atOffsets: offsets)
                    if !next.isEmpty { update(next) }
                }
                .deleteDisabled(ids.count == 1)
            } header: {
                Text("\(ids.count) of \(size.rawValue) actions")
            } footer: {
                Text("Changes save automatically. Widgets with their own Actions keep those choices. Clear Actions in Edit Widget or add a fresh widget to use this layout.")
            }
            Button { search = ""; picking = true } label: {
                Label("Add action", systemImage: "plus.circle")
            }.disabled(ids.count >= size.rawValue)
            Button("Restore defaults") { update(size.defaults) }
        }
        .navigationTitle("Widget layout")
        .environment(\.editMode, .constant(.active))
        .onChange(of: size) { _, newSize in ids = newSize.read() }
        .alert("Couldn’t save widget layout", isPresented: $failure) { Button("OK") {} }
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
