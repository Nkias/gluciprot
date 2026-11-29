import Foundation


extension Settings {
    /// Autant de décimales que l'incrément de la pompe (0,05 → 2, 0,025 → 3).
    var bolusDigits: Int {
        var digits = 0
        var step = bolusStep
        while digits < 3 && abs(step.rounded() - step) > 1e-9 {
            step *= 10
            digits += 1
        }
        return digits
    }

    func formatGlucose(_ value: Double) -> String {
        "\(value.fr(glucoseUnit.fractionDigits)) \(glucoseUnit.label)"
    }
}
