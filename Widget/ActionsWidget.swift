import AppIntents
import SwiftUI
import WidgetKit

struct ChooseActions: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Control your lights"
    static var description = IntentDescription("Choose up to eight actions. Where limits every action to those lamps.")
    @Parameter(title: "Where") var location: ActionScope?
    @Parameter(title: "Actions", size: [.systemMedium: .init(min: 0, max: 8)])
    var actions: [TileChoice]?
}

struct ActionsEntry: TimelineEntry {
    let date = Date()
    let location: ActionScope
    let choices: [TileChoice]
    let scenes: [LightScene]
    let failed: Bool
}

extension ActionsEntry {
    static func resolve(_ chosen: [TileChoice], scopeID: String, bulbs: [Bulb]) -> ActionsEntry {
        let scenes = (try? LightScene.read()) ?? []
        let location = ActionScope.list(bulbs).first { $0.id == scopeID }
            ?? ActionScope(id: scopeID, name: "Unavailable")
        let options = TileChoice.list(bulbs, scenes)
        let tiles = chosen.map { choice -> TileChoice in
            guard let tile = options.first(where: { $0.id == choice.id }),
                  bulbs.contains(where: { bulb in
                      bulb.belongs(to: scopeID) && bulb.belongs(to: tile.target)
                          && (tile.saved(in: scenes)?.lamps.contains { $0.id == bulb.id } ?? true)
                  }) else {
                return TileChoice(id: choice.id, name: "Unavailable", detail: "Edit widget", symbol: "questionmark")
            }
            return tile
        }
        return ActionsEntry(location: location, choices: tiles, scenes: scenes, failed: WidgetStatus.failed)
    }

}

private struct ActionsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ActionsEntry {
        let options = TileChoice.list([], [])
        let tiles = ["toggle", "recipe:24", "recipe:23", "recipe:22"].compactMap { id in
            options.first { $0.id == id }
        }
        return ActionsEntry(location: .all, choices: tiles, scenes: [], failed: false)
    }

    func snapshot(for configuration: ChooseActions, in context: Context) async -> ActionsEntry {
        let chosen = Array((configuration.actions ?? []).prefix(8))
        if context.isPreview && chosen.isEmpty { return placeholder(in: context) }
        return ActionsEntry.resolve(chosen, scopeID: configuration.location?.id ?? "all", bulbs: Bulb.loadAll())
    }

    func timeline(for configuration: ChooseActions, in context: Context) async -> Timeline<ActionsEntry> {
        let entry = await snapshot(for: configuration, in: context)
        Diagnostics.log("Actions widget loaded \(entry.choices.count) tiles")
        return Timeline(entries: [entry], policy: .never)
    }
}

private struct ActionBadge: View {
    let choice: TileChoice
    let scenes: [LightScene]
    var body: some View {
        ZStack {
            if let recipe = choice.recipe, recipe.id == 23 || GalleryRecipe.all.contains(where: { $0.id == recipe.id }) {
                Image("gallery\(recipe.id)").resizable().scaledToFill()
            } else if let recipe = choice.recipe {
                if recipe.id == 25 {
                    Color.white
                } else if recipe.id == 29 || recipe.id == 30 {
                    Color(red: 0.5, green: 0.83, blue: 0.9)
                    Image(systemName: recipe.id == 29 ? "bolt.circle.fill" : "scope")
                        .font(.system(size: 19)).foregroundStyle(.white)
                } else {
                    LinearGradient(colors: recipe.colors.indices.map { recipe.look(at: $0).color },
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            } else if let saved = choice.saved(in: scenes) {
                LinearGradient(colors: saved.lamps.map { $0.on ? ($0.tone?.color ?? .amber) : .gray },
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else if let preset = choice.color {
                preset.look.color
            } else {
                Color.black
                Image(systemName: choice.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .clipShape(Circle()).shadow(color: .black.opacity(0.5), radius: 3, y: 2)
    }
}

private struct ActionCell: View {
    let entry: ActionsEntry
    let choice: TileChoice
    let compact: Bool
    var body: some View {
        let label = choice.target == "all" ? entry.location.name : choice.detail
        Button(intent: RunTileIntent(choice, entry.location)) {
            HStack(spacing: 8) {
                ActionBadge(choice: choice, scenes: entry.scenes).frame(width: 32, height: 32)
                if !compact {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(choice.name).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(choice.symbol == "questionmark" ? "Edit widget" : label)
                            .font(.system(size: 13)).foregroundStyle(.white.opacity(0.57))
                    }
                    .lineLimit(1).minimumScaleFactor(0.72)
                }
            }
            .padding(.horizontal, compact ? 3 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .center : .leading)
            .background(LinearGradient(colors: [Color(white: 0.15), Color(white: 0.12)],
                                       startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: compact ? 18 : 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(choice.symbol == "questionmark")
        .accessibilityLabel("\(choice.name), \(label)")
    }
}

struct ActionGrid: View {
    let entry: ActionsEntry
    var body: some View {
        let count = entry.choices.count
        if count == 0 {
            Text("Edit to select your light actions").font(.subheadline).foregroundStyle(.white.opacity(0.8))
        } else {
            let columns = count <= 2 ? count : (count + 1) / 2
            VStack(spacing: 7) {
                ForEach(0..<(count <= 2 ? 1 : 2), id: \.self) { row in
                    HStack(spacing: 7) {
                        ForEach(0..<columns, id: \.self) { col in
                            let i = row * columns + col
                            if i < count {
                                ActionCell(entry: entry, choice: entry.choices[i], compact: count > 4)
                            } else { Color.clear }
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if entry.failed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                        .accessibilityLabel("Last command failed. Check Light Switch.")
                }
            }
        }
    }
}

struct ActionsSurface: View {
    let entry: ActionsEntry
    var body: some View {
        ActionGrid(entry: entry)
            .padding(7)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(white: 0.12), Color(white: 0.075)],
                               startPoint: .top, endPoint: .bottom)
            }
    }
}

struct ActionsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "LightSwitch.Actions", intent: ChooseActions.self, provider: ActionsProvider()) { entry in
            ActionsSurface(entry: entry)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("Actions")
        .description("Mix power, scenes and colors in up to eight buttons.")
        .supportedFamilies([.systemMedium])
    }
}
