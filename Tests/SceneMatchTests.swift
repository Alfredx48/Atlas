import Foundation

func testSceneMatch() {
    let a = UUID(), b = UUID()
    let first = "000000001234ABCD", second = "000000009876CDEF"
    var links = LampLinks(lastPC: [first, second])
    precondition(links.identity(first) != nil && links.identity(first) != links.identity(second))
    precondition(links.identity("bad") == nil && !links.complete(for: []))
    links.link(first, to: a)
    precondition(!links.complete(for: [a, b]))
    links.link(second, to: a)
    precondition(links.links[first] == nil)
    links.link(first, to: b)
    precondition(links.complete(for: [a, b]) && !links.complete(for: [a]))
    links.link(second, to: nil)
    precondition(!links.complete(for: [a, b]))
    let connected: Set<Int> = [1, 2]
    precondition(!RouteChoice.ready([], connected: connected.contains))
    precondition(RouteChoice.ready([1], connected: connected.contains))
    precondition(RouteChoice.ready([1, 2], connected: connected.contains))
    precondition(!RouteChoice.ready([1, 2, 3], connected: connected.contains))
    for readable in [false, true] {
        for live in [false, true] {
            let outcome = RouteChoice.afterProbe(readable: readable, stillConnected: live, cancelled: false)
            precondition(outcome == (readable && live ? .direct : .computer))
            precondition(RouteChoice.afterProbe(readable: readable, stillConnected: live, cancelled: true) == .stop)
        }
    }
    for route in RouteChoice.allCases {
        for host in ["", "pc"] {
            for offline in [true, false] {
                for linked in [true, false] {
                    for ready in [true, false] {
                        let expected = !host.isEmpty && (route == .pc || (route == .phone && !ready && !offline) ||
                            (route == .automatic && (!linked || (!offline && !ready))))
                        precondition(route.usesPC(host: host, offline: offline, linked: linked,
                                                  bluetoothReady: ready) == expected)
                    }
                }
            }
        }
    }
    let bulb = Bulb(id: a, name: "A", isOn: true, confirmed: Date())
    let vpn = "100.64.0.10", homeIP = "192.168.1.20"
    precondition(DesktopClient.homeCandidate(host: vpn, paired: vpn, address: homeIP) == homeIP)
    precondition(DesktopClient.homeCandidate(host: vpn, paired: "100.64.0.11", address: homeIP) == nil)
    precondition(DesktopClient.homeCandidate(host: homeIP, paired: homeIP, address: homeIP) == nil)
    for invalid in ["", "8.8.8.8", "192.168.1.255", "localhost", vpn] {
        precondition(DesktopClient.homeCandidate(host: vpn, paired: vpn, address: invalid) == nil)
    }
    let other = Bulb(id: b, name: "B", isOn: true, confirmed: Date())
    var bedroom = bulb
    bedroom.room = "Bedroom"
    let lamps = [bedroom, other]
    let mapping = LampLinks(links: [first: b, second: a], lastPC: [first, second])
    let preview = AssistantProposal(title: "Reading", changes: [
        first: .init(power: true, level: 40, tone: Data([114, 1])),
        second: .init(power: false)
    ])
    let wire = try! JSONDecoder().decode(DesktopState.self, from: Data(#"{"message":"Preview ready","scenes":[],"recipes":[],"lamps":[],"proposal":{"title":"Reading","changes":{"000000001234ABCD":{"power":true,"level":40,"tone":"cgE="}}}}"#.utf8))
    precondition(wire.controllerName == "Atlas Desktop")
    let pi = try! JSONDecoder().decode(DesktopState.self, from: Data(#"{"message":"Ready","scenes":[],"recipes":[],"lamps":[],"controllerKind":"atlas-core"}"#.utf8))
    precondition(pi.controllerName == "Atlas Core")
    let partial = try! wire.proposal!.scene(targets: [first,second], bulbs: lamps, links: mapping)
    precondition(partial.lamps.count == 1 && partial.lamps[0].id == b && partial.lamps[0].brightness == 40)
    precondition(partial.lamps[0].tone?.tone == Data([114,1]))
    let both = try! preview.scene(targets: [first,second], bulbs: lamps, links: mapping)
    precondition(both.lamps.map(\.id) == [b,a] && !both.lamps[1].on && both.lamps[1].settings == nil)
    precondition((try? preview.scene(targets: [first], bulbs: lamps, links: mapping)) == nil)
    precondition((try? preview.scene(targets: [first,second], bulbs: [bulb], links: mapping)) == nil)
    for invalid in [DesktopRequest.Change(power: false, level: 10), .init(power: true, level: 101),
                    .init(power: true, tone: Data([0,0]))] {
        let bad = AssistantProposal(title: "Invalid", changes: [first: invalid])
        precondition((try? bad.scene(targets: [first], bulbs: lamps, links: mapping)) == nil)
    }
    let pcLights = [first, second].map {
        DesktopState.Lamp(id: $0, name: "Desk", on: true, level: 50, failed: false, tone: nil, seen: nil)
    }
    let fallback = try! preview.review(targets: [first,second], bulbs: lamps, links: links, desktop: pcLights)
    precondition(fallback.viaPC && fallback.plan.lamps.map(\.id) == [first,second].compactMap(LampLinks.standalone))
    let matched = try! preview.review(targets: [first,second], bulbs: lamps, links: mapping, desktop: pcLights)
    precondition(!matched.viaPC && matched.plan.lamps.map(\.id) == [b,a])
    precondition((try? preview.review(targets: [first,second], bulbs: [], links: links, desktop: [pcLights[0]])) == nil)
    let invalidPC = AssistantProposal(title: "Bad", changes: [first: .init(power: true, level: 101)])
    precondition((try? invalidPC.review(targets: [first], bulbs: [], links: links, desktop: pcLights)) == nil)
    let lit = DesktopState.Lamp(id: first, name: "A", on: true, level: 72, failed: false, tone: Data([114,1]), seen: nil)
    let dark = DesktopState.Lamp(id: second, name: "B", on: false, level: nil, failed: false, tone: nil, seen: nil)
    let point = try! AssistantUndo(host: "pc", proposal: preview, readings: [lit, dark])
    let restored = try! JSONDecoder().decode(AssistantUndo.self, from: JSONEncoder().encode(point))
    precondition(restored.host == "pc" && restored.changes[first]?.level == 72)
    precondition(restored.changes[first]?.tone == lit.tone && restored.changes[second]?.power == false)
    precondition(restored.changes[second]?.level == nil && restored.changes[second]?.tone == nil)
    precondition((try? AssistantUndo(host: "pc", proposal: preview, readings: [lit])) == nil)
    let singlePoint = try! AssistantUndo(host: "pc", proposal: wire.proposal!, readings: [lit, dark])
    precondition(singlePoint.changes.count == 1 && singlePoint.changes[second] == nil)
    let randomScene = try! AssistantProposal.surprise(targets: [first, second], excluding: "Night Arcade")
    precondition(randomScene.title != "Night Arcade" && randomScene.changes.count == 2)
    precondition((try? randomScene.scene(targets: [first,second], bulbs: lamps, links: mapping)) != nil)
    print("Assistant undo, surprise and routing checks passed")
    let dim = BrightnessAction.settings("level:1", scope: "room:Bedroom", bulbs: lamps)
    precondition(dim.count == 1 && dim[a]?.brightness == 1)
    precondition(BrightnessAction.settings("level:100", scope: "all", bulbs: lamps).count == 2)
    precondition(BrightnessAction.settings("level:50", scope: "lamp:" + b.uuidString, bulbs: lamps)[b]?.brightness == 50)
    precondition(BrightnessAction.settings("level:50", scope: "room:Missing", bulbs: lamps).isEmpty)
    for invalid in ["level:0", "level:101", "level:", "level:NaN", "other:25"] {
        precondition(BrightnessAction.settings(invalid, scope: "all", bulbs: lamps).isEmpty)
    }
    let group = LightScene(lamps: [SceneLamp(bulb), SceneLamp(other)])
    precondition(group.available(on: [other, bulb]) && !group.available(on: [bulb]))
    let catalog = ActionCatalog(targets: [.init(id: a, name: "Lamp", room: "Office")], pcScenes: ["Sunset"])
    let encoded = try! JSONEncoder().encode(catalog)
    precondition((try? JSONDecoder().decode(ActionCatalog.self, from: encoded)) == catalog)
    let suite = "Glowharp.SceneTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let routes = ControllerRoutes(defaults: defaults)
    let newIP = String(homeIP.dropLast()) + "2"
    defaults.set([vpn,homeIP,homeIP,newIP],forKey:"nearbyDesktop")
    defaults.set([newIP],forKey:"nearbyCore")
    precondition(DesktopClient.localCandidates(defaults:defaults,core:false,cached:homeIP) == [homeIP])
    defaults.set(Date().timeIntervalSince1970,forKey:"nearbyUpdated")
    precondition(DesktopClient.localCandidates(defaults:defaults,core:false,cached:homeIP) == [homeIP,newIP])
    precondition(DesktopClient.localCandidates(defaults:defaults,core:true,cached:nil) == [newIP])
    defaults.set(Date().timeIntervalSince1970-91,forKey:"nearbyUpdated")
    precondition(DesktopClient.localCandidates(defaults:defaults,core:true,cached:nil).isEmpty)
    defaults.set("legacy", forKey: "desktopAddress")
    precondition(routes.account("legacy") == "remote" && routes.account("other") == nil)
    routes.preserveLegacy()
    routes.identify("pi", isCore: true)
    defaults.set("new-item", forKey: "controllerAccount.pi")
    defaults.set("pi", forKey: "desktopAddress")
    precondition(routes.hosts == ["pi", "legacy"] && routes.account("legacy") == "remote")
    routes.identify("legacy", isCore: false)
    precondition(routes.desktop == "legacy" && routes.pending == nil)
    precondition(routes.account("pi") == "new-item" && routes.homeKey("legacy") != routes.homeKey("pi"))
    precondition(!routes.canPair("another", isCore: true))
    for action in ["list", "refresh", "apply"] {
        precondition(routes.fallback(from: "pi", action: action, route: .automatic) == "legacy")
        precondition(routes.fallback(from: "pi", action: action, route: .pc) == nil)
        precondition(routes.fallback(from: "legacy", action: action, route: .automatic) == nil)
    }
    for action in ["preview", "scene", "start", "bands", "stop"] {
        precondition(routes.fallback(from: "pi", action: action, route: .automatic) == nil)
    }
    routes.forget("pi")
    precondition(routes.active == "legacy" && routes.account("legacy") == "remote" && routes.account("pi") == nil)
    routes.forget("legacy")
    precondition(routes.hosts.isEmpty)
    defaults.set("old-pi", forKey: "desktopAddress")
    routes.identify("old-pi", isCore: false)
    routes.identify("old-pi", isCore: true)
    precondition(routes.core == "old-pi" && routes.desktop == nil && routes.account("old-pi") == "remote")
    routes.forget("old-pi")
    // End dual-controller checks
    defaults.set("pc", forKey: "desktopAddress")
    defaults.set(RouteChoice.phone.rawValue, forKey: "routeChoice")
    RouteChoice.migratePairedPhone(in: defaults)
    let upgraded = RouteChoice.load(from: defaults)
    precondition(upgraded == .automatic && upgraded.usesPC(host: "pc", offline: false, linked: false))
    precondition(!upgraded.usesPC(host: "pc", offline: true, linked: true))
    precondition(upgraded.usesPC(host: "pc", offline: false, linked: true))
    defaults.set(RouteChoice.phone.rawValue, forKey: "routeChoice")
    RouteChoice.migratePairedPhone(in: defaults)
    precondition(RouteChoice.load(from: defaults) == .phone)
    defaults.removePersistentDomain(forName: suite)
    defaults.set(RouteChoice.pc.rawValue, forKey: "routeChoice")
    defaults.set("pc", forKey: "desktopAddress")
    precondition(RouteChoice.load(from: defaults) == .pc)
    defaults.removePersistentDomain(forName: suite)
    defaults.set(false, forKey: "desktopMode")
    precondition(RouteChoice.load(from: defaults) == .automatic)
    for choice in RouteChoice.allCases {
        defaults.set(choice.rawValue, forKey: "routeChoice")
        precondition(RouteChoice.load(from: defaults) == choice)
    }
    typealias Reading = SceneMatch.Reading
    func lights(_ id: Int) -> [Reading] {
        let recipe = GalleryRecipe.all.first { $0.id == id }!
        return (0..<3).map { i in
            Reading(on: true, level: recipe.percent, tone: recipe.lampLook(i, count: 3).tone)
        }
    }
    let rose = lights(1)
    let neon = lights(18)
    precondition(rose[0].level == neon[0].level)
    precondition(SceneMatch.resolve(Array(rose.reversed()), defaults: defaults)?.key == "preset-1")
    let selected = SceneMatch.resolve(rose, applied: ("pc-custom", "Custom"), defaults: defaults)!
    precondition(SceneMatch.resolve([rose[2],rose[0],rose[1]], defaults: defaults)?.name == "Custom")
    precondition(SceneMatch.resolve(neon, defaults: defaults)?.key == "preset-18")
    precondition(!selected.matches([rose[0],rose[0],rose[2]]))
    precondition(!selected.matches(Array(rose.dropLast())))
    precondition(!selected.matches([rose[0],rose[1],Reading(on: true, level: 50, tone: nil)]))
    precondition(!selected.matches([rose[0],rose[1],Reading(on: false, level: 50, tone: rose[2].tone)]))
    precondition(SceneMatch.resolve([Reading(on: false, level: nil, tone: nil)], defaults: defaults) == nil)
    let white = lights(6)
    precondition(SceneMatch.resolve(white, applied: ("preset-6", "Page Light"), defaults: defaults) != nil)
    precondition(SceneMatch.resolve(white.map { Reading(on: true, level: 99, tone: $0.tone) }, defaults: defaults)?.key == "preset-6")
    precondition(SceneMatch.resolve(white.map { Reading(on: true, level: 43, tone: $0.tone) }, defaults: defaults) == nil)
    print("Scene recognition and cross-mode recall passed")
}
