import SwiftUI
import WidgetKit
import AppIntents

struct AllLightsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "LightSwitch.All") {
            ControlWidgetButton(action: SwitchIntent()) {
                Label("Toggle All", systemImage: "lightbulb.2.fill")
            }
        }
        .displayName("Toggle All Lights")
        .description("Turn all lights off if any are on, or turn them all on.")
    }
}

struct LightActionConfiguration: ControlConfigurationIntent {
    static var title: LocalizedStringResource = "Light Action"
    @Parameter(title: "Action") var action: TileChoice?
    @Parameter(title: "Where") var location: ActionScope?
}

struct LightActionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "LightSwitch.Action", intent: LightActionConfiguration.self) { config in
            let action = config.action ?? .toggle
            let location = config.location ?? .all
            let target = action.target == "all" ? location.name : action.detail
            ControlWidgetButton(action: RunTileIntent(action, location)) {
                Label("\(action.name) · \(target)", systemImage: action.symbol)
            }
        }
        .displayName("Light Action")
        .description("Choose a scene, color or power action for a room, lamp or all lights.")
    }
}

struct LightBrightnessConfiguration: ControlConfigurationIntent {
    static var title: LocalizedStringResource = "Set Brightness"
    @Parameter(title: "Brightness (%)", default: 50, inclusiveRange: (1, 100)) var percent: Int
    @Parameter(title: "Where") var location: ActionScope?
}

struct LightBrightnessControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "LightSwitch.Brightness", intent: LightBrightnessConfiguration.self) { config in
            let location = config.location ?? .all
            let level = config.percent
            ControlWidgetButton(action: RunTileIntent(brightness: level, location: location)) {
                Label("\(level)% · \(location.name)", systemImage: level < 50 ? "sun.min.fill" : "sun.max.fill")
            }
        }
        .displayName("Set Brightness")
        .description("Turn lights on at a chosen brightness and keep their colors.")
    }
}

struct RewardedAdControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Atlas.RewardedAd") {
            ControlWidgetButton(action: StartRewardedAd()) {
                Label("Rewarded Ads · 2 min", systemImage: "play.circle")
            }
        }
        .displayName("Rewarded Ads")
        .description("Allow selected ad domains for the paired phone for two minutes. Pair in Atlas → Network first.")
    }
}

@main
struct LightWidgets: WidgetBundle {
    var body: some Widget {
        ActionsWidget()
        AllLightsControl()
        LightBrightnessControl()
        LightActionControl()
        RewardedAdControl()
    }
}
