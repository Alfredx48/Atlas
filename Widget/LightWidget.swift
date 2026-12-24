import SwiftUI
import WidgetKit
import AppIntents

struct ChooseLight: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Small widget light"
    static var description = IntentDescription("Choose a bulb for the small widget. Medium always shows All and up to four bulbs.")
    @Parameter(title: "Light") var light: LightTarget?
}

struct Entry: TimelineEntry {
    let date = Date()
    let bulbs: [Bulb]
    let target: LightTarget
    let failed: Bool
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(bulbs: [], target: .all, failed: false)
    }
    func snapshot(for configuration: ChooseLight, in context: Context) async -> Entry {
        Entry(bulbs: Bulb.loadAll(), target: configuration.light ?? .all, failed: WidgetStatus.failed)
    }
    func timeline(for configuration: ChooseLight, in context: Context) async -> Timeline<Entry> {
        let entry = await snapshot(for: configuration, in: context)
        Diagnostics.log("Widget timeline loaded, \(entry.bulbs.count) lights, failed=\(entry.failed)")
        return Timeline(entries: [entry], policy: .never)
    }
}

struct LightTile: View {
    let target: LightTarget
    let bulbs: [Bulb]
    let large: Bool

    var body: some View {
        let on = bulbs.filter(\.isOn).count
        VStack(spacing: large ? 10 : 2) {
            HStack(spacing: 3) {
                Image(systemName: on == 0 ? "lightbulb" : "lightbulb.fill")
                    .foregroundStyle(on == 0 ? Color.secondary : .orange)
                Text(target.id == "all" ? "All" : target.name).lineLimit(1)
            }.font(large ? .headline : .caption.bold())
            if large {
                Text("Last confirmed").font(.caption2).foregroundStyle(.secondary)
                Text(bulbs.count == 1 ? (on == 1 ? "On" : "Off") : "\(on) of \(bulbs.count) on")
                    .font(.subheadline.bold())
            }
            HStack(spacing: 3) {
                Button(intent: TurnOnIntent(target)) { Text("On").frame(maxWidth: .infinity) }.tint(.orange)
                Button(intent: TurnOffIntent(target)) { Text("Off").frame(maxWidth: .infinity) }.tint(.indigo)
            }
            .font(large ? .callout.bold() : .caption2.bold())
            .buttonStyle(.borderedProminent).controlSize(large ? .regular : .mini)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Panel: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        let bulbs = entry.bulbs
        let selected = bulbs.filter { entry.target.id == "all" || $0.id.uuidString == entry.target.id }
        if bulbs.isEmpty {
            Text("Open Light Switch to add a bulb.")
        } else if family == .systemSmall {
            if let first = selected.first {
                VStack(spacing: 1) {
                    LightTile(target: entry.target.id == "all" ? .all : LightTarget(first), bulbs: selected, large: true)
                    if entry.failed { Text("Check app").font(.caption2) }
                }
            } else { Text("Edit this widget to choose a saved bulb.") }
        } else {
            let targets = [LightTarget.all] + bulbs.prefix(4).map(LightTarget.init)
            Grid(horizontalSpacing: 8, verticalSpacing: 5) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let index = 3 * row + column
                            if index < targets.count {
                                let target = targets[index]
                                LightTile(target: target, bulbs: bulbs.filter { target.id == "all" || $0.id.uuidString == target.id }, large: false)
                            } else if index == 5 {
                                Text(entry.failed ? "Check app" : "Light Switch").font(.caption2).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                            } else { Color.clear }
                        }
                    }
                }
            }
        }
    }
}

struct LightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "LightSwitch", intent: ChooseLight.self, provider: Provider()) { entry in
            Panel(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Light Switch")
        .description("Control all lights or choose a bulb for the small widget.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AllLightsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "LightSwitch.All") {
            ControlWidgetButton(action: SwitchIntent()) {
                Label("Toggle All", systemImage: "lightbulb.2.fill")
            }
        }
        .displayName("Toggle All Lights")
        .description("Switch each saved bulb to its opposite state.")
    }
}

@main
struct LightWidgets: WidgetBundle {
    var body: some Widget {
        LightWidget()
        AllLightsControl()
    }
}
