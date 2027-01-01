import Foundation

@main struct ClimateTests {
    static func main() {
        let f = ClimateScale(fahrenheit: true)
        let c = ClimateScale(fahrenheit: false)
        precondition(f.label(18.9) == "66°F")
        precondition(f.label(17.8) == "64°F")
        precondition(c.label(20) == "20°C")
        precondition(f.adjusted(17.8, direction: 1, lower: 10, upper: 30, step: 0.1) == 18.3)
        precondition(f.adjusted(17.8, direction: -1, lower: 10, upper: 30, step: 0.1) == 17.2)
        precondition(c.adjusted(20, direction: 1, lower: 10, upper: 30, step: 0.5) == 20.5)
        precondition(c.adjusted(20, direction: -1, lower: 10, upper: 30, step: 1) == 19)
        for scale in [c, f] {
            precondition(scale.adjusted(10, direction: -1, lower: 10, upper: 30, step: 0.1) == nil)
            precondition(scale.adjusted(30, direction: 1, lower: 10, upper: 30, step: 0.1) == nil)
            for invalid in [0.0, -1, .infinity, .nan] {
                precondition(scale.adjusted(22, direction: 1, lower: 10, upper: 30, step: invalid) == nil)
            }
            for step in [0.1, 0.5, 1] {
                for tick in 0...Int(20 / step) {
                    let current = 10 + Double(tick) * step
                    for sign in [-1, 1] {
                        if let next = scale.adjusted(current, direction: sign, lower: 10, upper: 30, step: step) {
                            precondition((10...30).contains(next))
                            precondition((next - current) * Double(sign) > 0)
                            precondition(abs(next / step - (next / step).rounded()) < 0.00001)
                        } else {
                            let boundary = sign < 0 ? 10.0 : 30.0
                            precondition(scale.label(current) == scale.label(boundary), "Unexpected limit at \(current) step \(step) sign \(sign)")
                        }
                    }
                }
            }
        }
        precondition(ClimateMode.allCases.map(\.name) == ["Off", "Heat", "Cool", "Auto"])
        precondition(ClimateMode(rawValue: 4) == nil)
        print("Climate checks passed")
    }
}
