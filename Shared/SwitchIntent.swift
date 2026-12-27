import AppIntents
import WidgetKit
import Foundation
#if !WIDGET_EXTENSION
import UIKit
#endif

struct LightTarget: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Light"
    static var defaultQuery = LightQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    static let all = LightTarget(id: "all", name: "All lights")
    init(id: String, name: String) { self.id = id; self.name = name }
    init(_ bulb: Bulb) { self.init(id: bulb.id.uuidString, name: bulb.name) }
}

struct LightQuery: EntityQuery {
    func suggestedEntities() async throws -> [LightTarget] {
        [.all] + ActionCatalog.bulbs.map(LightTarget.init)
    }
    func entities(for identifiers: [String]) async throws -> [LightTarget] {
        let choices = try await suggestedEntities()
        return identifiers.map { id in
            choices.first { $0.id == id } ?? LightTarget(id: id, name: "Removed bulb")
        }
    }
    func defaultResult() async -> LightTarget? { .all }
}

struct SwitchFailure: LocalizedError {
    let errorDescription: String?
}

@MainActor
private func applyPower(_ action: PowerAction, target: LightTarget?) async throws {
    let id = target?.id ?? "all"
    #if WIDGET_EXTENSION
    Diagnostics.log("Intent ran in widget extension. Bluetooth skipped.")
    WidgetStatus.update(failed: true)
    throw SwitchFailure(errorDescription: "Open Glowharp and try again.")
    #else
    let state = UIApplication.shared.applicationState
    let mode = state == .background ? "background" : (state == .active ? "active" : "inactive")
    Diagnostics.log("Intent started in app, \(mode), \(action.rawValue) \(id.suffix(4))")
    let hue = try await HueController.forAction(refresh: action == .toggle) { bulbs in
        Set(bulbs.filter { id == "all" || $0.id.uuidString == id }.map(\.id))
    }
    guard !hue.busy else { throw SwitchFailure(errorDescription: "Another light operation is in progress.") }
    let confirmed = await hue.run(action, id: id)
    Diagnostics.log("Intent finished, confirmed=\(confirmed)")
    if !confirmed { throw SwitchFailure(errorDescription: hue.message) }
    #endif
}

struct TurnOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn On"
    static var description = IntentDescription("Turn On one saved bulb or all lights. Leave Light empty for all.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Light") var light: LightTarget?
    init() {}
    init(_ target: LightTarget) { light = target }
    @MainActor
    func perform() async throws -> some IntentResult {
        try await applyPower(.on, target: light)
        return .result()
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension TurnOnIntent: ForegroundContinuableIntent {}
#endif

struct TurnOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Off"
    static var description = IntentDescription("Turn Off one saved bulb or all lights. Leave Light empty for all.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Light") var light: LightTarget?
    init() {}
    init(_ target: LightTarget) { light = target }
    @MainActor
    func perform() async throws -> some IntentResult {
        try await applyPower(.off, target: light)
        return .result()
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension TurnOffIntent: ForegroundContinuableIntent {}
#endif

struct SwitchIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle"
    static var description = IntentDescription("Toggle one light or leave Light empty to turn all off if any are on, otherwise all on.")
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Light") var light: LightTarget?
    init() {}
    init(_ target: LightTarget) { light = target }
    @MainActor
    func perform() async throws -> some IntentResult {
        try await applyPower(.toggle, target: light)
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

struct ApplyPresetIntent: AppIntent {
    static var title: LocalizedStringResource = "Apply color preset"
    static var isDiscoverable: Bool { false }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Preset") var preset: String
    init() {}
    init(_ name: String) { preset = name }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        Diagnostics.log("Color intent reached extension")
        WidgetStatus.update(failed: true)
        return .result()
        #else
        let hue = try await HueController.forAction()
        guard let choice = ColorPreset.choices.first(where: { $0.id == preset }), !hue.busy else {
            throw SwitchFailure(errorDescription: "Preset unavailable or lights busy.")
        }
        Diagnostics.log("Intent applying preset \(preset)")
        let settings = Dictionary(uniqueKeysWithValues: hue.bulbs.map { ($0.id, choice.look) })
        guard await hue.run(.on, looks: settings) else { throw SwitchFailure(errorDescription: hue.message) }
        return .result()
        #endif
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension ApplyPresetIntent: ForegroundContinuableIntent {}
#endif

struct SceneChoice: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Lighting scene"
    static var defaultQuery = SceneQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    init(pc name: String) { id = "pc:" + name; self.name = name + " (PC)" }
    init(_ scene: LightScene) { id = scene.id.uuidString; name = scene.name }
}

struct SceneQuery: EntityQuery {
    func suggestedEntities() async throws -> [SceneChoice] {
        let bulbs = ActionCatalog.bulbs
        let saved = try LightScene.read().filter { $0.available(on: bulbs) }.map { SceneChoice($0) }
        return saved + (ActionCatalog.remote?.pcScenes ?? []).map { SceneChoice(pc: $0) }
    }
    func entities(for identifiers: [String]) async throws -> [SceneChoice] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
}

struct RecallSceneIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Scene"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Scene") var scene: SceneChoice
    init() {}
    init(_ value: LightScene) { scene = SceneChoice(value) }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        Diagnostics.log("Scene intent reached widget extension")
        WidgetStatus.update(failed: true)
        return .result()
        #else
        let hue = try await HueController.forAction(pcOnly: scene.id.hasPrefix("pc:"))
        if scene.id.hasPrefix("pc:") {
            guard hue.throughPC, await hue.applySavedPC(String(scene.id.dropFirst(3))) else {
                throw SwitchFailure(errorDescription: "Windows could not confirm this scene.")
            }
            return .result()
        }
        guard !hue.busy, let saved = try LightScene.read().first(where: { $0.id.uuidString == scene.id }),
              saved.available(on: hue.bulbs) else {
            throw SwitchFailure(errorDescription: "Lights busy or scene unavailable.")
        }
        Diagnostics.log("Intent recalling scene \(saved.id.uuidString.suffix(4))")
        guard await hue.run(.on, scene: saved) else { throw SwitchFailure(errorDescription: hue.message) }
        return .result()
        #endif
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension RecallSceneIntent: ForegroundContinuableIntent {}
#endif
