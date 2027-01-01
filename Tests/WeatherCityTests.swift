import Foundation

@main struct WeatherCityTests {
    static func main() {
        let home = WeatherHome(name: "Springfield", region: "OR", country: "US", latitude: 44.05, longitude: -123.02)
        func city(_ name: String?, _ region: String? = "OR", _ country: String? = "US") -> WeatherHome.Match {
            home.resolve(locality: name, region: region, country: country)
        }
        precondition(city("Springfield") == .home)
        precondition(city(" springfield ", "or") == .home)
        precondition(city("Salem") == .away("Salem"))
        precondition(city("Portland") == .away("Portland"))
        precondition(city("Springfield", "MI") == .away("Springfield, MI"))
        precondition(city("Paris", nil, "FR") == .away("Paris"))
        precondition(city(nil) == .unknown && city("  ") == .unknown)
        precondition(city("Springfield", nil) == .unknown)
        precondition(city("Springfield", "OR", nil) == .unknown)
        print("Weather city checks passed")
    }
}
