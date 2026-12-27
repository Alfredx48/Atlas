import Foundation

struct AssistantQuery: Encodable {
    let mode, prompt: String
    let targets: [String]
}

struct AssistantProposal: Decodable {
    let title: String
    let changes: [String: DesktopRequest.Change]

    // Keep unmatched previews entirely in the PC's address space. Never infer
    // a Bluetooth identity from a name or split one gesture across routes.
    func review(targets: [String], bulbs: [Bulb], links: LampLinks,
                desktop: [DesktopState.Lamp]) throws -> (plan: LightScene, viaPC: Bool) {
        let ids = desktop.map(\.id)
        guard Set(ids).count == ids.count, targets.allSatisfy(ids.contains) else { throw LinkError.response }
        if changes.keys.allSatisfy({ key in bulbs.contains { $0.id == links.identity(key) } }) {
            return (try scene(targets: targets, bulbs: bulbs, links: links), false)
        }
        let pcBulbs = try desktop.map { light -> Bulb in
            guard let id = LampLinks.standalone(light.id) else { throw LinkError.response }
            return Bulb(id: id, name: light.name, isOn: light.on == true, confirmed: Date())
        }
        return (try scene(targets: targets, bulbs: pcBulbs, links: LampLinks()), true)
    }

    // Resolve every change against the original selection. Reject the whole
    // preview if any target disappeared or any setting cannot be represented.
    func scene(targets: [String], bulbs: [Bulb], links: LampLinks) throws -> LightScene {
        guard !changes.isEmpty, changes.keys.allSatisfy(targets.contains),
              Set(targets).count == targets.count, !title.isEmpty, title.count <= 64 else { throw LinkError.response }
        var lamps: [SceneLamp] = []
        for key in targets {
            guard let change = changes[key] else { continue }
            guard let id = links.identity(key), let bulb = bulbs.first(where: { $0.id == id }),
                  !lamps.contains(where: { $0.id == id }),
                  change.power || (change.level == nil && change.tone == nil) else { throw LinkError.response }
            var lamp = SceneLamp(bulb)
            lamp.on = change.power
            lamp.brightness = nil
            lamp.tone = nil
            if let level = change.level {
                guard (1...100).contains(level) else { throw LinkError.response }
                lamp.brightness = Double(level)
            }
            if let tone = change.tone {
                guard let look = HueStatus.capture(level: 254, tone: tone) else { throw LinkError.response }
                lamp.tone = look
            }
            lamps.append(lamp)
        }
        return LightScene(name: title, lamps: lamps)
    }
}
