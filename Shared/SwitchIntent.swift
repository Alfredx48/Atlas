import AppIntents
import WidgetKit
import Foundation
#if !WIDGET_EXTENSION
import UIKit
#endif

struct SwitchIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch bulb"
    static var isDiscoverable: Bool { false }

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Bulb identifier") var identifier: String
    init() {}
    init(id: UUID) { identifier = id.uuidString }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        Diagnostics.log("Intent ran in widget extension. Bluetooth skipped.")
        WidgetStatus.update(failed: true)
        #else
        let state = UIApplication.shared.applicationState
        let mode = state == .background ? "background" : (state == .active ? "active" : "inactive")
        Diagnostics.log("Intent started in app, \(mode), pid \(ProcessInfo.processInfo.processIdentifier)")
        let confirmed = await HueController.shared.switchFromWidget(identifier)
        Diagnostics.log("Intent finished, confirmed=\(confirmed)")
        WidgetStatus.update(failed: !confirmed)
        #endif
        return .result()
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension SwitchIntent: ForegroundContinuableIntent {}
#endif

enum WidgetStatus {
    private static var marker: URL? { Diagnostics.directory?.appendingPathComponent("switch-failed") }
    static var failed: Bool {
        guard let marker else { return false }
        return FileManager.default.fileExists(atPath: marker.path)
    }

    static func update(failed: Bool) {
        if let marker {
            if failed { try? Data().write(to: marker, options: .atomic) }
            else { try? FileManager.default.removeItem(at: marker) }
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
    }
}
