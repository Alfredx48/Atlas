import CoreBluetooth
import Combine
import Foundation

struct Nearby: Identifiable {
    let id: UUID
    let name: String
    let signal: Int?
}

// UI actions, deadlines and CoreBluetooth delegate callbacks all run on the main queue.
final class HueController: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = HueController()
    private var widgetResult: CheckedContinuation<Bool, Never>?
    private var widgetTimeout: DispatchWorkItem?

    @MainActor
    func switchFromWidget(_ identifier: String) async -> Bool {
        guard !busy, let bulb, bulb.id.uuidString == identifier else {
            Diagnostics.log("Intent skipped because bulb changed or Bluetooth is busy")
            return false
        }
        return await withCheckedContinuation { result in
            widgetResult = result
            let timeout = DispatchWorkItem { [weak self] in
                self?.finish("Widget timed out. Check power in the app.")
            }
            widgetTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: timeout)
            control(nil)
        }
    }

    private let advertised = CBUUID(string: "FE0F")
    private let serviceID = CBUUID(string: "932c32bd-0000-47a2-835a-a8d455b859dd")
    private let powerID = CBUUID(string: "932c32bd-0002-47a2-835a-a8d455b859dd")
    private let rangeHint = "Check wall power, move closer and close Hue. Another app may be using the bulb."
    private let pairingHint = "Pairing was declined or unavailable. Stay close, try again and tap Pair if asked."
    private let denied = "Bluetooth access denied. Allow Light Switch in Settings → Privacy & Security → Bluetooth."

    enum Stage { case idle, starting, scanning, connecting, services, characteristic, reading, writing, verifying, retry }
    @Published private(set) var stage: Stage = .idle
    @Published private(set) var bulb = Bulb.load()
    @Published private(set) var nearby: [Nearby] = []
    @Published private(set) var message = ""
    var busy: Bool { stage != .idle }

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    private var deadline: DispatchWorkItem?
    private var target: Nearby?
    private var desired: Bool?
    private var retried = false

    func scan() {
        guard !busy else { return }
        nearby = []
        begin(nil, power: nil)
    }

    func add(_ item: Nearby) {
        guard stage == .scanning || !busy else { return }
        begin(item, power: nil)
    }

    func control(_ power: Bool?) {
        guard !busy, let bulb else { return }
        begin(Nearby(id: bulb.id, name: bulb.name, signal: nil), power: power)
    }

    func forget() {
        guard !busy else { return }
        do {
            try FileManager.default.removeItem(at: Bulb.file)
            bulb = nil
            nearby = []
            WidgetStatus.update(failed: false)
            report("Removed from Light Switch.")
        } catch { report("Couldn’t remove the saved bulb.") }
    }

    func cancel() { finish("Stopped. The last confirmed state is unchanged.") }

    private func begin(_ item: Nearby?, power: Bool?) {
        target = item
        desired = power
        retried = false
        if let item {
            Diagnostics.log("BLE selected \(item.id.uuidString.suffix(4)), requested \(power.map { $0 ? "on" : "off" } ?? "read")")
        }
        if central?.state == .poweredOn {
            central?.stopScan()
            startOperation()
        } else { startCentral() }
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
            case .scanning: self.fail("No Hue bulbs found. " + self.rangeHint)
            case .starting: self.fail("Bluetooth didn’t start. Check Bluetooth permissions in Settings.")
            default: self.fail("Timed out while \(next). " + self.rangeHint)
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (widgetResult == nil ? seconds : min(seconds, 3.5)), execute: work)
    }

    private func startCentral() {
        enter(.starting, "Checking Bluetooth…", seconds: 30)
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func releaseConnection() {
        deadline?.cancel()
        device?.delegate = nil
        central?.delegate = nil
        if central?.state == .poweredOn {
            central?.stopScan()
            if let device { central?.cancelPeripheralConnection(device) }
        }
        device = nil
        central = nil
    }

    private func finish(_ text: String, confirmed: Bool = false) {
        releaseConnection()
        stage = .idle
        report(text)
        widgetTimeout?.cancel()
        widgetTimeout = nil
        let result = widgetResult
        widgetResult = nil
        if confirmed && result == nil { WidgetStatus.update(failed: false) }
        result?.resume(returning: confirmed)
    }

    private func fail(_ text: String) {
        guard !retried else { finish(text); return }
        retried = true
        releaseConnection()
        enter(.retry, text + " Retrying once…", seconds: 1)
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central else { return }
        Diagnostics.log("BLE manager state \(manager.state.rawValue)")
        switch manager.state {
        case .poweredOn: if stage == .starting { startOperation() }
        case .poweredOff: finish("Bluetooth is off. Turn it on in Settings → Bluetooth.")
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
                finish("iOS no longer recognizes this bulb. Remove it from Light Switch and scan again.")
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
        guard !nearby.contains(where: { $0.id == peripheral.identifier }) else { return }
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
        p.discoverCharacteristics([powerID], for: service)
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
        // A protected read lets iOS negotiate encryption and present its pairing sheet.
        enter(.reading, "Reading power. Tap Pair if prompted.", seconds: 30)
        p.readValue(for: power)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor power: CBCharacteristic, error: Error?) {
        guard p === device, power.uuid == powerID, stage == .reading || stage == .verifying,
              let target else { return }
        if let error { problem(error, fallback: "Couldn’t read power."); return }
        guard let data = power.value, data.count == 1, let byte = data.first, byte <= 1 else {
            finish("Unexpected power response. State is unconfirmed."); return
        }
        let on = byte == 1
        Diagnostics.log("BLE \(stage) power byte \(byte)")
        // Resolve a toggle once from the live read. Retry the same destination if
        // the first write succeeded but the confirmation was lost.
        if widgetResult != nil && desired == nil { desired = !on }
        if let desired, desired != on {
            guard stage == .reading else { fail("The bulb didn’t confirm the change."); return }
            enter(.writing, desired ? "Turning on…" : "Turning off…", seconds: 25)
            p.writeValue(Data([desired ? 1 : 0]), for: power, type: .withResponse)
            return
        }
        let confirmed = Bulb(id: target.id, name: target.name, isOn: on, confirmed: Date())
        do {
            try confirmed.save()
            bulb = confirmed
            nearby = []
            finish(on ? "Bulb confirmed on." : "Bulb confirmed off.", confirmed: true)
        } catch { finish("Power was read, but shared storage is unavailable.") }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor power: CBCharacteristic, error: Error?) {
        guard p === device, power.uuid == powerID, stage == .writing else { return }
        if let error { problem(error, fallback: "Couldn’t change power."); return }
        enter(.verifying, "Confirming power with the bulb…")
        p.readValue(for: power)
    }
}
