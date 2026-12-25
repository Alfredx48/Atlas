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

@main
struct LightWidgets: WidgetBundle {
    var body: some Widget {
        ActionsWidget()
        AllLightsControl()
    }
}
