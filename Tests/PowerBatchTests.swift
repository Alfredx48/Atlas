import Foundation

@main
struct PowerBatchTests {
    static func main() {
        precondition(DesktopState.Report.time("2026-12-29T11:12:34.000Z") == DesktopState.Report.time("2026-12-29T11:12:34Z"))
        precondition(DesktopState.Report.time("2026-12-29T11:12:34.123Z") != nil)
        try! testNetworkLights()
        try! testChatHistory()
        try! testApproval()
        try! testNoteSync()
        testSceneMatch()
        let a = UUID(), b = UUID(), c = UUID()
        for requested in [true, false] {
            for observed in [true, false] {
                func step(_ verifying: Bool, _ look: Bool) -> HueStatus.PowerStep {
                    HueStatus.powerStep(requested: requested, observed: observed, verifying: verifying, hasLook: look)
                }
                precondition(step(false, false) == .write)
                precondition(step(false, true) == (requested == observed ? .proceed : .write))
                for look in [true, false] {
                    precondition(step(true, look) == (requested == observed ? .proceed : .mismatch))
                }
            }
        }
        print("Explicit power write and verification checks passed")
        for mask in 0..<8 {
            let toggle = PowerBatch(ids: [a, b, c]) { _, _ in }
            var targets: [Bool] = []
            for (index, id) in [a, b, c].enumerated() {
                toggle.readyToToggle(id, isOn: mask & (1 << index) != 0) { targets.append($0) }
                if index < 2 { precondition(targets.isEmpty) }
            }
            precondition(targets == Array(repeating: mask == 0, count: 3))
            toggle.readyToToggle(a, isOn: mask == 0) { precondition($0 == (mask == 0)) }
        }
        let reconnect = PowerBatch(ids: [a,b]) { _, _ in }
        reconnect.readyToToggle(a, isOn: true) { _ in fatalError("Stale read") }
        reconnect.reconnecting(a)
        reconnect.readyToToggle(b, isOn: false) { precondition($0) }
        reconnect.readyToToggle(a, isOn: false) { precondition($0) }
        let late = PowerBatch(ids: [a,b], maxWait: 0.01) { _, _ in }
        var destinations: [Bool] = []
        late.readyToToggle(a, isOn: false) { destinations.append($0) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        late.readyToToggle(b, isOn: true) { destinations.append($0) }
        precondition(destinations == [true, true])
        for state in [true, false] {
            let one = PowerBatch(ids: [a]) { _, _ in }
            one.readyToToggle(a, isOn: state) { precondition($0 != state) }
        }
        print("Group toggle checks passed")
        var calls: [UUID] = []
        var sizes: [Int] = []
        let group = PowerBatch(ids: [a, b, c]) { n, _ in sizes.append(n) }
        group.ready(a) { calls.append(a) }
        group.ready(b) { calls.append(b) }
        precondition(calls.isEmpty)
        group.ready(c) { calls.append(c) }
        precondition(calls.count == 3 && Set(calls) == [a, b, c] && sizes == [3])

        calls = []
        let retry = PowerBatch(ids: [a, b, c]) { n, _ in sizes.append(n) }
        retry.ready(a) { fatalError("Used a disconnected peripheral") }
        retry.reconnecting(a)
        retry.finished(b)
        retry.ready(c) { calls.append(c) }
        precondition(calls.isEmpty)
        retry.ready(a) { calls.append(a) }
        precondition(Set(calls) == [a, c] && sizes.last == 2)

        calls = []
        let timeout = PowerBatch(ids: [a, b], maxWait: 0.02) { n, _ in sizes.append(n) }
        timeout.ready(b) { calls.append(b) }
        precondition(calls.isEmpty)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(calls == [b])
        timeout.ready(a) { calls.append(a) }
        precondition(calls == [b, a])

        calls = []
        let single = PowerBatch(ids: [a]) { _, _ in }
        single.ready(a) { calls.append(a) }
        precondition(calls == [a])
        let cancelled = PowerBatch(ids: [a,b]) { _, _ in fatalError("Cancelled batch sent writes") }
        cancelled.ready(a) { fatalError("Queued write escaped") }
        cancelled.cancel()
        cancelled.finished(b)
        cancelled.ready(b) { fatalError("Late write escaped") }
        cancelled.readyToToggle(a, isOn: true) { _ in fatalError("Late toggle escaped") }
        for hue in [0.0, 1.0/3, 0.5, 2.0/3] {
            let primary = LightLook(hue: hue, saturation: 1)
            let xy = Array(primary.tone)
            let x = Double(HueStatus.word(Array(xy.prefix(2)))!) / 65535
            let y = Double(HueStatus.word(Array(xy.suffix(2)))!) / 65535
            let bounded = HuePoint(x: x, y: y).bounded
            precondition(hypot(bounded.x - x, bounded.y - y) < 0.00002)
            precondition(primary.accepts(primary.tone, levelOnly: false))
        }
        print("Cancellation and gamut checks passed")
        var look = LightLook(hue: 0, saturation: 1, brightness: 100)
        precondition(look.level == Data([254]))
        precondition(look.tone.count == 4 && look.tone[1] > 170)
        precondition(look.accepts(look.tone, levelOnly: false))
        precondition(!look.accepts(Data([0,0,0,0]), levelOnly: false))
        look.white = true
        look.kelvin = 2000
        precondition(look.tone == Data([244, 1]))
        look.kelvin = 6500
        precondition(look.tone == Data([154, 0]))
        var edit = LiveEdit(look: look, fields: .tone)
        for percent in 1...100 {
            look.brightness = Double(percent)
            edit.merge(look, changes: .level)
        }
        precondition(edit.fields == .both && edit.look.brightness == 100)
        var level = LiveEdit(look: look, fields: .level)
        look.brightness = 17
        level.merge(look, changes: .level)
        precondition(level.fields == .level && level.look.brightness == 17)
        let bulb = Bulb(id: a, name: "Lamp", isOn: true, confirmed: Date(), look: look)
        for targets in [["A","all"],["all","A"]] {
            var queue = EditQueue()
            queue.append(id: targets[0], look: look, changes: .tone)
            queue.append(id: targets[1], look: LightLook(brightness: 32), changes: .level)
            queue.append(id: targets[1], look: LightLook(brightness: 47), changes: .level)
            let first = queue.pop()!
            precondition(first.id == targets[0] && first.edit.fields == .tone)
            precondition(!queue.supersede(id: first.id, previous: first.edit.look, fields: .tone))
            let last = queue.pop()!
            precondition(last.id == targets[1] && last.edit.look.brightness == 47 && last.edit.fields == .level)
            precondition(queue.isEmpty)
        }
        var retryQueue = EditQueue()
        retryQueue.append(id: "all", look: LightLook(brightness: 51), changes: .level)
        precondition(retryQueue.supersede(id: "all", previous: look, fields: .tone))
        let merged = retryQueue.pop()!.edit
        precondition(merged.look.tone == look.tone && merged.look.brightness == 51 && merged.fields == .both)
        for mask in 0..<8 {
            let controls = LampControls(brightness: mask & 1 != 0, temperature: mask & 2 != 0, color: mask & 4 != 0)
            precondition(controls.supports(look, fields: .level) == (mask & 1 != 0))
            precondition(controls.supports(look, fields: .tone) == (mask & 2 != 0))
            precondition(controls.supports(LightLook(), fields: .both) == (mask & 5 == 5))
        }
        var partial = Bulb(id: a, name: "Lamp", isOn: true, confirmed: Date(), confirmedBrightness: 30)
        partial.applyConfirmed(tone: look, level: nil)
        precondition(partial.isOn && partial.brightness == 30 && partial.look == look)
        partial.applyConfirmed(tone: nil, level: 60)
        precondition(partial.brightness == 60 && partial.look == look)
        print("Target, capability and partial confirmation checks passed")
        var lamp = SceneLamp(bulb)
        precondition(lamp.settings == look && lamp.fields == .both)
        lamp.on = false
        precondition(lamp.settings == nil && lamp.fields.isEmpty)
        lamp.on = true
        lamp.tone = nil
        precondition(lamp.fields == .level)
        lamp.brightness = nil
        precondition(lamp.settings == nil)
        let scene = LightScene(name: "Sunset", lamps: [lamp])
        let encoded = try! JSONEncoder().encode(scene)
        let restored = try! JSONDecoder().decode(LightScene.self, from: encoded)
        precondition(restored.id == scene.id && restored.lamps.first?.id == a)
        precondition(HueStatus.power(Data([1]), combined: false) == true)
        precondition(HueStatus.power(Data([0]), combined: false) == false)
        for data in [Data(), Data([2]), Data([1, 1]), Data([255])] {
            precondition(HueStatus.power(data, combined: false) == nil)
        }
        precondition(HueStatus.power(Data([2, 1, 90, 1, 1, 1]), combined: true) == true)
        precondition(HueStatus.power(Data([1, 1, 0, 2, 1, 99]), combined: true) == false)
        for data in [Data([1,1]), Data([1,1,1,2]), Data([1,1,0,1,1,1]), Data([2,1,1]), Data([1,1,3])] {
            precondition(HueStatus.power(data, combined: true) == nil)
        }
        let xy = LightLook(hue: 0.77).tone
        let color = HueStatus.capture(level: 129, tone: xy)
        precondition(color?.tone == xy && color?.level == Data([129]))
        precondition(HueStatus.capture(level: 254, tone: Data([153,0]))?.white == true)
        precondition(HueStatus.capture(level: 1, tone: Data([255,255,255,255])) == nil)
        precondition(HueStatus.capture(level: 0, tone: xy) == nil)
        print("Power recovery and scene capture checks passed")
        precondition(ProAccess.canSave(count: 2, existing: false, isPro: false))
        precondition(!ProAccess.canSave(count: 3, existing: false, isPro: false))
        precondition(ProAccess.canSave(count: 6, existing: true, isPro: false))
        precondition(ProAccess.canSave(count: 6, existing: false, isPro: true))
        print("Pro scene-limit and migration checks passed")
        let recipes = GalleryRecipe.all
        precondition(Set(recipes.map(\.name)).count == 23)
        let room = [a,b,c].map { Bulb(id: $0, name: "Lamp", isOn: false, confirmed: Date()) }
        let options = recipes + GalleryRecipe.actionExtras + GalleryRecipe.additions
        for collection in ["Nature", "At home", "Electric"] {
            precondition(GalleryRecipe.additions.filter { $0.collection == collection }.count == 50)
        }
        precondition(Set(GalleryRecipe.additions.map { $0.colors.sorted() }).count == 150)
        precondition(Set(options.map(\.id)).count == options.count)
        precondition(Set(options.map(\.id)) == Set(0...193))
        precondition(Set(options.map { $0.name.lowercased() }).count == options.count)
        let layouts = WidgetPreset.allCases.filter { $0 != .custom }
        precondition(layouts.count == 10 && WidgetPreset.custom.actions(capacity: 8) == nil)
        let valid = Set(options.map { "recipe:\($0.id)" })
        for capacity in [4, 8, 16] {
            let grids = layouts.compactMap { $0.actions(capacity: capacity) }
            precondition(Set(grids).count == 10)
            for grid in grids {
                precondition(grid.count == capacity && Set(grid).count == capacity)
                precondition(grid.first == "toggle" && grid.dropFirst().allSatisfy(valid.contains))
            }
        }
        print("30 widget preset layouts passed")
        let reading = recipes.first { $0.id == 6 }!.look(at: 0)
        precondition(reading.white && reading.kelvin == 2700)
        let sunrise = recipes.first { $0.id == 24 }!
        precondition(sunrise.percent == 100 && sunrise.colors == [0xffdf94, 0xfff3e6, 0xffedcf])
        var grouped = room[0]
        grouped.room = "Bedroom"
        let restoredLamp = try! JSONDecoder().decode(Bulb.self, from: JSONEncoder().encode(grouped))
        precondition(restoredLamp.belongs(to: "room:Bedroom") && restoredLamp.belongs(to: "all"))
        precondition(!restoredLamp.belongs(to: "room:Deleted") && !room[1].belongs(to: "room:Bedroom"))
        precondition(restoredLamp.belongs(to: "lamp:" + a.uuidString) && !restoredLamp.belongs(to: "lamp:" + b.uuidString))
        for recipe in options {
            let scene = recipe.scene(for: room)
            precondition(scene.lamps.map(\.id) == [a,b,c])
            precondition(scene.lamps.allSatisfy { $0.on && $0.brightness == Double(recipe.percent) })
            precondition(scene.lamps[0].tone == recipe.look(at: 0))
            precondition(scene.lamps[1].tone == recipe.look(at: recipe.colors.count / 2))
            precondition(scene.lamps[2].tone == recipe.look(at: recipe.colors.count - 1))
            for i in recipe.colors.indices {
                let value = recipe.scene(for: [bulb], offset: i).lamps[0].tone!
                precondition(value == recipe.look(at: i))
                precondition(value.tone.count == (value.white ? 2 : 4))
            }
        }
        print("194 preset checks passed")
        print("Scene checks passed")
        print("Live edit checks passed")
        print("Color encoding checks passed")
        print("Power batch checks passed")
    }
}
