import Foundation

// Garde anti-hypo (demande de Caroline du 15/11/2026) : logique pure, rien ici ne commande la pompe ni ne sonne.
// Garde-fou commun, au-dessus de tous les algorithmes : il ne fait qu'alerter et demander une COUPURE de basale.
//
// - glycémie sous 70 : alarme (son même en silencieux, flash, message), coupure 1 h (Caroline, 15/11) ;
// - sous 100 en chute brutale (2 mg/dL par minute ou plus, soit 30 mg/dL en 15 min) : alarme, coupure 1 h ;
// - à 95 ou moins en chute progressive (au moins 5 mg/dL perdus en 15 min, encore en baisse) : alarme, coupure 30 min ;
// - à la fin d'une coupure, si la condition tient encore, on recoupe (décision de Caroline : l'hypo est le danger) ;
// - glycémie de plus de 15 min : aucune décision (le capteur ne dit plus rien de sûr).

public enum HypoGuard {
    public static let urgentLow = 70.0
    public static let fastDropCeiling = 100.0
    public static let slowDropCeiling = 95.0
    /// Chute brutale : mg/dL par minute (négatif).
    public static let fastRate = -2.0
    /// Chute progressive : perte minimale sur la fenêtre, en mg/dL.
    public static let slowDrop = 5.0
    public static let window: TimeInterval = 15 * 60
    public static let freshness: TimeInterval = 15 * 60

    public enum Trigger: String, Codable, Sendable {
        case urgentLow, fastDrop, slowDrop

        /// Délai minimal entre deux alarmes du même type (sous 70 : à chaque boucle, pour réveiller).
        public var repeatInterval: TimeInterval { self == .urgentLow ? 4 * 60 : 14 * 60 }
    }

    public struct Decision: Equatable, Sendable {
        public var trigger: Trigger
        public var glucose: Double
        /// mg/dL par minute sur les 15 dernières minutes, nil sans mesure de référence.
        public var ratePerMinute: Double?
        public var cutMinutes: Int

        public var title: String {
            switch trigger {
            case .urgentLow: return "Hypoglycémie : \(Int(glucose.rounded())) mg/dL"
            case .fastDrop: return "Chute brutale : \(Int(glucose.rounded())) mg/dL"
            case .slowDrop: return "Glycémie en baisse : \(Int(glucose.rounded())) mg/dL"
            }
        }

        /// `cut` : ce qui est fait de la basale (coupée par Loop, déjà coupée, ou à couper sur le PDM).
        public func body(cut: CutOutcome) -> String {
            let lead: String
            switch trigger {
            case .urgentLow: lead = "Prends 15 g de sucre rapide maintenant et recontrôle dans 15 min."
            case .fastDrop: lead = "La glycémie chute vite. Prépare du sucre rapide."
            case .slowDrop: lead = "La glycémie baisse. Surveille et prépare du sucre rapide."
            }
            switch cut {
            case .started: return lead + " Basale coupée pour \(cutMinutes) min."
            case .alreadyCut: return lead + " La basale est déjà coupée."
            case .manual: return lead + " Coupe la basale sur le PDM pendant \(cutMinutes) min."
            case .failed: return lead + " La coupure de basale a échoué : coupe-la toi-même."
            }
        }
    }

    public enum CutOutcome: Sendable { case started, alreadyCut, manual, failed }

    /// `glucose` : mesures récentes, dans n'importe quel ordre. nil : rien à signaler, ou mesures trop anciennes.
    public static func evaluate(glucose: [GlucosePoint], now: Date) -> Decision? {
        let points = glucose.filter { $0.date <= now.addingTimeInterval(60) }.sorted { $0.date < $1.date }
        guard let last = points.last, now.timeIntervalSince(last.date) <= freshness else { return nil }
        // Référence : la mesure la plus proche de 15 min avant la dernière, entre 10 et 20 min.
        let reference = points.dropLast()
            .filter { (10 * 60...20 * 60).contains(last.date.timeIntervalSince($0.date)) }
            .min { abs(last.date.timeIntervalSince($0.date) - window) < abs(last.date.timeIntervalSince($1.date) - window) }
        let rate = reference.map { (last.mgdl - $0.mgdl) / (last.date.timeIntervalSince($0.date) / 60) }
        let previous = points.dropLast().last
        let stillFalling = previous.map { last.mgdl <= $0.mgdl } ?? true

        if let rate, rate <= fastRate, last.mgdl < fastDropCeiling {
            return Decision(trigger: .fastDrop, glucose: last.mgdl, ratePerMinute: rate, cutMinutes: 60)
        }
        if last.mgdl < urgentLow {
            return Decision(trigger: .urgentLow, glucose: last.mgdl, ratePerMinute: rate, cutMinutes: 60)
        }
        if let rate, let reference, reference.mgdl - last.mgdl >= slowDrop, stillFalling, last.mgdl <= slowDropCeiling {
            return Decision(trigger: .slowDrop, glucose: last.mgdl, ratePerMinute: rate, cutMinutes: 30)
        }
        return nil
    }
}
