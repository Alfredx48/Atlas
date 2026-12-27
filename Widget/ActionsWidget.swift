import AppIntents
import SwiftUI
import WidgetKit

extension WidgetPreset: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Widget preset"
    static var caseDisplayRepresentations: [WidgetPreset: DisplayRepresentation] = [
        .custom: "Custom",
        .everyday: "Everyday",
        .morning: "Morning Light",
        .focus: "Focus",
        .garden: "Secret Garden",
        .coast: "Ocean Air",
        .sunset: "Golden Hour",
        .dinner: "Dinner Party",
        .cinema: "Movie Night",
        .arcade: "Neon Arcade",
        .sleep: "Wind Down",
    ]
}

struct ChooseLight: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Control your lights"
    static var description = IntentDescription("Presets start with On/Off and replace Actions until you choose Custom. Medium and large presets require Pro.")
    // Keep the original small widget target when upgrading.
    @Parameter(title: "Light") var light: LightTarget?
    @Parameter(title: "Where") var location: ActionScope?
    @Parameter(title: "Preset") var preset: WidgetPreset?
    @Parameter(title: "Actions", size: [
        .systemSmall: .init(min: 0, max: 4),
        .systemMedium: .init(min: 0, max: 8),
        .systemLarge: .init(min: 0, max: 16)
    ])
    var actions: [TileChoice]?
    static var parameterSummary: some ParameterSummary {
        Summary {
            \.$location
            \.$preset
            \.$actions
        }
    }
}

private extension WidgetFamily {
    var layoutSize: LayoutSize {
        switch self {
        case .systemSmall: return .small
        case .systemLarge: return .large
        default: return .medium
        }
    }
}

struct ActionsEntry: TimelineEntry {
    let date = Date()
    let location: ActionScope
    let choices: [TileChoice]
    let scenes: [LightScene]
    let failed: Bool
    let isPro: Bool
    let isPreview: Bool
}

extension ActionsEntry {
    static func resolve(_ chosen: [TileChoice], scopeID: String, bulbs: [Bulb],
                        isPro: Bool, isPreview: Bool) -> ActionsEntry {
        let scenes = (try? LightScene.read()) ?? []
        let location = ActionScope.list(bulbs).first { $0.id == scopeID }
            ?? ActionScope(id: scopeID, name: "Unavailable")
        let options = TileChoice.list(bulbs, scenes)
        let tiles = chosen.map { choice -> TileChoice in
            guard let tile = options.first(where: { $0.id == choice.id }),
                  !(tile.id.hasPrefix("pc:") && scopeID.hasPrefix("room:") &&
                    bulbs.filter { $0.belongs(to: scopeID) }.count != 1),
                  bulbs.contains(where: { bulb in
                      bulb.belongs(to: scopeID) && bulb.belongs(to: tile.target)
                          && (tile.saved(in: scenes)?.lamps.contains { $0.id == bulb.id } ?? true)
                  }) else {
                return TileChoice(id: choice.id, name: "Unavailable", detail: "Edit widget", symbol: "questionmark")
            }
            return tile
        }
        return ActionsEntry(location: location, choices: tiles, scenes: scenes,
                            failed: isPreview ? false : WidgetStatus.failed,
                            isPro: isPro, isPreview: isPreview)
    }

}

private struct ActionsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ActionsEntry {
        let options = TileChoice.list([], [])
        let tiles = context.family.layoutSize.defaults.compactMap { id in
            options.first { $0.id == id }
        }
        return ActionsEntry(location: .all, choices: tiles, scenes: [], failed: false,
                            isPro: ProAccess.isPro, isPreview: true)
    }

    func snapshot(for configuration: ChooseLight, in context: Context) async -> ActionsEntry {
        let size = context.family.layoutSize
        let isPro = ProAccess.isPro
        let bulbs = ActionCatalog.bulbs
        var scope = configuration.location?.id ?? "all"
        if size == .small, configuration.location == nil, let old = configuration.light, old.id != "all" {
            scope = "lamp:" + old.id
        }
        if size.requiresPro && !isPro {
            let power = TileChoice.list([], []).filter { $0.id == "on" || $0.id == "off" }
            if context.isPreview {
                return ActionsEntry(location: .all, choices: power, scenes: [], failed: false,
                                    isPro: false, isPreview: true)
            }
            return ActionsEntry.resolve(power, scopeID: scope, bulbs: bulbs,
                                        isPro: false, isPreview: false)
        }
        var chosen = Array((configuration.actions ?? []).prefix(size.rawValue))
        let presetIDs = configuration.preset?.actions(capacity: size.rawValue)
        if presetIDs != nil || chosen.isEmpty {
            if presetIDs == nil && context.isPreview { return placeholder(in: context) }
            let options = TileChoice.list(bulbs, (try? LightScene.read()) ?? [])
            chosen = (presetIDs ?? size.read()).map { id in
                options.first { $0.id == id } ?? TileChoice(id: id, name: "Unavailable", detail: "Edit layout", symbol: "questionmark")
            }
        }
        return ActionsEntry.resolve(chosen, scopeID: scope, bulbs: bulbs,
                                    isPro: isPro, isPreview: context.isPreview)
    }

    func timeline(for configuration: ChooseLight, in context: Context) async -> Timeline<ActionsEntry> {
        let entry = await snapshot(for: configuration, in: context)
        Diagnostics.log("Actions widget loaded \(entry.choices.count) tiles")
        return Timeline(entries: [entry], policy: .never)
    }
}

private struct ActionCell: View {
    let entry: ActionsEntry
    let choice: TileChoice
    let compact: Bool
    var size: LayoutSize? = nil
    var body: some View {
        let label = choice.target == "all" ? entry.location.name : choice.detail
        Button(intent: RunTileIntent(choice, entry.location, size: size)) {
            HStack(spacing: 8) {
                ActionBadge(choice: choice, scenes: entry.scenes)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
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
    @Environment(\.widgetFamily) private var family
    let entry: ActionsEntry
    var body: some View {
        let count = entry.choices.count
        if count == 0 {
            Text("Edit to select your light actions").font(.subheadline).foregroundStyle(.white.opacity(0.8))
        } else {
            let compact = count > family.layoutSize.rawValue / 2
            let columns = family == .systemSmall ? (compact ? 2 : 1) :
                (compact ? (count <= 6 ? 3 : 4) : min(count, 2))
            let rows = (count + columns - 1) / columns
            VStack(spacing: 7) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 7) {
                        ForEach(0..<columns, id: \.self) { col in
                            let i = row * columns + col
                            if i < count {
                                ActionCell(entry: entry, choice: entry.choices[i], compact: compact, size: entry.isPro ? family.layoutSize : nil)
                            } else { Color.clear }
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if entry.failed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                        .accessibilityLabel("Last command failed. Check Glowharp.")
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
        AppIntentConfiguration(kind: "LightSwitch", intent: ChooseLight.self, provider: ActionsProvider()) { entry in
            ActionsSurface(entry: entry)
        }
        .contentMarginsDisabled()
        .configurationDisplayName("Glowharp")
        .description("Choose a room or light. Customize the small grid in Glowharp. Larger custom grids require Pro.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
