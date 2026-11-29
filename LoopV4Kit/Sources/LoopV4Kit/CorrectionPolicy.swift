import Foundation

// Correction automatique d'un excès : fractionnée (40 %), plafonnée, validée au-delà de 5 U.
// Fonction pure : rien n'est envoyé à la pompe. En cas de doute, on donne moins ou rien.

/// Décision de correction : doses en U, et si l'utilisateur doit valider.
public struct CorrectionDecision: Codable, Equatable, Sendable {
    public var units: Double
    public var needsValidation: Bool
    public var reason: String
    /// Validation demandée : la dose que l'utilisateur peut valider, celle des règles ordinaires (40 %, ≤ 1 U par
    /// dose, ≤ 3 U/h), jamais la correction complète. nil sans validation.
    public var validationUnits: Double?

    public init(units: Double, needsValidation: Bool, reason: String, validationUnits: Double? = nil) {
        self.units = units
        self.needsValidation = needsValidation
        self.reason = reason
        self.validationUnits = validationUnits
    }
}

/// Plafonds de dose de l'algorithme sur mesure. Les sécurités (verrous, nuit, garde anti-hypo, plafond commun de
/// 25 U sur 3 h) n'en dépendent pas.
public struct DoseLimits: Equatable, Sendable {
    /// U par dose de correction.
    public var maxPerDose: Double
    /// U de correction sur 60 min glissantes.
    public var maxPerHour: Double
    /// U de corrections automatiques sur 3 h ; au-delà, validation de l'utilisateur.
    public var validationLimit: Double
    /// U par boucle, correction et repas ensemble.
    public var maxPerLoop: Double
    /// Dosage par paliers (Caroline, 15/11/2026) : nil pour la règle d'origine (40 % à chaque boucle).
    public var staged: Staged? = nil

    /// Première dose : une part de ce qu'il manque, plafonnée à `maxPerDose`. Ensuite, tant que l'épisode dure
    /// (une correction dans les 3 dernières heures) : la même part, plafonnée à `followUpMax`, et jamais avant
    /// `spacing` après la dose précédente, le temps de voir son effet sur la glycémie et la prévision.
    public struct Staged: Equatable, Sendable {
        public var share: Double
        public var followUpMax: Double
        public var spacing: TimeInterval
    }

    /// Cahier des charges du 1er novembre 2026 (§ 3).
    public static let spec = DoseLimits(maxPerDose: 1, maxPerHour: 3, validationLimit: 5, maxPerLoop: 2)
    /// Décision de Caroline du 15/11/2026, d'après l'expérience du week-end : d'abord la moitié de ce qu'il manque,
    /// 5 U au plus ; puis le reste par pas de 2 U au plus, espacés de 15 min pour voir l'effet ; 15 U de corrections
    /// au plus sur 3 h avant validation. Plafond horaire : 5 U + trois pas de 2 U, soit 11 U.
    public static let november15 = DoseLimits(maxPerDose: 5, maxPerHour: 11, validationLimit: 15, maxPerLoop: 5,
                                              staged: Staged(share: 0.5, followUpMax: 2, spacing: 15 * 60))

    /// Plafonds en vigueur. Modifié seulement par les tests (pour rejouer ceux du cahier d'origine).
    nonisolated(unsafe) public static var current = DoseLimits.november15
}

public enum CorrectionPolicy {
    // Valeurs de la spec § 3.
    static let fraction = 0.4               // part de la correction de Loop
    static var maxPerDose: Double { DoseLimits.current.maxPerDose }             // U par dose
    static var maxPerHour: Double { DoseLimits.current.maxPerHour }             // U sur 60 min glissantes
    static var validationLimit: Double { DoseLimits.current.validationLimit }   // U sur 3 h : au-delà, validation
    static let episodeHours = 3.0           // fenêtre de l'épisode
    static let glucoseThreshold = 180.0     // mg/dL : glycémie et prévue 1 h doivent dépasser
    static let pumpStep = 0.05              // U

    public static func units(for input: GhostInput, locks: [SafetyLock],
                             previousAutomatic: [(date: Date, units: Double)]) -> Double {
        decide(for: input, locks: locks, previousAutomatic: previousAutomatic).units
    }

    /// - Parameter customFull: correction complète d'après la prévision sur mesure (moteur v4-2), déjà diminuée des
    ///   doses du fantôme ; la plus petite des deux est retenue. nil : Loop seule.
    public static func decide(for input: GhostInput, locks: [SafetyLock],
                              previousAutomatic: [(date: Date, units: Double)],
                              customFull: Double? = nil) -> CorrectionDecision {
        func none(_ reason: String) -> CorrectionDecision {
            CorrectionDecision(units: 0, needsValidation: false, reason: reason)
        }
        let now = input.date

        if !locks.isEmpty { return none("Verrou actif : aucune correction automatique") }

        let loopFull = input.loopCorrectionUnits
        guard loopFull.isFinite, loopFull > 0 else { return none("Pas de correction demandée par Loop") }
        if let customFull, !(customFull.isFinite && customFull > 0) {
            return none("Pas de correction selon la prévision Gluciprote")
        }
        // Garde-fou : jamais plus que ce que Loop demande.
        let full = customFull.map { min(loopFull, $0) } ?? loopFull
        let origin = customFull.map { " ; Gluciprote \(format($0)) U, Loop \(format(loopFull)) U, la plus petite retenue" } ?? ""

        // Glycémie actuelle : dernière mesure connue.
        guard let current = input.glucose.filter({ $0.date <= now && $0.mgdl.isFinite })
            .max(by: { $0.date < $1.date })?.mgdl, current > glucoseThreshold else {
            return none("Glycémie sous le seuil de correction")
        }
        // Prévue à 1 h : point le plus proche de date + 60 min, à 10 min près.
        let target = now.addingTimeInterval(3600)
        guard let predicted = input.predicted.filter({ $0.mgdl.isFinite })
            .min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
            abs(predicted.date.timeIntervalSince(target)) <= 10 * 60,
            predicted.mgdl > glucoseThreshold else {
            return none("Glycémie prévue à 1 h sous le seuil de correction")
        }
        // Moteur v4-2 : la prévision sur mesure doit aussi dépasser le seuil à 1 h.
        if let custom = input.customPredicted {
            guard let value = ForecastGuard.atOneHour(custom, now: now), value > glucoseThreshold else {
                return none("Glycémie prévue à 1 h (Gluciprote) sous le seuil de correction")
            }
        }

        // Historique incohérent (NaN, infini, négatif) : dans le doute, rien.
        if previousAutomatic.contains(where: { !$0.units.isFinite || $0.units < 0 || !$0.date.timeIntervalSince1970.isFinite }) {
            return none("Historique des doses incohérent")
        }

        var dose = min(full * fraction, maxPerDose)
        if let staged = DoseLimits.current.staged {
            // Par paliers : première dose de l'épisode jusqu'à `maxPerDose`, puis des pas de `followUpMax`.
            let episodeStart = now.addingTimeInterval(-episodeHours * 3600)
            let last = previousAutomatic.filter { $0.units > 0 && $0.date >= episodeStart }.map(\.date).max()
            if let last {
                if now.timeIntervalSince(last) < staged.spacing {
                    return none("Dose précédente trop récente : on attend son effet avant le pas suivant")
                }
                dose = min(full * staged.share, staged.followUpMax)
            } else {
                dose = min(full * staged.share, maxPerDose)
            }
        }
        // Dose proposée à la validation : les règles ordinaires, plafond horaire compris.
        let hourStart = now.addingTimeInterval(-3600)
        let hourTotal = previousAutomatic.filter { $0.date >= hourStart }
            .reduce(0) { $0 + $1.units }
        let ordinary = roundDown(min(dose, maxPerHour - hourTotal))
        let validationUnits = ordinary > 0 ? ordinary : nil

        // Au-delà de 5 U : l'utilisateur valide, rien n'est donné seul.
        if full > validationLimit {
            return CorrectionDecision(
                units: 0, needsValidation: true,
                reason: "Correction de \(format(full)) U nécessaire, validation requise au-delà de \(format(validationLimit)) U",
                validationUnits: validationUnits)
        }

        // Total automatique de l'épisode (3 h glissantes, bornes incluses, doses datées du futur comptées) : dépassement de 5 U → validation.
        let episodeStart = now.addingTimeInterval(-episodeHours * 3600)
        let episodeTotal = previousAutomatic.filter { $0.date >= episodeStart }
            .reduce(0) { $0 + $1.units }
        if episodeTotal + dose > validationLimit {
            return CorrectionDecision(
                units: 0, needsValidation: true,
                reason: "\(format(episodeTotal)) U déjà donnés en 3 h, validation requise au-delà de \(format(validationLimit)) U",
                validationUnits: validationUnits)
        }

        // Plafond horaire : 3 U sur 60 min glissantes.
        let rounded = ordinary
        guard rounded > 0 else { return none("Plafond de \(format(maxPerHour)) U par heure atteint") }
        return CorrectionDecision(
            units: rounded, needsValidation: false,
            reason: (AutomaticBolus.allowed ? "Correction automatique de " : "Correction calculée (non envoyée) de ")
                + "\(format(rounded)) U (sur \(format(full)) U nécessaires\(origin))")
    }

    /// Arrondi vers le bas au pas de la pompe (0,05 U), tolérant aux erreurs de flottants.
    static func roundDown(_ value: Double) -> Double {
        guard value > 0 else { return 0 }
        return (value / pumpStep + 1e-9).rounded(.down) * pumpStep
    }

    private static func format(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        let trimmed = text.replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        return trimmed.replacingOccurrences(of: ".", with: ",")
    }
}
