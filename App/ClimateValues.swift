import Foundation

enum ClimateMode: Int, CaseIterable {
    case off, heat, cool, auto
    var name: String { ["Off", "Heat", "Cool", "Auto"][rawValue] }
}

struct ClimateScale {
    let fahrenheit: Bool

    func label(_ celsius: Double) -> String {
        let value = fahrenheit ? (celsius * 1.8 + 32).rounded() : celsius
        return value.formatted(.number.precision(.fractionLength(0...(fahrenheit ? 0 : 1)))) + (fahrenheit ? "°F" : "°C")
    }

    // HomeKit always transports Celsius, even on Fahrenheit thermostats.
    func adjusted(_ current: Double, direction: Int, lower: Double, upper: Double, step: Double) -> Double? {
        guard direction == 1 || direction == -1, current.isFinite, lower.isFinite, upper.isFinite,
              lower <= current, current <= upper, step.isFinite, step > 0 else { return nil }
        let sign = Double(direction)
        let desired = fahrenheit
            ? ((current * 1.8 + 32).rounded() + sign - 32) / 1.8
            : current + sign * 0.5
        let limit = floor((upper - lower) / step + 0.00001)
        let ticks = ((desired - lower) / step).rounded()
        var next = lower + min(limit, max(0, ticks)) * step
        if abs(next - current) < 0.00001 {
            next += sign * step
        }
        let result = (next * 10000).rounded() / 10000
        guard result >= lower, result <= upper, (result - current) * Double(direction) > 0,
              label(result) != label(current) else { return nil }
        return result
    }
}
