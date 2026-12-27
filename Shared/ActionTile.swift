import AppIntents
import Foundation
import SwiftUI
import ImageIO
import WidgetKit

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
    func suggestedEntities() async throws -> [ActionScope] { ActionScope.list(ActionCatalog.bulbs) }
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
    var swatches: [UInt32] = []
    var displayRepresentation: DisplayRepresentation {
        let image = swatchPNG.map { DisplayRepresentation.Image(data: $0, isTemplate: false) }
            ?? .init(systemName: symbol)
        return .init(title: "\(name)", subtitle: "\(detail)", image: image)
    }
    static let recipes = GalleryRecipe.all + GalleryRecipe.actionExtras + GalleryRecipe.additions
    static let toggle = Self(id: "toggle", name: "On/Off", detail: "Selected location", symbol: "circle.lefthalf.filled")
    static func list(_ bulbs: [Bulb], _ scenes: [LightScene]) -> [Self] {
        // Keep the primary switch and scenes ahead of repeated room and lamp controls.
        var choices = [toggle]
        choices += scenes.filter { $0.available(on: bulbs) }.map { scene in
            Self(id: "scene:" + scene.id.uuidString, name: scene.name, detail: "Saved scene", symbol: "sparkles",
                 swatches: scene.lamps.prefix(8).map { $0.on ? ($0.tone?.swatchRGB ?? 0xffc264) : 0x494953 })
        }
        if !bulbs.isEmpty {
            choices += (ActionCatalog.remote?.pcScenes ?? []).map {
                Self(id: "pc:" + $0, name: $0, detail: "Windows scene", symbol: "desktopcomputer")
            }
        }
        choices += recipes.map { Self(id: "recipe:\($0.id)", name: $0.name, detail: "Preset", symbol: "photo") }
        choices += ColorPreset.choices.map { Self(id: "color:" + $0.id, name: $0.id, detail: "Color", symbol: "paintpalette") }
        for location in ActionScope.list(bulbs) {
            let suffix = location.id == "all" ? "" : "|" + location.id
            let label = suffix.isEmpty ? "Selected location" : location.name
            choices.append(Self(id: "off" + suffix, name: "Off", detail: label, symbol: "circle"))
            choices.append(Self(id: "on" + suffix, name: "On", detail: label, symbol: "circle.fill"))
            if !suffix.isEmpty {
                choices.append(Self(id: "toggle" + suffix, name: "On/Off", detail: label, symbol: "circle.lefthalf.filled"))
            }
        }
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
    private func load() -> [TileChoice] {
        let scenes = (try? LightScene.read()) ?? []
        return TileChoice.list(ActionCatalog.bulbs, scenes)
    }

    func suggestedEntities() async throws -> [TileChoice] {
        load()
    }

    func entities(for identifiers: [String]) async throws -> [TileChoice] {
        let choices = load()
        return identifiers.map { id in choices.first { $0.id == id } ??
                TileChoice(id: id, name: "Unavailable", detail: "Edit widget", symbol: "questionmark") }
    }

    func entities(matching string: String) async throws -> [TileChoice] {
        load().filter {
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
    @Parameter(title: "Size") var size: Int?
    init() {}
    init(brightness: Int, location: ActionScope) {
        actionID = "level:" + String(brightness)
        scopeID = location.id
        size = nil
    }
    init(_ action: TileChoice, _ location: ActionScope, size: LayoutSize? = nil) {
        actionID = action.id
        scopeID = location.id
        self.size = size?.rawValue
    }
    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        if let size, let layout = LayoutSize(rawValue: size), layout.requiresPro, !ProAccess.isPro {
            Diagnostics.log("Actions widget requires Pro for size \(layout.rawValue)")
            WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
            return .result()
        }
        Diagnostics.log("Actions widget invoked in extension, Bluetooth unavailable")
        WidgetStatus.update(failed: true)
        #else
        if let size, let layout = LayoutSize(rawValue: size), layout.requiresPro {
            await ProStore.shared.refresh()
            guard ProStore.shared.isPro else {
                Diagnostics.log("Actions widget requires Pro for size \(layout.rawValue)")
                WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
                throw SwitchFailure(errorDescription: "This custom layout requires Pro. Use the free On and Off buttons instead.")
            }
        }
        let parts = actionID.split(separator: "|", maxSplits: 1)
        let target = parts.count == 2 ? String(parts[1]) : "all"
        let hue = try await HueController.forAction(refresh: actionID == "toggle" || actionID.hasPrefix("toggle|"),
                                                    pcOnly: actionID.hasPrefix("pc:")) { bulbs in
            Set(bulbs.filter { $0.belongs(to: scopeID) && $0.belongs(to: target) }.map(\.id))
        }
        guard !hue.busy else { throw SwitchFailure(errorDescription: "Lights are busy. Try again.") }
        if actionID.hasPrefix("level:") {
            let settings = BrightnessAction.settings(actionID, scope: scopeID, bulbs: hue.bulbs)
            guard !settings.isEmpty else {
                throw SwitchFailure(errorDescription: "Check the brightness and location in Control Center.")
            }
            guard await hue.run(.on, looks: settings, changes: .level, scope: Set(settings.keys)) else {
                throw SwitchFailure(errorDescription: hue.message)
            }
            return .result()
        }
        let scenes = (try? LightScene.read()) ?? []
        guard let choice = TileChoice.list(hue.bulbs, scenes).first(where: { $0.id == actionID }) else {
            WidgetStatus.update(failed: true)
            throw SwitchFailure(errorDescription: "Action removed. Edit the widget.")
        }
        let bulbs = hue.bulbs.filter { $0.belongs(to: scopeID) && $0.belongs(to: choice.target) }
        let ids = Set(bulbs.map(\.id))
        Diagnostics.log("Actions widget intent for \(ids.count) lamp(s)")
        let confirmed: Bool
        guard !ids.isEmpty else { throw SwitchFailure(errorDescription: "No matching lights. Check the widget location.") }
        if choice.id.hasPrefix("pc:") {
            guard hue.throughPC, scopeID == "all" || ids.count == 1 else {
                throw SwitchFailure(errorDescription: "Windows scenes support all lights or one lamp. Choose another location.")
            }
            confirmed = await hue.applySavedPC(String(choice.id.dropFirst(3)), to: scopeID == "all" ? nil : ids.first)
        } else if let power = choice.power {
            confirmed = await hue.run(power, scope: ids)
        } else if let scene = choice.saved(in: scenes) ?? choice.recipe?.scene(for: bulbs) {
            confirmed = await hue.run(.on, scene: scene, sceneKey: choice.recipe.map { "preset-\($0.id)" }, scope: ids)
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

struct ActionBadge: View {
    let choice: TileChoice
    let scenes: [LightScene]
    var body: some View {
        ZStack {
            if let recipe = choice.recipe, recipe.id == 23 || GalleryRecipe.all.contains(where: { $0.id == recipe.id }) {
                Image("gallery\(recipe.id)").resizable().scaledToFill()
            } else if let recipe = choice.recipe {
                if recipe.id == 25 {
                    Color.white
                } else if recipe.id == 29 || recipe.id == 30 {
                    Color(red: 0.5, green: 0.83, blue: 0.9)
                    Image(systemName: recipe.id == 29 ? "bolt.circle.fill" : "scope")
                        .font(.system(size: 19)).foregroundStyle(.white)
                } else {
                    LinearGradient(colors: recipe.colors.indices.map { recipe.look(at: $0).color },
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            } else if let saved = choice.saved(in: scenes) {
                LinearGradient(colors: saved.lamps.map { $0.on ? ($0.tone?.color ?? .amber) : .gray },
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else if let preset = choice.color {
                preset.look.color
            } else {
                Color.black
                Image(systemName: choice.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(Circle())
    }
}

private extension LightLook {
    var swatchRGB: UInt32 {
        func byte(_ value: Double) -> UInt32 { UInt32(max(0, min(255, value * 255))) }
        if white {
            let t = (kelvin - 2000) / 4500
            return byte(1 - 0.30*t) << 16 | byte(0.64 + 0.23*t) << 8 | byte(0.26 + 0.74*t)
        }
        func channel(_ n: Double) -> UInt32 {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return byte(1 - saturation * max(0, min(k, 4 - k, 1)))
        }
        return channel(5) << 16 | channel(3) << 8 | channel(1)
    }
}

extension TileChoice {
    // App Intents may resolve rows outside a SwiftUI view hierarchy. Draw a tiny
    // transparent PNG without creating views, decoding photos or hopping queues.
    var swatchPNG: Data? {
        let palette: [UInt32]
        if let recipe { palette = recipe.colors }
        else if let color { palette = [color.look.swatchRGB] }
        else { palette = swatches }
        guard let first = palette.first else { return nil }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.addEllipse(in: CGRect(x: 1, y: 1, width: 46, height: 46))
        ctx.clip()
        let colors = (palette.count == 1 ? [first, first] : palette).map { rgb in
            CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return nil }
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 8, y: 40), end: CGPoint(x: 40, y: 8),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let data = NSMutableData()
        guard let image = ctx.makeImage(),
              let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }
}

enum LayoutSize: Int, CaseIterable {
    case small = 4, medium = 8, large = 16

    var requiresPro: Bool { self != .small }

    var defaults: [String] {
        Array(["toggle", "recipe:24", "recipe:23", "recipe:22", "recipe:26", "recipe:25",
               "recipe:29", "recipe:30"].prefix(rawValue))
    }

    private var file: URL? { Diagnostics.directory?.appendingPathComponent("layout-\(rawValue).json") }

    func read() -> [String] {
        guard let file, let data = try? Data(contentsOf: file),
              let ids = try? JSONDecoder().decode([String].self, from: data), !ids.isEmpty else { return defaults }
        return Array(ids.prefix(rawValue))
    }

    func save(_ ids: [String]) throws {
        guard let file, (1...rawValue).contains(ids.count) else { throw CocoaError(.fileWriteUnknown) }
        try JSONEncoder().encode(ids).write(to: file, options: .atomic)
    }
}
