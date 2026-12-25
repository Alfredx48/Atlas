import AppIntents
import Foundation

struct ActionScope: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Room or light"
    static var defaultQuery = ScopeQuery()
    let id: String
    let name: String
    static let all = Self(id: "all", name: "All lights")
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }

    static func list(_ bulbs: [Bulb]) -> [Self] {
        let rooms = Set(bulbs.compactMap(\.room)).sorted()
        return [.all] + rooms.map { Self(id: "room:" + $0, name: $0) }
            + bulbs.map { Self(id: "lamp:" + $0.id.uuidString, name: $0.label(in: bulbs)) }
    }
}

struct ScopeQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [ActionScope] { ActionScope.list(Bulb.loadAll()) }
    func entities(for identifiers: [String]) async throws -> [ActionScope] {
        let scopes = try await suggestedEntities()
        return identifiers.map { id in scopes.first { $0.id == id } ?? ActionScope(id: id, name: "Unavailable") }
    }
    func entities(matching string: String) async throws -> [ActionScope] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
    func defaultResult() async -> ActionScope? { .all }
}

struct TileChoice: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Light action"
    static var defaultQuery = TileQuery()
    let id: String
    let name: String
    let detail: String
    let symbol: String
    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(name)", subtitle: "\(detail)", image: .init(systemName: symbol))
    }
    static let recipes = GalleryRecipe.all + GalleryRecipe.actionExtras
    static func list(_ bulbs: [Bulb], _ scenes: [LightScene]) -> [Self] {
        var choices = [Self]()
        for location in ActionScope.list(bulbs) {
            let suffix = location.id == "all" ? "" : "|" + location.id
            let label = suffix.isEmpty ? "Selected location" : location.name
            choices.append(Self(id: "off" + suffix, name: "Off", detail: label, symbol: "circle"))
            choices.append(Self(id: "on" + suffix, name: "On", detail: label, symbol: "circle.fill"))
            choices.append(Self(id: "toggle" + suffix, name: "On/Off", detail: label, symbol: "circle.lefthalf.filled"))
        }
        choices += scenes.map { Self(id: "scene:" + $0.id.uuidString, name: $0.name, detail: "Saved scene", symbol: "sparkles") }
        choices += recipes.map { Self(id: "recipe:\($0.id)", name: $0.name, detail: "Preset", symbol: "photo") }
        choices += ColorPreset.choices.map { Self(id: "color:" + $0.id, name: $0.id, detail: "Color", symbol: "paintpalette") }
        return choices
    }
    var power: PowerAction? { PowerAction(rawValue: String(id.prefix { $0 != "|" })) }
    var target: String {
        guard power != nil, let split = id.firstIndex(of: "|") else { return "all" }
        return String(id[id.index(after: split)...])
    }
    var recipe: GalleryRecipe? { Self.recipes.first { "recipe:\($0.id)" == id } }
    var color: ColorPreset? { ColorPreset.choices.first { "color:" + $0.id == id } }
    func saved(in scenes: [LightScene]) -> LightScene? { scenes.first { "scene:" + $0.id.uuidString == id } }
}

struct TileQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [TileChoice] {
        TileChoice.list(Bulb.loadAll(), (try? LightScene.read()) ?? [])
    }
    func entities(for identifiers: [String]) async throws -> [TileChoice] {
        let choices = try await suggestedEntities()
        return identifiers.map { id in choices.first { $0.id == id } ??
            TileChoice(id: id, name: "Unavailable", detail: "Edit widget", symbol: "questionmark") }
    }
    func entities(matching string: String) async throws -> [TileChoice] {
        try await suggestedEntities().filter {
            $0.name.localizedCaseInsensitiveContains(string) || $0.detail.localizedCaseInsensitiveContains(string)
        }
    }
}

struct RunTileIntent: AppIntent {
    static var title: LocalizedStringResource = "Run light action"
    static var isDiscoverable: Bool { false }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    @Parameter(title: "Action") var actionID: String
    @Parameter(title: "Location") var scopeID: String
    init() {}
    init(_ action: TileChoice, _ location: ActionScope) {
        actionID = action.id
        scopeID = location.id
    }
    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        Diagnostics.log("Actions widget invoked in extension, Bluetooth unavailable")
        WidgetStatus.update(failed: true)
        #else
        let hue = HueController.shared
        guard !hue.busy else { throw SwitchFailure(errorDescription: "Lights are busy. Try again.") }
        let scenes = (try? LightScene.read()) ?? []
        guard let choice = TileChoice.list(hue.bulbs, scenes).first(where: { $0.id == actionID }) else {
            WidgetStatus.update(failed: true)
            throw SwitchFailure(errorDescription: "Action removed. Edit the widget.")
        }
        let bulbs = hue.bulbs.filter { $0.belongs(to: scopeID) && $0.belongs(to: choice.target) }
        let ids = Set(bulbs.map(\.id))
        Diagnostics.log("Actions widget intent for \(ids.count) lamp(s)")
        let confirmed: Bool
        if let power = choice.power {
            confirmed = await hue.run(power, scope: ids)
        } else if let scene = choice.saved(in: scenes) ?? choice.recipe?.scene(for: bulbs) {
            confirmed = await hue.run(.on, scene: scene, scope: ids)
        } else if let preset = choice.color {
            let looks = Dictionary(uniqueKeysWithValues: bulbs.map { ($0.id, preset.look) })
            confirmed = await hue.run(.on, looks: looks, scope: ids)
        } else {
            throw SwitchFailure(errorDescription: "Edit this widget to choose another action.")
        }
        if !confirmed {
            WidgetStatus.update(failed: true)
            throw SwitchFailure(errorDescription: hue.message)
        }
        #endif
        return .result()
    }
}

#if !WIDGET_EXTENSION
@available(*, deprecated)
extension RunTileIntent: ForegroundContinuableIntent {}
#endif
