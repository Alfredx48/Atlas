import SwiftUI
import WidgetKit
import AppIntents

struct Entry: TimelineEntry {
    let date = Date()
    let bulb: Bulb?
    let failed: Bool
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(bulb: nil, failed: false) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(bulb: Bulb.load(), failed: WidgetStatus.failed))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(bulb: Bulb.load(), failed: WidgetStatus.failed)
        Diagnostics.log("Widget timeline loaded, saved bulb=\(entry.bulb != nil), failed=\(entry.failed)")
        completion(Timeline(entries: [entry], policy: .never))
    }
}

@main
struct LightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LightSwitch", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 8) {
                if let bulb = entry.bulb {
                    Label(bulb.name, systemImage: bulb.isOn ? "lightbulb.fill" : "lightbulb")
                        .font(.headline).lineLimit(1).foregroundStyle(bulb.isOn ? Color.orange : .primary)
                    if entry.failed {
                        Text("Unconfirmed · Open app").font(.caption)
                    } else {
                        Text(bulb.isOn ? "Last confirmed on" : "Last confirmed off")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(intent: SwitchIntent(id: bulb.id)) {
                        Label("Toggle", systemImage: "power").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(.indigo)
                } else {
                    Label("Light Switch", systemImage: "lightbulb").font(.headline)
                    Text("Open the app to add a bulb.").font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Light Switch")
        .description("Toggle your saved bulb and see its last confirmed state.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
