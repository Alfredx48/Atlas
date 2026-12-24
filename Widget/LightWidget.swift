import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date = Date()
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry() }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Diagnostics.log("Widget timeline loaded")
        completion(Timeline(entries: [Entry()], policy: .never))
    }
}

@main
struct LightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LightSwitch", provider: Provider()) { _ in
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "lightbulb").font(.title).foregroundStyle(.orange)
                Text("Light Switch").font(.headline)
                Text("Build \(Diagnostics.build)").font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Light Switch")
        .description("Check the installed Light Switch build.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
