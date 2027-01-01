import SwiftUI
import CoreLocation
import WeatherKit
import UIKit

@MainActor
private final class ClimateLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    struct Fix: Identifiable {
        let id = UUID()
        let point: CLLocation
    }
    @Published private(set) var fix: Fix?
    @Published private(set) var failed = false
    private var waiting = false

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        authorization = manager.authorizationStatus
        manager.delegate = self
    }

    func allow() { manager.requestWhenInUseAuthorization() }

    func locate() {
        clear()
        guard authorization == .authorizedWhenInUse || authorization == .authorizedAlways else { return }
        waiting = true
        manager.requestLocation()
    }

    func clear() {
        waiting = false
        manager.stopUpdatingLocation()
        fix = nil
        failed = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard authorization != manager.authorizationStatus else { return }
        clear()
        authorization = manager.authorizationStatus
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard waiting else { return }
        waiting = false
        guard let point = locations.last, point.horizontalAccuracy >= 0,
              abs(point.timestamp.timeIntervalSinceNow) < 900 else { failed = true; return }
        // Retain only coarse coordinates even if the phone offers full accuracy.
        let c = point.coordinate
        fix = Fix(point: CLLocation(latitude: (c.latitude * 100).rounded() / 100,
                         longitude: (c.longitude * 100).rounded() / 100))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard waiting else { return }
        waiting = false
        failed = true
    }
}

private struct OutdoorReading {
    let name: String
    let current: CurrentWeather
    let today: DayWeather?

    static func load(_ name: String, at location: CLLocation) async throws -> Self {
        let (current, days) = try await WeatherService.shared.weather(for: location, including: .current, .daily)
        return Self(name: name, current: current, today: days.forecast.first)
    }

    private func degrees(_ temperature: Measurement<UnitTemperature>) -> String {
        temperature.converted(to: .fahrenheit).value.formatted(.number.precision(.fractionLength(0))) + "°F"
    }

    func row(nearby: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(nearby ? "Near you" : "Home", systemImage: nearby ? "location.fill" : "house.fill")
                .font(.caption.bold()).foregroundStyle(Color.amber)
            HStack {
                Text(name).font(.title3.bold())
                Spacer()
                Image(systemName: current.symbolName).symbolRenderingMode(.multicolor).accessibilityHidden(true)
                Text(degrees(current.temperature)).font(.title2.bold()).fixedSize()
            }
            Text(current.condition.description + " · Feels like " + degrees(current.apparentTemperature))
            Text("Humidity " + current.humidity.formatted(.percent.precision(.fractionLength(0))))
            if let today {
                Text("High " + degrees(today.highTemperature) + " · Low " + degrees(today.lowTemperature))
            }
        }.font(.subheadline)
    }
}

struct OutdoorClimate: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var location = ClimateLocation()
    @AppStorage("climate.homeCity") private var savedCity = Data()
    @State private var selectingCity = false
    private var city: WeatherHome? {
        try? JSONDecoder().decode(WeatherHome.self, from: savedCity)
    }
    @State private var home: OutdoorReading?
    @State private var local: OutdoorReading?
    @State private var attribution: WeatherAttribution?
    @State private var unavailable = false
    @State private var localNote: String?
    @State private var refreshID = UUID()

    private struct Request: Equatable {
        let active: Bool
        let permission: CLAuthorizationStatus
        let refresh: UUID
        let city: WeatherHome?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Outside").font(.title2.bold())
                Spacer()
                Button { refreshID = UUID() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("Refresh weather and location")
            }
            if city == nil {
                Button("Set home city") { selectingCity = true }
                Text("Choose a city to see its weather even when location access is off.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let home {
                home.row(nearby: false)
            } else if unavailable {
                Text("Home weather is unavailable. Try refreshing in a moment.")
            } else {
                ProgressView("Loading Home weather…")
            }
            if let local {
                Divider()
                local.row(nearby: true)
            }
            if city != nil {
                locationOptions
                Button("Change home city") { selectingCity = true }.font(.footnote)
            }
            if let attribution, home != nil || local != nil {
                Divider()
                Link(destination: attribution.legalPageURL) {
                    HStack {
                        AsyncImage(url: attribution.combinedMarkLightURL) { result in
                            if let mark = result.image {
                                mark.resizable().scaledToFit().frame(height: 18)
                                    .accessibilityLabel(attribution.serviceName)
                            } else { Text(attribution.serviceName) }
                        }
                        Spacer()
                        Text("Weather data sources").font(.caption)
                    }
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.ink, in: RoundedRectangle(cornerRadius: 24))
        .sheet(isPresented: $selectingCity) {
            WeatherCityPicker { choice in
                guard let data = try? JSONEncoder().encode(choice) else { return }
                clearLocation()
                home = nil
                savedCity = data
            }
        }
        .task(id: Request(active: phase == .active, permission: location.authorization, refresh: refreshID, city: city)) {
            guard phase == .active, city != nil else { clearLocation(); return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
            }
        }
        .task(id: location.fix?.id) {
            guard phase == .active, let fix = location.fix else { return }
            await checkCity(fix)
        }
        .onDisappear { clearLocation() }
    }

    @ViewBuilder private var locationOptions: some View {
        switch location.authorization {
        case .notDetermined:
            Button("Show local weather when away") { location.allow() }
            Text("Uses approximate location while Climate is open.").font(.footnote)
        case .denied, .restricted:
            Button("Location is off · Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        default:
            if location.failed {
                Text("Couldn’t locate this iPhone. Refresh to try again.").font(.footnote)
            } else if let localNote {
                Text(localNote).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func clearLocation() {
        location.clear()
        local = nil
        localNote = nil
    }

    private func refresh() async {
        clearLocation()
        guard let city else { return }
        unavailable = false
        do {
            let credit = try await WeatherService.shared.attribution
            try Task.checkCancellation()
            attribution = credit
            location.locate()
            let point = CLLocation(latitude: city.latitude, longitude: city.longitude)
            let reading = try await OutdoorReading.load(city.name, at: point)
            try Task.checkCancellation()
            home = reading
        } catch {
            guard !Task.isCancelled else { return }
            home = nil
            unavailable = true
        }
    }

    private func checkCity(_ fix: ClimateLocation.Fix) async {
        do {
            let marks = try await CLGeocoder().reverseGeocodeLocation(fix.point, preferredLocale: Locale(identifier: "en_US"))
            try Task.checkCancellation()
            guard location.fix?.id == fix.id else { return }
            let place = marks.first
            guard let city else { return }
            switch city.resolve(locality: place?.locality, region: place?.administrativeArea,
                                       country: place?.isoCountryCode) {
            case .home: break
            case .unknown: localNote = "Couldn’t identify your current city."
            case .away(let name):
                let reading = try await OutdoorReading.load(name, at: fix.point)
                try Task.checkCancellation()
                guard location.fix?.id == fix.id else { return }
                local = reading
            }
        } catch {
            if !Task.isCancelled, location.fix?.id == fix.id { localNote = "Local weather unavailable. Refresh to try again." }
        }
    }
}

private struct WeatherCityPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [WeatherHome] = []
    @State private var searching = false
    @State private var message: String?
    let select: (WeatherHome) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("City and state or country") {
                    TextField("City, state", text: $query)
                        .submitLabel(.search)
                        .onSubmit { search() }
                        .disabled(searching)
                    Button("Find city") { search() }
                        .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if searching { ProgressView() }
                    if let message { Text(message) }
                }
                if !results.isEmpty {
                    Section("Choose your home city") {
                        ForEach(results, id: \.label) { city in
                            Button(city.label) { select(city); dismiss() }
                        }
                    }
                }
            }
            .navigationTitle("Home city")
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !searching else { return }
        searching = true
        results = []
        message = nil
        Task {
            defer { searching = false }
            do {
                let places = try await CLGeocoder().geocodeAddressString(text, in: nil,
                    preferredLocale: Locale(identifier: "en_US"))
                for place in places {
                    guard let name = place.locality, let country = place.isoCountryCode,
                          let point = place.location?.coordinate else { continue }
                    let city = WeatherHome(name: name, region: place.administrativeArea ?? "",
                        country: country, latitude: (point.latitude * 100).rounded() / 100,
                        longitude: (point.longitude * 100).rounded() / 100)
                    if !results.contains(where: { $0.label == city.label }) { results.append(city) }
                }
                if results.isEmpty { message = "Try including the state or country." }
            } catch { message = "Couldn’t find that city. Check your connection and spelling." }
        }
    }
}
