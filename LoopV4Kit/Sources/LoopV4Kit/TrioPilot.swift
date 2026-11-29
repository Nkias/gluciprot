import Foundation

// Trio aux commandes : de la décision d'oref (`OrefDosing`) à l'ordre envoyé à la pompe par le chemin de Loop.
// Fonction pure. Les garde-fous communs (plafond de 25 U sur 3 h, glycémie de moins de 5 min pour un bolus,
// garde anti-hypo, pompe suspendue) sont appliqués après, dans Loop, comme pour les autres algorithmes.

public enum TrioPilot {
    public struct Order: Equatable, Sendable {
        public enum Basal: Equatable, Sendable {
            /// Basale temporaire : débit (U/h) et durée (min).
            case set(rate: Double, minutes: Double)
            /// Retour à la basale programmée.
            case cancel
        }
        /// nil : ne rien changer à la basale.
        public var basal: Basal?
        /// Microbolus (U). nil : aucun.
        public var bolus: Double?
        public var summary: String

        public var isEmpty: Bool { basal == nil && bolus == nil }
    }

    /// Durée maximale d'une basale temporaire envoyée : 30 min, comme Loop. Trio peut en demander jusqu'à 120 ;
    /// la décision est refaite à chaque boucle, la basale est donc renouvelée tant qu'il le faut.
    public static let maxTempMinutes = 30.0

    /// Microbolus seulement en boucle fermée. En semi-fermée, Trio ne règle que la basale.
    public static func microBolusAllowed(mode: LoopMode) -> Bool { mode.usesAutomaticBolus }

    /// - Parameter maxBolus: bolus maximal réglé dans Loop (U) ; un microbolus ne le dépasse jamais.
    public static func order(from decision: OrefDosing.Decision?, currentTemp: OrefDosing.CurrentTemp,
                             maxBolus: Double) -> Order {
        guard let decision else { return Order(basal: nil, bolus: nil, summary: "Trio : pas de glycémie exploitable, rien d'envoyé") }
        if let error = decision.error { return Order(basal: nil, bolus: nil, summary: "Trio : \(error)") }
        var order = Order(basal: nil, bolus: nil, summary: "Trio : " + decision.reason)
        if let rate = decision.rate, let duration = decision.duration, rate.isFinite, duration.isFinite, rate >= 0 {
            if duration <= 0 {
                if currentTemp.duration > 0 { order.basal = .cancel }
            } else {
                let sameRunning = duration > maxTempMinutes && currentTemp.duration > 20 && abs(currentTemp.rate - rate) < 0.005
                if !sameRunning { order.basal = .set(rate: rate, minutes: min(duration, maxTempMinutes)) }
            }
        }
        if let units = decision.units, units.isFinite, units > 0, maxBolus.isFinite, maxBolus > 0 {
            order.bolus = min(units, maxBolus)
        }
        return order
    }
}
