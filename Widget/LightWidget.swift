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
    let title: String

    var body: some View {
        let active = bulbs.filter(\.isOn)
        let color = active.first?.glow ?? Color.secondary
        VStack(spacing: large ? 5 : 3) {
            if large {
                LampMark(color: color, lit: !active.isEmpty, size: 34)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                Text("\(active.count) of \(bulbs.count) on").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(title).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            HStack(spacing: 4) {
                Button(intent: TurnOnIntent(target)) {
                    Text("On").frame(maxWidth: .infinity, minHeight: large ? 36 : 30)
                        .background(Color.amber, in: Capsule()).foregroundStyle(Color.ink)
                }.accessibilityLabel("Turn on \(title)")
                Button(intent: TurnOffIntent(target)) {
                    Text("Off").frame(maxWidth: .infinity, minHeight: large ? 36 : 30)
                        .background(Color.gray.opacity(0.24), in: Capsule())
                }.accessibilityLabel("Turn off \(title)")
            }.font(large ? .subheadline.bold() : .caption.bold()).buttonStyle(.plain)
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
                let all = entry.target.id == "all"
                LightTile(target: all ? .all : LightTarget(first), bulbs: selected, large: true,
                          title: entry.failed ? "Check app" : (all ? "All lights" : first.label(in: bulbs)))
            } else { Text("Edit this widget to choose a saved bulb.") }
        } else {
            HStack(spacing: 10) {
                LightTile(target: .all, bulbs: bulbs, large: true, title: entry.failed ? "Check app" : "All lights")
                    .frame(width: 92)
                Divider()
                Grid(horizontalSpacing: 7, verticalSpacing: 6) {
                    ForEach(0..<(bulbs.count > 2 ? 2 : 1), id: \.self) { row in
                        GridRow {
                            ForEach(0..<min(bulbs.count, 2), id: \.self) { col in
                                let index = row * 2 + col
                                if index < bulbs.count {
                                    let bulb = bulbs[index]
                                    LightTile(target: LightTarget(bulb), bulbs: [bulb], large: false, title: bulb.label(in: bulbs))
                                } else { Color.clear }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct PresetProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(bulbs: [], target: .all, failed: false) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(bulbs: Bulb.loadAll(), target: .all, failed: WidgetStatus.failed))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        getSnapshot(in: context) { entry in completion(Timeline(entries: [entry], policy: .never)) }
    }
}

struct PresetPanel: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        let columns = family == .systemSmall ? 2 : 4
        VStack(spacing: 6) {
            Text(entry.failed ? "Check Light Switch" : "All lights").font(.caption.bold())
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { col in
                            let preset = ColorPreset.choices[row * columns + col]
                            Button(intent: ApplyPresetIntent(preset.id)) {
                                Text(preset.id).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .foregroundStyle(Color.ink)
                                    .background { RoundedRectangle(cornerRadius: 14).fill(.white).overlay(RoundedRectangle(cornerRadius: 14).fill(preset.look.color.opacity(0.65))) }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct ColorsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LightSwitch.Colors", provider: PresetProvider()) { entry in
            PresetPanel(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Light colors")
        .description("Turn on all lights with a color and brightness preset.")
        .supportedFamilies([.systemSmall, .systemMedium])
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
        ColorsWidget()
        ScenesWidget()
        ActionsWidget()
        AllLightsControl()
    }
}
