import SwiftUI
import WidgetKit
import AppIntents

private struct SceneEntry: TimelineEntry {
    let date = Date()
    let choices: [LightScene]
    let failed: Bool
}

private struct SceneProvider: TimelineProvider {
    func placeholder(in context: Context) -> SceneEntry { SceneEntry(choices: [], failed: false) }
    func getSnapshot(in context: Context, completion: @escaping (SceneEntry) -> Void) {
        let favorites = (try? LightScene.read())?.filter(\.favorite) ?? []
        completion(SceneEntry(choices: favorites, failed: WidgetStatus.failed))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SceneEntry>) -> Void) {
        getSnapshot(in: context) { entry in completion(Timeline(entries: [entry], policy: .never)) }
    }
}

private struct ScenePanel: View {
    let entry: SceneEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        let limit = family == .systemSmall ? 4 : (family == .systemMedium ? 8 : 16)
        let items = Array(entry.choices.prefix(limit))
        let columns = min(items.count, family == .systemSmall ? 2 : (items.count <= 4 ? 2 : 4))
        if items.isEmpty {
            Label("Create a favorite scene in Light Switch", systemImage: "sparkles").font(.caption)
        } else {
            VStack(spacing: 5) {
                Text(entry.failed ? "Check Light Switch" : "Scenes").font(.caption.bold())
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(0..<((items.count + columns - 1) / columns), id: \.self) { row in
                        GridRow {
                            ForEach(0..<columns, id: \.self) { col in
                                let index = row * columns + col
                                if index < items.count {
                                    Button(intent: RecallSceneIntent(items[index])) {
                                        SceneSwatch(scene: items[index])
                                    }.buttonStyle(.plain)
                                } else { Color.clear }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ScenesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LightSwitch.Scenes", provider: SceneProvider()) { entry in
            ScenePanel(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Scenes")
        .description("Recall favorite lighting scenes with one tap.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
