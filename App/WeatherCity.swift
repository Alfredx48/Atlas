import Foundation

struct WeatherHome: Codable, Equatable {
    let name: String
    let region: String
    let country: String
    let latitude: Double
    let longitude: Double

    var label: String { [name, region, country].filter { !$0.isEmpty }.joined(separator: ", ") }

    enum Match: Equatable {
        case home
        case away(String)
        case unknown
    }

    func resolve(locality: String?, region: String?, country: String?) -> Match {
        guard let name = locality?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return .unknown }
        guard name.caseInsensitiveCompare(self.name) == .orderedSame else { return .away(name) }
        guard let country, !country.isEmpty else { return .unknown }
        if country.uppercased() != self.country.uppercased() { return .away(name + ", " + country) }
        if self.region.isEmpty { return .home }
        guard let region, !region.isEmpty else { return .unknown }
        return region.caseInsensitiveCompare(self.region) == .orderedSame ? .home : .away(name + ", " + region)
    }
}
