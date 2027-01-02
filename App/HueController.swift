import CoreBluetooth
import WidgetKit
import AppIntents
import Combine
import UIKit
import Foundation

struct Nearby: Identifiable {
    let id: UUID
    let name: String
    let signal: Int?
}

// UI actions, deadlines and CoreBluetooth delegate callbacks all run on the main queue.
final class HueController: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = HueController()
    static let pc = HueController()
    private static let bluetoothOff = "Bluetooth is off. Turn it on in Settings → Bluetooth."
    var needsBluetooth: Bool { !throughPC && message == Self.bluetoothOff }
    @Published private(set) var desktop: DesktopState?
    @Published private(set) var offline = false
    private(set) var desktopHost: String?
    private var remoteIDs: [UUID: String] = [:]
    private var remoteRevision = 0
    var throughPC: Bool { desktopHost != nil }
    private var pendingResult: CheckedContinuation<Bool, Never>?
    private var operationTimeout: DispatchWorkItem?

    private var networkJobs: [UUID: Task<NetworkReading, Error>] = [:]
    private weak var connectionOwner: HueController?
    private var workers: [UUID: HueController] = [:]
    private var batch: PowerBatch?
    private var toneBatch: PowerBatch?
    private var levelBatch: PowerBatch?
    private var fields: LookFields = .both
    private var verificationAttempt = 0
    private var preparing = false
    private var foreground = false
    private var capturing = false
    private var capturedLevel: UInt8?
    private var statusPending = false
    private let statusID = CBUUID(string: "932c32bd-0007-47a2-835a-a8d455b859dd")
    private weak var editOwner: HueController?
    private var edits = EditQueue()
    private var editingID: String?
    @Published private(set) var pendingLevel: Double?
    @Published private(set) var unreachable = Set<UUID>()
    @Published private(set) var confirmedCount = 0
    private var readPower: Bool?
    private var readTone: LightLook?
    private var readLevel: Double?
    @Published private(set) var draining = false
    @Published private(set) var stopping = false
    var acceptsEdits: Bool { !stopping && (!busy || draining) }
    private var controls: LampControls?
    private var cachedPower: CBCharacteristic?
    private var idleTimer: DispatchWorkItem?
    private var reuseUntil = DispatchTime.now()
    @Published private(set) var running = false

    // Keep this task alive across sheet dismissal so the final drag is delivered.
    @MainActor
    func editLive(id: String, look: LightLook, changes: LookFields) {
        guard acceptsEdits else { return }
        if id == "all" && changes.contains(.level) { pendingLevel = look.brightness }
        edits.append(id: id, look: look, changes: changes)
        drain()
    }

    @MainActor
    private func drain() {
        guard !draining else { return }
        draining = true
        Task { @MainActor in
            while !edits.isEmpty {
                if busy {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                guard let (targetID, edit) = edits.pop() else { break }
                editingID = targetID
                let settings = Dictionary(uniqueKeysWithValues: bulbs.map { ($0.id, edit.look) })
                _ = await run(.on, id: targetID, looks: settings, changes: edit.fields)
                editingID = nil
            }
            pendingLevel = nil
            draining = false
        }
    }

    @MainActor
    func run(_ action: PowerAction, id: String = "all", looks: [UUID: LightLook] = [:], changes: LookFields = .both, scene: LightScene? = nil, sceneKey: String? = nil, capture: Bool = false, scope: Set<UUID>? = nil) async -> Bool {
        guard !busy else { Diagnostics.log("Another operation is running"); return false }
        let plan = Dictionary((scene?.lamps ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selected = bulbs.filter { bulb in
            if let scope, !scope.contains(bulb.id) { return false }
            if scene != nil { return plan[bulb.id] != nil }
            return id == "all" || bulb.id.uuidString == id
        }
        guard !selected.isEmpty else { report("Add a bulb or choose a saved light."); return false }
        // The dashboard may still be displaying the previous route (for example,
        // during a drag). Recheck the actual targets before dispatching any write.
        let phone = Self.shared, remote = Self.pc
        let targetIDs = Set(selected.map(\.id))
        let preference = RouteChoice.saved
        if !capture, preference != .pc, phone.matched, selected.allSatisfy({ $0.network == nil }),
           let host = remote.desktopHost, !host.isEmpty,
           host == UserDefaults.standard.string(forKey: "desktopAddress") {
            let connected = phone.bluetoothReady(for: targetIDs)
            var verified = false
            if connected {
                guard self === phone || (!phone.busy && !phone.draining),
                      self === remote || (!remote.busy && !remote.draining) else { return false }
                if self === remote { running = true }
                phone.running = true
                message = "Checking Bluetooth…"
                let readable = await phone.checkLinks(targetIDs)
                phone.running = false
                if self === remote { running = false }
                let result = RouteChoice.afterProbe(readable: readable, stillConnected: phone.bluetoothReady(for: targetIDs),
                                                    cancelled: stopping || phone.stopping || Task.isCancelled)
                guard result != .stop, phone.matched,
                      RouteChoice.saved == preference, remote.desktopHost == host,
                      host == UserDefaults.standard.string(forKey: "desktopAddress") else {
                    stopping = false
                    phone.stopping = false
                    report("Stopped before sending a command.")
                    return false
                }
                verified = result == .direct
                Diagnostics.log(verified ? "Automatic: Bluetooth verified" : "Automatic: Bluetooth check failed, trying computer")
            }
            if self === remote && verified {
                running = true
                defer { running = false }
                let ok = await phone.runDirect(action, selected: phone.bulbs.filter { targetIDs.contains($0.id) },
                    plan: plan, looks: looks, changes: changes, scene: scene, sceneKey: sceneKey, capture: false)
                message = phone.message
                confirmedCount = phone.confirmedCount
                activeScene = phone.activeScene
                for index in bulbs.indices where targetIDs.contains(bulbs[index].id) {
                    let lampID = bulbs[index].id
                    if let local = phone.bulbs.first(where: { $0.id == lampID }) { bulbs[index] = local }
                    if phone.unreachable.contains(lampID) { unreachable.insert(lampID) }
                    else { unreachable.remove(lampID) }
                }
                return ok
            }
            if !verified && (connected || (self === phone && !remote.offline)) {
                guard !remote.busy, self === remote || !remote.draining else { return false }
                // Keep the phone reserved during the read. A stale desktop toggle
                // must use fresh power values, including after a failed probe.
                phone.running = true
                defer { phone.running = false; phone.stopping = false }
                if action == .toggle || remote.desktop == nil || remote.offline {
                    guard await remote.pollPC(refresh: true, forCommand: true) else {
                        report("Couldn’t confirm computer readings. Refresh and try again.")
                        return false
                    }
                }
                guard !phone.stopping, !Task.isCancelled, phone.matched, remote.desktopHost == host,
                      RouteChoice.saved == preference, host == UserDefaults.standard.string(forKey: "desktopAddress"),
                      targetIDs.isSubset(of: Set(remote.bulbs.map(\.id))), !remote.offline else {
                    report("Couldn’t reach the computer. Close Hue and try again.")
                    return false
                }
                let ok = await remote.runDesktop(action, selected: remote.bulbs.filter { targetIDs.contains($0.id) },
                    plan: plan, looks: looks, changes: changes, scene: scene, sceneKey: sceneKey, capture: false)
                if self === remote { return ok }
                message = remote.message
                confirmedCount = remote.confirmedCount
                activeScene = remote.activeScene
                if !ok { edits = EditQueue() }
                return ok
            }
        }
        activeScene = nil
        if throughPC {
            return await runDesktop(action, selected: selected, plan: plan, looks: looks,
                                    changes: changes, scene: scene, sceneKey: sceneKey, capture: capture)
        }
        return await runDirect(action, selected: selected, plan: plan, looks: looks,
                               changes: changes, scene: scene, sceneKey: sceneKey, capture: capture)
    }

    @MainActor private func runDirect(_ action: PowerAction, selected: [Bulb], plan: [UUID: SceneLamp],
                                      looks: [UUID: LightLook], changes: LookFields,
                                      scene: LightScene?, sceneKey: String?, capture: Bool) async -> Bool {
        activeScene = nil
        confirmedCount = 0
        stopping = false
        running = true
        report("Contacting \(selected.count) light(s)…")
        // Independent central connections keep an unreachable bulb from blocking the rest.
        let groupWrite = PowerBatch(ids: selected.map(\.id)) { count, ms in
            Diagnostics.log("BLE dispatched \(count) writes in \(String(format: "%.2f", ms)) ms")
        }
        let ids = selected.filter { $0.network == nil }.map(\.id)
        func barrier(_ name: String) -> PowerBatch {
            PowerBatch(ids: ids) { count, ms in
                Diagnostics.log("BLE dispatched \(count) \(name) writes in \(String(format: "%.2f", ms)) ms")
            }
        }
        let tones = looks.isEmpty && scene == nil ? nil : barrier("tone")
        let levels = looks.isEmpty && scene == nil ? nil : barrier("brightness")
        let failures = await withTaskGroup(of: String?.self) { group in
            for bulb in selected {
                let lamp = plan[bulb.id]
                let command: PowerAction = lamp.map { $0.on ? .on : .off } ?? action
                let label = bulb.label(in: bulbs)
                group.addTask { @MainActor in
                    guard !self.stopping else { return "Stopped" }
                    if let link = bulb.network {
                        return await self.runNetwork(link, bulb: bulb, command: command,
                                                     look: lamp?.settings ?? looks[bulb.id],
                                                     fields: lamp?.fields ?? changes, capture: capture, gate: groupWrite)
                    }
                    let worker = self.workers[bulb.id] ?? HueController()
                    self.workers[bulb.id] = worker
                    worker.connectionOwner = self
                    // Install the job atomically with adoption of a speculative connection.
                    worker.foreground = self.foreground
                    worker.batch = groupWrite
                    worker.request = lamp?.settings ?? looks[bulb.id]
                    worker.editOwner = self.draining ? self : nil
                    worker.capturing = capture
                    worker.fields = lamp?.fields ?? changes
                    worker.toneBatch = tones
                    worker.levelBatch = levels
                    let error = await worker.execute(command, bulb: bulb, label: label)
                    if !self.stopping {
                        if error == nil || worker.readPower != nil { self.unreachable.remove(bulb.id) }
                        else { self.unreachable.insert(bulb.id) }
                    }
                    return error
                }
            }
            var errors: [String] = []
            for await error in group {
                if let error, error != Self.bluetoothOff || !errors.contains(error) { errors.append(error) }
                bulbs = Bulb.loadAll()
            }
            return errors
        }
        confirmedCount = selected.count - failures.count
        running = false
        if stopping {
            stopping = false
            report("Stopped. Refresh to check any changes already sent.")
            WidgetStatus.update(failed: false)
            return false
        }
        if failures.isEmpty && unreachable.isEmpty && edits.isEmpty {
            var applied: (key: String, name: String)?
            if let scene, selected.count == bulbs.count {
                applied = (sceneKey ?? scene.id.uuidString, scene.name)
            }
            activeScene = SceneMatch.resolve(SceneMatch.readings(bulbs), applied: applied)
        }
        if edits.isEmpty {
            report(failures.isEmpty ? (selected.count == 1 ? "Light confirmed" : "\(selected.count) lights confirmed") : failures.joined(separator: "\n"))
            WidgetStatus.update(failed: !failures.isEmpty)
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        return failures.isEmpty
    }

    @MainActor
    private func execute(_ action: PowerAction, bulb: Bulb, label: String) async -> String? {
        let ok: Bool = await withCheckedContinuation { result in
            pendingResult = result
            let timeout = DispatchWorkItem { [weak self] in
                self?.finish("Timed out. Move closer and close Hue.")
            }
            operationTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: timeout)
            let power: Bool? = capturing || action == .toggle ? nil : action == .on
            if preparing {
                preparing = false
                target = Nearby(id: bulb.id, name: bulb.name, signal: nil)
                desired = power
                enter(stage, "Continuing Bluetooth connection…", seconds: 3.5)
            } else {
                control(bulb, power)
            }
        }
        if !ok && needsBluetooth { return Self.bluetoothOff }
        return ok ? nil : "\(label): \(message)"
    }

    private var request: LightLook?
    private var setting: CBCharacteristic?
    private var adjustingLevel = false
    private let levelID = CBUUID(string: "932c32bd-0003-47a2-835a-a8d455b859dd")
    private let whiteID = CBUUID(string: "932c32bd-0004-47a2-835a-a8d455b859dd")
    private let xyID = CBUUID(string: "932c32bd-0005-47a2-835a-a8d455b859dd")
    private let advertised = CBUUID(string: "FE0F")
    private let serviceID = CBUUID(string: "932c32bd-0000-47a2-835a-a8d455b859dd")
    private let powerID = CBUUID(string: "932c32bd-0002-47a2-835a-a8d455b859dd")
    private let rangeHint = "Check wall power, move closer and close Hue. Another app may be using the bulb."
    private let pairingHint = "Pairing was declined or unavailable. Stay close, try again and tap Pair if asked."
    private let denied = "Bluetooth access denied. Allow Atlas in Settings → Privacy & Security → Bluetooth."

    enum Stage { case idle, probing, starting, scanning, connecting, services, characteristic, reading, waiting, writing, verifying, settingWrite, settingRead, snapshot, retry }
    @Published private(set) var stage: Stage = .idle
    @Published private(set) var activeScene: SceneMatch?
    @Published private(set) var bulbs = Bulb.loadAll()
    @Published private(set) var nearby: [Nearby] = []
    @Published private(set) var message = ""
    var busy: Bool { running || stage != .idle }

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    private var deadline: DispatchWorkItem?
    private var target: Nearby?
    private var desired: Bool?
    private var retried = false

    // A saved pairing, a scan result and yesterday's power reading are not live links.
    private func reusable(_ id: UUID) -> Bool {
        central?.state == .poweredOn && device?.identifier == id && device?.state == .connected &&
            cachedPower != nil && DispatchTime.now() < reuseUntil
    }

    func bluetoothReady(for ids: Set<UUID>? = nil) -> Bool {
        let targets = ids ?? Set(bulbs.map(\.id))
        return RouteChoice.ready(targets) { workers[$0]?.reusable($0) == true }
    }

    // A connected peripheral can still be unresponsive. Check every lamp in
    // parallel before creating any write batches. Never fail over after dispatch.
    @MainActor private func checkLinks(_ ids: Set<UUID>) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            for id in ids {
                group.addTask { @MainActor in
                    guard !self.stopping, !Task.isCancelled, let worker = self.workers[id],
                          !worker.busy, worker.reusable(id), let device = worker.device,
                          let power = worker.cachedPower else { return false }
                    return await withCheckedContinuation { result in
                        worker.pendingResult = result
                        worker.idleTimer?.cancel()
                        worker.enter(.probing, "Checking Bluetooth power…", seconds: 1.5)
                        device.readValue(for: power)
                    }
                }
            }
            var passed = true
            for await ok in group { if !ok { passed = false } }
            return passed
        }
    }

    var matched: Bool { LampLinks.saved.complete(for: bulbs.map(\.id)) }

    // Discovery only. Never read protected values or change a lamp on activation.
    func setForeground(_ active: Bool, keepReady: Bool = false) {
        foreground = active
        for worker in workers.values {
            worker.foreground = active
            if !active && worker.pendingResult == nil {
                if keepReady, worker.stage == .idle, let id = worker.device?.identifier, worker.reusable(id) {
                    worker.retainConnection()
                    continue
                }
                worker.preparing = false
                worker.releaseConnection()
                worker.stage = .idle
            }
        }
        if active { prepareConnections() }
    }

    func prepareConnections(id: String = "all") {
        guard !throughPC, foreground, !busy, CBManager.authorization == .allowedAlways else { return }
        for bulb in bulbs where bulb.network == nil && (id == "all" || id == bulb.id.uuidString) {
            let worker = workers[bulb.id] ?? HueController()
            workers[bulb.id] = worker
            worker.connectionOwner = self
            guard !worker.busy, worker.device == nil else { continue }
            worker.foreground = true
            worker.preparing = true
            worker.begin(Nearby(id: bulb.id, name: bulb.name, signal: nil), power: nil)
        }
    }

    private func closeWarmConnections() {
        for worker in workers.values { worker.releaseConnection() }
        workers.removeAll()
    }

    func scan() {
        guard !throughPC, !busy else { return }
        closeWarmConnections()
        nearby = []
        begin(nil, power: nil)
    }

    func add(_ item: Nearby) {
        guard stage == .scanning || !busy else { return }
        begin(item, power: nil)
    }

    func control(_ bulb: Bulb, _ power: Bool?) {
        guard !busy else { return }
        workers.removeValue(forKey: bulb.id)?.releaseConnection()
        begin(Nearby(id: bulb.id, name: bulb.name, signal: nil), power: power)
    }

    func edit(_ bulb: Bulb, name: String?, room: String? = nil) {
        guard !throughPC, !busy, let index = bulbs.firstIndex(where: { $0.id == bulb.id }) else { return }
        var updated = bulbs
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { report("Enter a name."); return }
            updated[index].name = trimmed
            if let room {
                let value = room.trimmingCharacters(in: .whitespacesAndNewlines)
                updated[index].room = value.isEmpty ? nil : value
            }
        } else {
            workers.removeValue(forKey: bulb.id)?.releaseConnection()
            updated.remove(at: index)
        }
        do {
            try Bulb.save(updated)
            if name == nil { activeScene = nil }
            bulbs = updated
            WidgetStatus.update(failed: false)
            if name == nil, let link = bulb.network, link.kind == .home { LightToken.remove(link) }
            report(name == nil ? "Removed from Atlas." : "Lamp saved.")
        } catch { report("Couldn’t update saved lights.") }
    }

    func dismissMessage() { if !busy { message = "" } }

    func cancel() {
        edits = EditQueue()
        pendingLevel = nil
        guard running else {
            if stage != .idle { finish("Stopped. The last confirmed state is unchanged.") }
            return
        }
        stopping = true
        for job in networkJobs.values { job.cancel() }
        // Disarm every barrier before finishing any worker, since removing one
        // participant can otherwise release the remaining writes.
        for worker in workers.values {
            worker.batch?.cancel()
            worker.toneBatch?.cancel()
            worker.levelBatch?.cancel()
        }
        for worker in workers.values where worker.pendingResult != nil {
            worker.finish("Stopped")
        }
    }

    private func begin(_ item: Nearby?, power: Bool?) {
        readPower = nil
        readTone = nil
        readLevel = nil
        target = item
        desired = power
        retried = false
        if let item {
            Diagnostics.log("BLE selected \(item.id.uuidString.suffix(4)), requested \(power.map { $0 ? "on" : "off" } ?? "read")")
        }
        if let item, let device, reusable(item.id), let power = cachedPower {
            idleTimer?.cancel()
            Diagnostics.log("BLE reusing connection \(item.id.uuidString.suffix(4))")
            if request == nil, let desired { prepareWrite(device, power, desired) }
            else {
                enter(.reading, "Reading current power…")
                device.readValue(for: power)
            }
        } else if stage == .scanning && central?.state == .poweredOn {
            central?.stopScan()
            startOperation()
        } else { releaseConnection(); startCentral() }
    }

    private func report(_ text: String) {
        message = text
        Diagnostics.log("BLE \(text)")
    }

    private func enter(_ next: Stage, _ text: String, seconds: Double = 10) {
        deadline?.cancel()
        stage = next
        report(text)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.stage == next else { return }
            switch next {
            case .retry: self.startCentral()
            case .scanning where !self.nearby.isEmpty: self.finish("Choose a bulb to pair.")
            case .scanning: self.fail("No new Hue bulbs found. " + self.rangeHint)
            case .starting: self.fail("Bluetooth didn’t start. Check Bluetooth permissions in Settings.")
            default: self.fail("Timed out while \(next). " + self.rangeHint)
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (preparing ? min(seconds, 5) : (pendingResult == nil ? seconds : min(seconds, 3.5))), execute: work)
    }

    private func startCentral() {
        enter(.starting, "Checking Bluetooth…", seconds: 30)
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func releaseConnection() {
        if cachedPower != nil { connectionOwner?.objectWillChange.send() }
        deadline?.cancel()
        idleTimer?.cancel()
        idleTimer = nil
        statusPending = false
        capturedLevel = nil
        cachedPower = nil
        controls = nil
        setting = nil
        device?.delegate = nil
        central?.delegate = nil
        if central?.state == .poweredOn {
            central?.stopScan()
            if let device { central?.cancelPeripheralConnection(device) }
        }
        device = nil
        central = nil
    }

    private func finish(_ text: String, confirmed: Bool = false, superseded: Bool = false) {
        if stage == .probing {
            let result = pendingResult
            pendingResult = nil
            if confirmed { retainConnection() } else { releaseConnection() }
            stage = .idle
            Diagnostics.log("BLE probe: " + text)
            result?.resume(returning: confirmed)
            return
        }
        if preparing {
            preparing = false
            releaseConnection()
            stage = .idle
            Diagnostics.log("BLE preparation ended: \(text)")
            return
        }
        if !confirmed, let target, let readPower {
            do { try persist(target, on: readPower, tone: readTone, level: readLevel) }
            catch { Diagnostics.log("Partial confirmation could not be saved") }
        }
        if let target {
            batch?.finished(target.id)
            toneBatch?.finished(target.id)
            levelBatch?.finished(target.id)
        }
        toneBatch = nil
        levelBatch = nil
        capturing = false
        batch = nil
        request = nil
        setting = nil
        if (confirmed || superseded) && pendingResult != nil && cachedPower != nil {
            retainConnection()
        } else { releaseConnection() }
        stage = .idle
        report(text)
        operationTimeout?.cancel()
        operationTimeout = nil
        let result = pendingResult
        pendingResult = nil
        if confirmed && result == nil { WidgetStatus.update(failed: false) }
        result?.resume(returning: confirmed)
    }

    private func retainConnection() {
        connectionOwner?.objectWillChange.send()
        deadline?.cancel()
        idleTimer?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.stage == .idle else { return }
            self.releaseConnection()
        }
        idleTimer = expiry
        reuseUntil = .now() + (foreground ? 60 : 20)
        DispatchQueue.main.asyncAfter(deadline: reuseUntil, execute: expiry)
    }

    private func fail(_ text: String) {
        if preparing || stage == .probing { finish(text); return }
        guard !retried else { finish(text); return }
        if let target {
            batch?.reconnecting(target.id)
            toneBatch?.reconnecting(target.id)
            levelBatch?.reconnecting(target.id)
        }
        retried = true
        releaseConnection()
        enter(.retry, text + " Retrying once…", seconds: 1)
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central else { return }
        if stage == .idle { releaseConnection(); return }
        Diagnostics.log("BLE manager state \(manager.state.rawValue)")
        switch manager.state {
        case .poweredOn: if stage == .starting { startOperation() }
        case .poweredOff: finish(Self.bluetoothOff)
        case .unauthorized: finish(denied)
        case .unsupported: finish("Bluetooth Low Energy isn’t supported on this device.")
        case .resetting: fail("Bluetooth is restarting.")
        case .unknown: break
        @unknown default: finish("Bluetooth is unavailable.")
        }
    }

    private func startOperation() {
        guard let central else { return }
        if let target {
            guard let peripheral = central.retrievePeripherals(withIdentifiers: [target.id]).first else {
                finish("iOS no longer recognizes this bulb. Remove it from Atlas and scan again.")
                return
            }
            device = peripheral
            peripheral.delegate = self
            enter(.connecting, "Connecting to \(target.name)…", seconds: 12)
            central.connect(peripheral)
        } else {
            enter(.scanning, "Looking for Hue bulbs…", seconds: 12)
            for p in central.retrieveConnectedPeripherals(withServices: [serviceID]) {
                found(p, name: p.name, signal: nil)
            }
            central.scanForPeripherals(withServices: [advertised, serviceID])
        }
    }

    func centralManager(_ manager: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard manager === central, stage == .scanning else { return }
        let ids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        Diagnostics.log("BLE advertised \(ids.map(\.uuidString))")
        found(peripheral, name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
              signal: RSSI.intValue == 127 ? nil : RSSI.intValue)
    }

    private func found(_ peripheral: CBPeripheral, name: String?, signal: Int?) {
        guard !bulbs.contains(where: { $0.id == peripheral.identifier }), !nearby.contains(where: { $0.id == peripheral.identifier }) else { return }
        nearby.append(Nearby(id: peripheral.identifier, name: name ?? "Hue bulb", signal: signal))
        Diagnostics.log("BLE found \(peripheral.identifier.uuidString.suffix(4))")
    }

    func centralManager(_ manager: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard manager === central, peripheral === device, stage == .connecting else { return }
        enter(.services, "Checking the Hue light service…")
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard manager === central, peripheral === device else { return }
        problem(error, fallback: "Couldn’t connect.")
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard manager === central, peripheral === device else { return }
        if stage == .idle { releaseConnection(); return }
        problem(error, fallback: "Bulb disconnected.")
    }

    private func problem(_ error: Error?, fallback: String) {
        if let error = error as NSError? {
            Diagnostics.log("BLE \(stage) \(error.domain) \(error.code) \(error.localizedDescription)")
            if error.domain == CBATTErrorDomain && [5, 8, 12, 15].contains(error.code)
                || error.domain == CBErrorDomain && [14, 15].contains(error.code) {
                finish(pairingHint)
                return
            }
        }
        fail(fallback + " " + rangeHint)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === device, stage == .services else { return }
        if let error { problem(error, fallback: "Service discovery failed."); return }
        guard let service = p.services?.first(where: { $0.uuid == serviceID }) else {
            finish("No Hue light service found. Try another bulb."); return
        }
        Diagnostics.log("BLE service \(service.uuid.uuidString)")
        enter(.characteristic, "Checking power controls…")
        p.discoverCharacteristics([powerID, levelID, whiteID, xyID, statusID], for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === device, stage == .characteristic else { return }
        if let error { problem(error, fallback: "Power discovery failed."); return }
        guard let power = service.characteristics?.first(where: { $0.uuid == powerID }) else {
            finish("This bulb doesn’t expose the expected power control."); return
        }
        Diagnostics.log("BLE power \(power.uuid.uuidString) properties \(power.properties.rawValue)")
        guard power.properties.contains(.read), power.properties.contains(.write) else {
            finish("This bulb doesn’t support confirmed power reads and writes."); return
        }
        func supports(_ id: CBUUID) -> Bool {
            service.characteristics?.contains {
                $0.uuid == id && $0.properties.contains([.read, .write])
            } ?? false
        }
        let detected = LampControls(brightness: supports(levelID), temperature: supports(whiteID), color: supports(xyID))
        controls = detected
        Diagnostics.log("BLE controls: \(detected.summary)")
        cachedPower = power
        if preparing {
            preparing = false
            stage = .idle
            retainConnection()
            Diagnostics.log("BLE ready before first command")
            return
        }
        // A protected read lets iOS negotiate encryption and present its pairing sheet.
        enter(.reading, "Reading power. Tap Pair if prompted.", seconds: 30)
        p.readValue(for: power)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor power: CBCharacteristic, error: Error?) {
        if p === device, stage == .probing, power === cachedPower {
            let ok = error == nil && HueStatus.power(power.value, combined: false) != nil
            finish(ok ? "Power readable" : "Power unavailable", confirmed: ok)
            return
        }
        if p === device, stage == .settingRead, power === setting {
            verifySetting(p, power, error)
            return
        }
        if p === device, stage == .snapshot, power === setting, let target {
            receiveSnapshot(p, power, target, error)
            return
        }
        guard p === device, stage == .reading || stage == .verifying, let target,
              power.uuid == (statusPending ? statusID : powerID) else { return }
        if let error { problem(error, fallback: "Couldn’t read power."); return }
        let combined = statusPending
        statusPending = false
        guard let on = HueStatus.power(power.value, combined: combined) else {
            let bytes = power.value.map { String(describing: Array($0.prefix(32))) } ?? "nil"
            Diagnostics.log("BLE \(p.identifier.uuidString.suffix(4)) \(stage) unexpected \(power.uuid.uuidString) bytes \(bytes)")
            if !combined, let status = readable(statusID) {
                statusPending = true
                p.readValue(for: status)
            } else {
                fail("Power unconfirmed. Close Hue and try again.")
            }
            return
        }
        Diagnostics.log("BLE \(p.identifier.uuidString.suffix(4)) \(stage) power \(on) combined=\(combined)")
        readPower = on
        // Capture exits before any path that can change the bulb.
        if capturing {
            if on && readable(levelID) != nil { readSnapshot(p, levelID) }
            else if on { savePower(target, on: true) }
            else { savePower(target, on: false) }
            return
        }
        // Avoid powering up a lamp when we already know the requested look cannot be applied.
        if let request, let controls, !controls.supports(request, fields: fields) {
            finish("Unsupported setting. Available: " + controls.summary)
            return
        }
        if pendingResult != nil && desired == nil {
            guard let batch, let control = cachedPower else { finish("Missing power command."); return }
            enter(.waiting, "Checking lights…")
            batch.readyToToggle(target.id, isOn: on) { [weak self] destination in
                guard let self, self.device === p, self.stage == .waiting else { return }
                self.desired = destination
                if destination != on {
                    self.sendPower(p, control, destination)
                } else {
                    // Keep persistence off the dispatch path for the other lamps.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.device === p, self.stage == .waiting else { return }
                        self.savePower(target, on: on)
                    }
                }
            }
            return
        }
        if let desired {
            switch HueStatus.powerStep(requested: desired, observed: on, verifying: stage == .verifying,
                                       hasLook: request != nil) {
            case .write:
                prepareWrite(p, cachedPower ?? power, desired)
                return
            case .mismatch:
                fail("The bulb didn’t confirm the change.")
                return
            case .proceed: break
            }
        }
        if let request {
            batch?.finished(target.id)
            if !fields.contains(.tone) { toneBatch?.finished(target.id) }
            writeSetting(p, look: request, level: !fields.contains(.tone))
            return
        }
        savePower(target, on: on)
    }

    private func readable(_ id: CBUUID) -> CBCharacteristic? {
        cachedPower?.service?.characteristics?.first { $0.uuid == id && $0.properties.contains(.read) }
    }

    private func readSnapshot(_ p: CBPeripheral, _ id: CBUUID) {
        guard let value = readable(id) else { finish("Cannot read this bulb’s scene settings."); return }
        setting = value
        enter(.snapshot, "Reading Hue scene…")
        p.readValue(for: value)
    }

    private func receiveSnapshot(_ p: CBPeripheral, _ value: CBCharacteristic, _ target: Nearby, _ error: Error?) {
        if let error { problem(error, fallback: "Couldn’t read scene."); return }
        guard let data = value.value else { fail("Missing scene data."); return }
        Diagnostics.log("BLE snapshot \(p.identifier.uuidString.suffix(4)) \(value.uuid.uuidString) \(Array(data.prefix(8)))")
        if value.uuid == levelID {
            guard data.count == 1, let level = data.first, (1...254).contains(level) else {
                fail("Brightness unconfirmed."); return
            }
            capturedLevel = level
            readLevel = Double(level) / 2.54
            if readable(whiteID) == nil && readable(xyID) == nil {
                request = LightLook(brightness: Double(level) / 2.54)
                fields = .level
                savePower(target, on: true)
            } else {
                readSnapshot(p, readable(whiteID) == nil ? xyID : whiteID)
            }
            return
        }
        if value.uuid == whiteID, data == Data([255, 255]) {
            readSnapshot(p, xyID)
            return
        }
        guard data.count == (value.uuid == xyID ? 4 : 2), let level = capturedLevel,
              let look = HueStatus.capture(level: level, tone: data) else {
            fail("Color unconfirmed. Wait for the scene to settle."); return
        }
        request = look
        fields = .both
        savePower(target, on: true)
    }

    private func savePower(_ target: Nearby, on: Bool) {
        do {
            try persist(target, on: on, tone: fields.contains(.tone) ? request : nil,
                        level: fields.contains(.level) ? request?.brightness : nil)
            unreachable.remove(target.id)
            finish(on ? "Bulb confirmed on." : "Bulb confirmed off.", confirmed: true)
        } catch { finish("Power was read, but shared storage is unavailable.") }
    }

    private func persist(_ target: Nearby, on: Bool, tone: LightLook?, level: Double?) throws {
        var current = Bulb.loadAll()
        let previous = current.first { $0.id == target.id }
        var confirmed = Bulb(id: target.id, name: target.name, isOn: on, confirmed: Date(),
                             look: previous?.look, confirmedBrightness: previous?.brightness,
                             room: previous?.room, controls: controls ?? previous?.controls)
        confirmed.applyConfirmed(tone: tone, level: level)
        if let index = current.firstIndex(where: { $0.id == confirmed.id }) {
            current[index] = confirmed
        } else { current.append(confirmed) }
        try Bulb.save(current)
        activeScene = nil
        bulbs = current
        nearby.removeAll { $0.id == confirmed.id }
    }

    private func writeSetting(_ p: CBPeripheral, look: LightLook, level: Bool) {
        let id = level ? levelID : (look.white ? whiteID : xyID)
        guard let characteristic = cachedPower?.service?.characteristics?.first(where: { $0.uuid == id }),
              characteristic.properties.contains([.write, .read]) else {
            finish("This bulb doesn’t support the selected setting.")
            return
        }
        setting = characteristic
        adjustingLevel = level
        let bytes = level ? look.level : look.tone
        Diagnostics.log("BLE write \(id.uuidString) \(Array(bytes))")
        guard let gate = level ? levelBatch : toneBatch else { finish("Missing lighting group."); return }
        verificationAttempt = 0
        enter(.waiting, "Ready to adjust…")
        gate.ready(p.identifier) { [weak self] in
            guard let self, self.device === p, self.setting === characteristic, self.stage == .waiting else { return }
            self.stage = .settingWrite
            p.writeValue(bytes, for: characteristic, type: .withResponse)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stage == .settingWrite, self.setting === characteristic else { return }
                self.enter(.settingWrite, "Adjusting…")
            }
        }
    }

    private func verifySetting(_ p: CBPeripheral, _ characteristic: CBCharacteristic, _ error: Error?) {
        if let error { problem(error, fallback: "Couldn’t read the new setting."); return }
        guard let request, let target, let data = characteristic.value else {
            finish("No color response from bulb."); return
        }
        Diagnostics.log("BLE read \(characteristic.uuid.uuidString) \(Array(data))")
        guard request.accepts(data, levelOnly: adjustingLevel) else {
            // A newer drag supersedes this sample. Carry the still-unconfirmed fields
            // forward and keep the connection, without publishing the stale reading.
            if let owner = editOwner, let id = owner.editingID,
               owner.edits.supersede(id: id, previous: request, fields: fields) {
                finish("Newer adjustment queued", superseded: true)
                return
            }
            // Some lamps report the previous value while fading. Only wait on mismatch.
            if verificationAttempt < 3 {
                verificationAttempt += 1
                let delay = [0.06, 0.12, 0.24][verificationAttempt - 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.stage == .settingRead, self.setting === characteristic else { return }
                    p.readValue(for: characteristic)
                }
            } else { fail("The bulb didn’t confirm the requested setting.") }
            return
        }
        if adjustingLevel { readLevel = request.brightness } else { readTone = request }
        if adjustingLevel || !fields.contains(.level) { savePower(target, on: true) }
        else { writeSetting(p, look: request, level: true) }
    }

    private func prepareWrite(_ p: CBPeripheral, _ power: CBCharacteristic, _ on: Bool) {
        guard let batch else { finish("Missing power command."); return }
        enter(.waiting, "Ready to switch…")
        batch.ready(p.identifier) { [weak self] in
            self?.sendPower(p, power, on)
        }
    }

    private func sendPower(_ p: CBPeripheral, _ power: CBCharacteristic, _ on: Bool) {
        guard device === p, stage == .waiting else { return }
        readPower = nil
        stage = .writing
        p.writeValue(Data([on ? 1 : 0]), for: power, type: .withResponse)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.device === p, self.stage == .writing else { return }
            self.enter(.writing, on ? "Turning on…" : "Turning off…")
        }
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard p === device, invalidatedServices.contains(where: { $0.uuid == serviceID }) else { return }
        if stage == .idle { releaseConnection() }
        else { fail("The bulb changed its Bluetooth services.") }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor power: CBCharacteristic, error: Error?) {
        if p === device, stage == .settingWrite, power === setting {
            if let error { problem(error, fallback: "Couldn’t apply the setting."); return }
            enter(.settingRead, "Confirming the new setting…")
            p.readValue(for: power)
            return
        }
        guard p === device, power.uuid == powerID, stage == .writing else { return }
        if let error { problem(error, fallback: "Couldn’t change power."); return }
        enter(.verifying, "Confirming power with the bulb…")
        p.readValue(for: power)
    }
}

extension HueController {
    @MainActor
    func addNetwork(_ link: NetworkLight, name: String, token: String) async throws {
        guard !throughPC, !busy, link.valid, !bulbs.contains(where: { $0.network == link }) else { throw LinkError.address }
        let reading = try await NetworkClient(light: link, token: token).read()
        try Task.checkCancellation()
        var updated = Bulb.loadAll()
        guard !busy, !updated.contains(where: { $0.network == link }) else { throw LinkError.address }
        var bulb = Bulb(id: UUID(), name: name, isOn: reading.on, confirmed: Date(), network: link)
        bulb.apply(reading)
        updated.append(bulb)
        if link.kind == .home { try LightToken.save(token, for: link) }
        do { try Bulb.save(updated) }
        catch {
            if link.kind == .home { LightToken.remove(link) }
            throw error
        }
        activeScene = nil
        bulbs = updated
        WidgetStatus.update(failed: false)
    }

    @MainActor
    private func runNetwork(_ link: NetworkLight, bulb: Bulb, command: PowerAction,
                            look: LightLook?, fields: LookFields, capture: Bool, gate: PowerBatch) async -> String? {
        let job = Task { @MainActor () throws -> NetworkReading in
            let client = NetworkClient(light: link)
            let state = try await client.read()
            try Task.checkCancellation()
            if capture { return state }
            var destination: Bool?
            if command == .toggle {
                gate.readyToToggle(bulb.id, isOn: state.on) { destination = $0 }
            } else {
                gate.ready(bulb.id) { destination = command == .on }
            }
            while destination == nil { try await Task.sleep(for: .milliseconds(10)) }
            try Task.checkCancellation()
            return try await client.apply(destination == true, look: look, fields: fields, previous: state)
        }
        networkJobs[bulb.id] = job
        defer { networkJobs[bulb.id] = nil; gate.finished(bulb.id) }
        do {
            let result = try await job.value
            guard !stopping else { return "Stopped" }
            var updated = Bulb.loadAll()
            guard let index = updated.firstIndex(where: { $0.id == bulb.id }) else { throw LinkError.address }
            updated[index].apply(result)
            try Bulb.save(updated)
            unreachable.remove(bulb.id)
            return nil
        } catch {
            if !stopping { unreachable.insert(bulb.id) }
            return bulb.name + " — " + ((error as? LinkError)?.rawValue ?? "Check network access.")
        }
    }
}

private extension Bulb {
    mutating func apply(_ reading: NetworkReading) {
        confirmed = Date()
        isOn = reading.on
        controls = reading.controls
        look = reading.tone
        confirmedBrightness = reading.level
        toneOnly = reading.level == nil
    }
}

extension HueController {
    func configurePC(_ host: String) {
        remoteRevision += 1
        desktopHost = host
        bulbs = []
        desktop = nil
        activeScene = nil
        remoteIDs = [:]
        unreachable = []
        offline = false
        message = ""
    }

    @MainActor func applySnapshot(_ snapshot: DesktopState) throws {
        var mapping = LampLinks.saved
        let local = HueController.shared.bulbs
        var ids: [UUID: String] = [:]
        var missing = Set<UUID>()
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let updated = try snapshot.lamps.map { lamp -> Bulb in
            guard let id = mapping.identity(lamp.id), ids[id] == nil else { throw LinkError.response }
            ids[id] = lamp.id
            if lamp.failed || lamp.on == nil { missing.insert(id) }
            let direct = local.first { $0.id == id }
            let previous = bulbs.first { $0.id == id }
            let seen = lamp.seen.flatMap { parser.date(from: $0) } ?? previous?.confirmed ?? Date()
            return Bulb(id: id, name: direct?.name ?? lamp.name, isOn: lamp.on == true, confirmed: seen,
                        look: lamp.look, confirmedBrightness: lamp.level.map { Double($0) },
                        room: direct?.room, controls: direct?.controls)
        }
        mapping.lastPC = snapshot.lamps.map(\.id)
        if mapping.lastPC != LampLinks.saved.lastPC { LampLinks.saved = mapping }
        remoteIDs = ids
        bulbs = updated.sorted { a,b in
            (local.firstIndex { $0.id == a.id } ?? local.count) < (local.firstIndex { $0.id == b.id } ?? local.count)
        }
        desktop = snapshot
        unreachable = missing
        offline = false
        activeScene = missing.isEmpty ? SceneMatch.resolve(SceneMatch.readings(bulbs)) : nil
    }

    @discardableResult @MainActor func pollPC(refresh: Bool, forCommand: Bool = false) async -> Bool {
        guard let host = desktopHost, !busy, !draining || forCommand else { return false }
        guard let key = DesktopClient.savedKey(for: host) else { offline = true; return false }
        if forCommand { running = true }
        defer { if forCommand { running = false } }
        remoteRevision += 1
        let started = remoteRevision
        do {
            let read = refresh || offline || desktop == nil
            let state = try await DesktopClient.send(DesktopRequest(action: read ? "refresh" : "list"), host: host, key: key)
            guard !Task.isCancelled, started == remoteRevision else { return false }
            try applySnapshot(state)
            return !read || state.message.hasSuffix(" confirmed")
        } catch {
            guard !Task.isCancelled, started == remoteRevision else { return false }
            offline = true
            activeScene = nil
            unreachable = Set(bulbs.map(\.id))
            return false
        }
    }

    @MainActor private func runDesktop(_ action: PowerAction, selected: [Bulb], plan: [UUID: SceneLamp],
                                       looks: [UUID: LightLook], changes: LookFields,
                                       scene: LightScene?, sceneKey: String?, capture: Bool) async -> Bool {
        if action == .toggle && selected.contains(where: { unreachable.contains($0.id) }) {
            message = "Couldn’t confirm power. Refresh or choose On or Off."
            WidgetStatus.update(failed: true)
            return false
        }
        let power = action == .toggle ? !selected.contains(where: \.isOn) : action == .on
        var values: [String: DesktopRequest.Change] = [:]
        for bulb in selected {
            guard let address = remoteIDs[bulb.id] else { return false }
            let lamp = plan[bulb.id]
            let on = lamp?.on ?? power
            let fields = lamp?.fields ?? changes
            let setting = lamp?.settings ?? looks[bulb.id]
            values[address] = DesktopRequest.Change(power: on,
                level: on && fields.contains(.level) ? setting.map { max(1,min(100,Int($0.brightness.rounded()))) } : nil,
                tone: on && fields.contains(.tone) ? setting?.tone : nil)
        }
        let request = capture ? DesktopRequest(action: "refresh", target: selected.count == 1 ? values.keys.first : nil)
                              : DesktopRequest(action: "apply", changes: values)
        let applied = scene.map { (sceneKey ?? $0.id.uuidString, $0.name) }
        return await performPC(request, count: selected.count, applied: applied)
    }

    @discardableResult @MainActor func applySavedPC(_ name: String, to id: UUID? = nil) async -> Bool {
        let address = id.flatMap { remoteIDs[$0] }
        guard desktop?.scenes.contains(name) == true, id == nil || address != nil else { return false }
        return await performPC(DesktopRequest(action: "scene", target: address, scene: name),
                            count: id == nil ? bulbs.count : 1, applied: ("pc-" + name, name))
    }

    @MainActor func performPC(_ request: DesktopRequest, count: Int, applied: (String,String)? = nil, allowFallback: Bool = true) async -> Bool {
        // Named scenes belong to the controller that advertised them.
        let destination = request.action == "scene" ? desktop?.contactedHost : desktopHost
        guard !busy, let host = destination, let key = DesktopClient.savedKey(for: host) else { return false }
        remoteRevision += 1
        running = true
        stopping = false
        confirmedCount = 0
        message = "Contacting controller…"
        defer { running = false; stopping = false }
        do {
            let result = try await DesktopClient.send(request, host: host, key: key, allowFallback: allowFallback)
            try applySnapshot(result)
            publishActions()
            confirmedCount = Int(result.message.split(separator: " ").first ?? "") ?? 0
            // Windows stores the subset selected when a scene was saved.
            let expected = request.action == "scene" && request.target == nil ? confirmedCount : count
            let ok = expected > 0 && expected <= count && result.message == "\(expected) of \(expected) confirmed"
            if ok && expected == bulbs.count, let applied {
                activeScene = SceneMatch.resolve(SceneMatch.readings(bulbs), applied: applied)
            }
            message = result.message
            WidgetStatus.update(failed: !ok)
            if !ok { edits = EditQueue() }
            return ok
        } catch {
            offline = true
            activeScene = nil
            edits = EditQueue()
            unreachable = Set(bulbs.map(\.id))
            WidgetStatus.update(failed: true)
            message = "Controller didn’t confirm. Refresh before repeating a change."
            return false
        }
    }
}

extension HueController {
    @MainActor func publishActions() {
        let host = UserDefaults.standard.string(forKey: "desktopAddress") ?? ""
        let linked = LampLinks.saved.complete(for: Self.shared.bulbs.map(\.id))
        let preference = RouteChoice.saved
        let direct = preference == .phone && (Self.shared.bluetoothReady() || Self.shared.bulbs.contains { $0.network != nil })
        let usePC = preference.usesPC(host: host, offline: offline, linked: linked, bluetoothReady: direct)
        if usePC && (desktop == nil || desktopHost != host) { return }
        let catalog = usePC ? ActionCatalog(targets: bulbs.map {
            .init(id: $0.id, name: $0.name, room: $0.room)
        }, pcScenes: desktop?.scenes ?? []) : nil
        do {
            if try ActionCatalog.publish(catalog) {
                WidgetCenter.shared.reloadTimelines(ofKind: "LightSwitch")
                LightShortcuts.updateAppShortcutParameters()
            }
        } catch { Diagnostics.log("Could not update action catalog") }
    }

    // Decide whether to fall back using a read before the action. Once a write
    // starts, uncertainty about its reply must never cause a second write.
    @MainActor static func forAction(refresh: Bool = false, pcOnly: Bool = false,
                                     targets: (([Bulb]) -> Set<UUID>)? = nil) async throws -> HueController {
        let phone = shared, remote = pc
        guard !phone.busy, !remote.busy, !phone.draining, !remote.draining else {
            throw SwitchFailure(errorDescription: "Lights are busy. Try again.")
        }
        let host = UserDefaults.standard.string(forKey: "desktopAddress") ?? ""
        let choice = RouteChoice.saved
        let ready = !pcOnly && (phone.bluetoothReady(for: targets?(phone.bulbs)) || (choice == .phone && phone.bulbs.contains { $0.network != nil }))
        guard choice.usesPC(host: host, offline: false, linked: phone.matched, bluetoothReady: ready) else {
            remote.publishActions()
            return phone
        }
        guard let key = DesktopClient.savedKey(for: host) else {
            throw SwitchFailure(errorDescription: "Unlock your iPhone and check the controller connection in Atlas.")
        }
        if remote.desktopHost != host { remote.configurePC(host) }
        remote.remoteRevision += 1
        let revision = remote.remoteRevision
        remote.running = true
        remote.message = "Checking controller…"
        defer {
            remote.running = false
            remote.message = ""
        }
        let snapshot = try? await DesktopClient.send(DesktopRequest(action: refresh ? "refresh" : "list"), host: host, key: key)
        try Task.checkCancellation()
        guard revision == remote.remoteRevision, host == UserDefaults.standard.string(forKey: "desktopAddress"),
              choice == RouteChoice.saved, !phone.busy, !phone.draining else {
            throw SwitchFailure(errorDescription: "Connection changed. Try again.")
        }
        if let snapshot {
            try remote.applySnapshot(snapshot)
            remote.publishActions()
            if refresh && !snapshot.message.hasSuffix(" confirmed") {
                WidgetStatus.update(failed: true)
                throw SwitchFailure(errorDescription: "Couldn’t confirm light power. Refresh in Atlas.")
            }
            return remote
        }
        remote.offline = true
        remote.unreachable = Set(remote.bulbs.map(\.id))
        remote.activeScene = nil
        remote.publishActions()
        let linked = LampLinks.saved.complete(for: phone.bulbs.map(\.id))
        guard !pcOnly, !choice.usesPC(host: host, offline: true, linked: linked) else {
            WidgetStatus.update(failed: true)
            throw SwitchFailure(errorDescription: "Controller unavailable. Check sharing and your connection in Atlas.")
        }
        return phone
    }
}
