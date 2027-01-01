import SwiftUI
import HomeKit
import UIKit

private struct Thermostat: Identifiable {
    let location: String
    let accessory: HMAccessory
    let service: HMService
    var id: UUID { service.uniqueIdentifier }
}

@MainActor
private final class ClimateHomes: NSObject, ObservableObject, HMHomeManagerDelegate {
    private let manager = HMHomeManager()
    @Published var devices: [Thermostat] = []
    @Published var denied = false
    @Published var loaded = false

    override init() {
        super.init()
        manager.delegate = self
        discover()
    }

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        loaded = true
        discover()
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        discover()
    }

    func discover() {
        let status = manager.authorizationStatus
        denied = status.contains(.determined) && !status.contains(.authorized)
        devices = []
        guard status.contains(.authorized) else { return }
        for home in manager.homes {
            for accessory in home.accessories {
                let location = [home.name, accessory.room?.name].compactMap { $0 }.joined(separator: " · ")
                for service in accessory.services where service.serviceType == HMServiceTypeThermostat {
                    devices.append(Thermostat(location: location, accessory: accessory, service: service))
                }
            }
        }
    }
}

struct AtlasClimate: View {
    @StateObject private var homes = ClimateHomes()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 18) {
                    OutdoorClimate()
                    if homes.denied {
                        ContentUnavailableView("Apple Home access is off", systemImage: "house",
                            description: Text("Allow Atlas access in Settings → Privacy & Security → HomeKit."))
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    } else if !homes.devices.isEmpty {
                        ForEach(homes.devices) { ThermostatCard(device: $0) }
                    } else if homes.loaded {
                        ContentUnavailableView("No thermostats found", systemImage: "thermometer.medium",
                            description: Text("Check that your thermostat appears in Apple Home on this iPhone."))
                        Button("Check again") { homes.discover() }
                    } else {
                        ProgressView("Checking Apple Home…")
                    }
                }.padding(20)
            }
            .background(Color.midnight)
            .navigationTitle("Climate")
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: phase) { _, next in
                if next == .active { homes.discover() }
            }
        }.fontDesign(.rounded).tint(Color.amber)
    }
}

private struct ThermostatCard: View {
    let device: Thermostat
    @Environment(\.scenePhase) private var phase
    @State private var readings: [String: Double] = [:]
    @State private var busy = false
    @State private var message: String?
    @State private var pending: Change?
    @State private var applying = false

    private struct Change: Identifiable {
        let id = UUID()
        let type: String
        let value: NSNumber
        let title: String
    }

    private let target = HMCharacteristicTypeTargetTemperature
    private let setting = HMCharacteristicTypeTargetHeatingCooling
    private var mode: ClimateMode? {
        readings[setting].flatMap { Int(exactly: $0) }.flatMap(ClimateMode.init(rawValue:))
    }
    private var scale: ClimateScale {
        ClimateScale(fahrenheit: readings[HMCharacteristicTypeTemperatureUnits].map { $0 == 1 }
                     ?? (Locale.current.measurementSystem == .us))
    }

    private func characteristic(_ type: String) -> HMCharacteristic? {
        device.service.characteristics.first { $0.characteristicType == type }
    }

    private func writable(_ type: String) -> HMCharacteristic? {
        guard let item = characteristic(type), item.properties.contains(HMCharacteristicPropertyWritable)
        else { return nil }
        return item
    }

    private var modes: [ClimateMode] {
        guard let metadata = writable(setting)?.metadata else { return [] }
        return ClimateMode.allCases.filter { option in
            if let valid = metadata.validValues, !valid.isEmpty {
                return valid.contains(NSNumber(value: option.rawValue))
            }
            guard let min = metadata.minimumValue, let max = metadata.maximumValue else { return false }
            return option.rawValue >= min.intValue && option.rawValue <= max.intValue
        }
    }

    private func adjustment(_ direction: Int) -> Double? {
        guard mode == .heat || mode == .cool, let value = readings[target],
              let metadata = writable(target)?.metadata,
              let min = metadata.minimumValue, let max = metadata.maximumValue else { return nil }
        return scale.adjusted(value, direction: direction, lower: min.doubleValue,
                              upper: max.doubleValue, step: metadata.stepValue?.doubleValue ?? 0.1)
    }

    private func adjustButton(_ direction: Int) -> some View {
        let next = adjustment(direction)
        return Button {
            guard let next, let mode else { return }
            pending = Change(type: target, value: NSNumber(value: next),
                             title: "Set \(mode.name.lowercased()) to \(scale.label(next))?")
        } label: {
            Image(systemName: direction == 1 ? "plus" : "minus")
                .font(.title3.bold()).frame(width: 48, height: 48)
                .background(Color.amber.opacity(0.12), in: Circle())
        }
        .accessibilityLabel(direction == 1 ? "Raise target temperature" : "Lower target temperature")
        .disabled(next == nil)
    }

    private var activity: String {
        switch readings[HMCharacteristicTypeCurrentHeatingCooling] {
        case 0: return "Idle"
        case 1: return "Heating"
        case 2: return "Cooling"
        default: return "Activity unavailable"
        }
    }

    @ViewBuilder private var controls: some View {
        if let mode {
            if mode == .heat || mode == .cool {
                HStack {
                    adjustButton(-1)
                    VStack {
                        Text(mode == .heat ? "Heat to" : "Cool to").foregroundStyle(.secondary)
                        Text(readings[target].map(scale.label) ?? "—").font(.title.bold())
                    }.frame(maxWidth: .infinity)
                    adjustButton(1)
                }
            } else if mode == .auto {
                if let low = readings[HMCharacteristicTypeHeatingThreshold] {
                    LabeledContent("Heat below", value: scale.label(low))
                }
                if let high = readings[HMCharacteristicTypeCoolingThreshold] {
                    LabeledContent("Cool above", value: scale.label(high))
                }
                Text("Adjust the Auto range in Apple Home.").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Text("Mode").foregroundStyle(.secondary)
                Spacer()
                if modes.isEmpty { Text(mode.name) }
                else {
                    Menu {
                        ForEach(modes, id: \.rawValue) { choice in
                            Button(choice.name) {
                                pending = Change(type: setting, value: NSNumber(value: choice.rawValue),
                                                 title: "Switch to \(choice.name)?")
                            }.disabled(choice == mode)
                        }
                    } label: { Label(mode.name, systemImage: "chevron.up.chevron.down") }
                }
            }.frame(minHeight: 44)
        } else {
            Text("Mode unavailable").foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(device.location).font(.subheadline).foregroundStyle(.secondary)
            Text(device.accessory.name).font(.title2.bold())
            if let current = readings[HMCharacteristicTypeCurrentTemperature] {
                Text(scale.label(current)).font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .accessibilityLabel("Indoor temperature \(scale.label(current))")
                Label(activity, systemImage: "thermometer.medium").foregroundStyle(Color.amber)
                Divider()
                controls.disabled(busy)
            } else if !busy {
                Text("Temperature unavailable. Check the thermostat in Apple Home.")
            }
            if let message { Text(message).font(.callout).foregroundStyle(Color.orange) }
            if busy { ProgressView() }
            else { Button("Refresh") { Task { await refresh() } } }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.ink, in: RoundedRectangle(cornerRadius: 24))
        .interactiveDismissDisabled(applying)
        .alert(item: $pending) { change in
            Alert(title: Text(change.title), message: Text("\(device.accessory.name) · \(device.location)"),
                  primaryButton: .default(Text("Apply")) { Task { await apply(change) } },
                  secondaryButton: .cancel())
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func refresh() async {
        guard !busy, pending == nil else { return }
        busy = true
        defer { busy = false }
        await read()
    }

    private func read() async {
        var fresh: [String: Double] = [:]
        for type in [HMCharacteristicTypeCurrentTemperature, setting, target,
                     HMCharacteristicTypeCurrentHeatingCooling, HMCharacteristicTypeTemperatureUnits,
                     HMCharacteristicTypeHeatingThreshold, HMCharacteristicTypeCoolingThreshold] {
            guard let item = characteristic(type), item.properties.contains(HMCharacteristicPropertyReadable)
            else { continue }
            do {
                try await item.readValue()
                if let number = item.value as? NSNumber, number.doubleValue.isFinite {
                    fresh[type] = number.doubleValue
                }
            } catch { continue }
        }
        readings = fresh
    }

    private func apply(_ change: Change) async {
        guard !busy, phase == .active, let item = writable(change.type) else { return }
        busy = true
        applying = true
        defer { busy = false; applying = false }
        let previous = readings
        await read()
        guard phase == .active, readings[setting] == previous[setting], readings[change.type] == previous[change.type],
              readings[change.type] != nil, readings[HMCharacteristicTypeCurrentTemperature] != nil else {
            message = "Couldn’t confirm the previous setting. Check the readings and try again."
            return
        }
        do {
            try await item.writeValue(change.value)
            message = nil
        } catch {
            message = "Couldn’t update the thermostat. \(error.localizedDescription)"
        }
        await read()
        if message == nil {
            guard let actual = readings[change.type], abs(actual - change.value.doubleValue) < 0.001 else {
                message = "The thermostat hasn’t confirmed that setting. Refresh to check it."
                return
            }
        }
    }
}
