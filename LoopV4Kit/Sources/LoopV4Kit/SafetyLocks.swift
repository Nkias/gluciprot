import Foundation

// Nuit et verrous de sécurité V1 à V10. Fonctions pures : aucune décision n'est envoyée à la pompe.

/// Fenêtre de nuit : de 0 h 00 incluse à 6 h 00 exclue, à l'heure locale du fuseau donné.
public enum NightWindow {
    public static func contains(_ date: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.component(.hour, from: date) < 6
    }
}

/// Nuit (0 h – 6 h, heure locale) quand Loop pilote la pompe : aucune hausse AUTOMATIQUE de la basale (règle de
/// Caroline, 26/11/2026). Basale temporaire automatique seulement au plus égale à la programmée (baisse, coupure,
/// retour au programme). Ce que l'utilisateur décide ou a programmé n'est pas concerné.
public enum NightAutomaticDosing {
    private static let epsilon = 1e-9

    /// Basale temporaire automatique permise la nuit ? `duration` nulle : retour au programme, permis.
    /// `scheduled` : débit programmé le plus bas (pompe ou réglage temporaire) ; inconnu → aucune hausse possible.
    public static func allowsTempBasal(rate: Double, duration: TimeInterval, scheduled: Double?) -> Bool {
        if duration <= 0 { return true }
        guard rate.isFinite, rate >= 0, let scheduled, scheduled.isFinite, scheduled >= 0 else { return false }
        return rate <= scheduled + epsilon
    }
}

public enum SafetyLocks {
    // Valeurs de la spec.
    static let lowGlucoseLimit = 120.0       // V1 : < 120 mg/dL
    static let lowPredictionLimit = 90.0     // V2 : minimum prévu < 90 mg/dL sur 3 h
    static let fallingLimit = -1.0           // V3 : plus rapide que −1 mg/dL/min
    static let highIOBLimit = 8.0            // V4 : > 8 U
    static let staleMinutes = 15.0           // V5 : > 15 min
    static let sensorJump = 40.0             // V6 : saut > 40 mg/dL en 5 min (tolérance 7 min)
    static let reservoirLimit = 10.0         // V7 : < 10 U
    static let alcoholHours = 12.0           // V10 : 12 h après un verre

    /// Verrous actifs, dans l'ordre de `SafetyLock.allCases`.
    public static func active(for input: GhostInput) -> [SafetyLock] {
        let now = input.date
        let past = input.glucose.filter { $0.date <= now }.sorted { $0.date < $1.date }
        let last = past.last

        return SafetyLock.allCases.filter { lock in
            switch lock {
            case .lowGlucose:
                // Sans mesure, V5 prend le relais.
                guard let last else { return false }
                return last.mgdl < lowGlucoseLimit
            case .lowPrediction:
                let horizon = now.addingTimeInterval(3 * 3600)
                let window = input.predicted.filter { $0.date > now && $0.date <= horizon }
                // Moteur v4-2 : il suffit que l'une des deux prévisions (Loop, sur mesure) passe sous 90.
                let custom = input.customPredicted.flatMap { ForecastGuard.minimum($0, now: now, hours: 3) }
                guard let minimum = (window.map(\.mgdl) + [custom].compactMap { $0 }).min() else { return false }
                return minimum < lowPredictionLimit
            case .falling:
                guard let slope = glucoseSlope(past, over: 15, at: now) else { return false }
                return slope < fallingLimit
            case .highIOB:
                // Valeur inconnue ou incohérente : on verrouille.
                return !input.insulinOnBoard.isFinite || input.insulinOnBoard > highIOBLimit
            case .staleGlucose:
                guard let last else { return true }
                return now.timeIntervalSince(last.date) > staleMinutes * 60
            case .unreliableSensor:
                return !input.sensorReliable || hasNonFiniteData(input) || hasJump(past, at: now)
            case .pumpUncertain:
                if !input.pumpReachable || input.bolusInProgress { return true }
                // Réservoir inconnu ou non fini : on verrouille.
                guard let reservoir = input.reservoir, reservoir.isFinite else { return true }
                return reservoir < reservoirLimit
            case .activity:
                return input.activityActive
            case .night:
                return NightWindow.contains(now, timeZone: input.timeZone)
            case .alcohol:
                guard let drink = input.lastAlcohol else { return false }
                return now.timeIntervalSince(drink) < alcoholHours * 3600
            }
        }
    }

    /// Valeur NaN ou infinie dans les mesures, les prévisions ou les réglages : donnée incohérente.
    static func hasNonFiniteData(_ input: GhostInput) -> Bool {
        let therapy = input.therapy
        return input.glucose.contains { !$0.mgdl.isFinite }
            || input.predicted.contains { !$0.mgdl.isFinite }
            || ![therapy.sensitivity, therapy.carbRatio, therapy.target,
                 therapy.suspendThreshold, therapy.maxBolus].allSatisfy(\.isFinite)
    }

    /// Saut de plus de 40 mg/dL entre deux mesures consécutives espacées d'au plus 7 min (marge pour la gigue
    /// d'horodatage), sur les 15 dernières minutes.
    static func hasJump(_ sorted: [GlucosePoint], at date: Date) -> Bool {
        let recent = sorted.filter { $0.date >= date.addingTimeInterval(-15 * 60) }
        for (a, b) in zip(recent, recent.dropFirst()) {
            let gap = b.date.timeIntervalSince(a.date)
            if gap <= 7 * 60 && abs(b.mgdl - a.mgdl) > sensorJump { return true }
        }
        return false
    }

    /// Pente de la glycémie en mg/dL par minute : régression linéaire sur [date − minutes, date].
    /// `nil` avec moins de 3 mesures, sauf 2 mesures espacées d'au moins 10 min (données parfois à 15 min).
    public static func glucoseSlope(_ points: [GlucosePoint], over minutes: Double, at date: Date) -> Double? {
        let start = date.addingTimeInterval(-minutes * 60)
        let window = points.filter { $0.date >= start && $0.date <= date }.sorted { $0.date < $1.date }
        guard let first = window.first, let last = window.last else { return nil }
        if window.count < 3 {
            guard window.count == 2, last.date.timeIntervalSince(first.date) >= 10 * 60 else { return nil }
        }
        let xs = window.map { $0.date.timeIntervalSince(first.date) / 60 }
        let ys = window.map(\.mgdl)
        let n = Double(window.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        let denominator = xs.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard denominator > 0 else { return nil }
        let numerator = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        return numerator / denominator
    }
}

// MARK: - Verrous réels (propositions de basale)

/// Verrous jugés sur l'entrée **réelle** : insuline active réelle (bolus d'André compris), repas réellement
/// saisis. Seuls ces verrous décident des hausses de basale réelles (proposer, retirer, arrêter une hausse en
/// cours). Les verrous d'une décision du fantôme (`GhostDecision.locks`, insuline active du fantôme seul) ne
/// peuvent pas en tenir lieu : ce type ne se construit hors du module qu'avec `evaluate(_:)`.
public struct LiveLocks: Equatable, Sendable {
    public let locks: [SafetyLock]

    /// Interne : réservé à `evaluate` et aux tests.
    init(_ locks: [SafetyLock]) {
        self.locks = locks
    }

    /// Verrous V1 à V10 sur l'entrée telle que Loop la donne (jamais l'entrée modifiée par le mode fantôme).
    public static func evaluate(_ realInput: GhostInput) -> LiveLocks {
        LiveLocks(SafetyLocks.active(for: realInput))
    }

    public var isEmpty: Bool { locks.isEmpty }
}

extension LiveLocks {
    /// Âge maximal de l'entrée réelle (dernière boucle) au moment d'« Appliquer ».
    public static let maxInputAge: TimeInterval = 10 * 60

    /// Entrée réelle de la dernière boucle, mise à jour au moment d'« Appliquer » : bolus donnés depuis (comptés
    /// entiers dans l'insuline active, dans le doute), glycémies arrivées depuis, heure ramenée à maintenant
    /// (une mesure trop ancienne déclenche alors V5). nil, donc refus, si l'entrée manque, a plus de 10 min ou
    /// est datée du futur, si les bolus ou les glycémies n'ont pas pu être lus, ou si une glycémie arrivée depuis
    /// est incohérente (non finie) : jamais ignorée en silence.
    public static func refreshedInput(_ input: GhostInput?, now: Date, bolusUnitsSince: Double?,
                                      glucoseSince: [GlucosePoint]?) -> GhostInput? {
        guard var input, let bolus = bolusUnitsSince, bolus.isFinite, bolus >= 0,
              let glucoseSince, glucoseSince.allSatisfy({ $0.mgdl.isFinite }) else { return nil }
        let age = now.timeIntervalSince(input.date)
        guard age >= 0, age <= maxInputAge else { return nil }
        input.insulinOnBoard += bolus
        let known = Set(input.glucose.map(\.date))
        input.glucose += glucoseSince.filter {
            $0.date > input.date && $0.date <= now && !known.contains($0.date)
        }
        input.date = now
        return input
    }
}

// MARK: - Verrous en clair, avec leurs valeurs (01/12/2026)

public extension SafetyLocks {
    /// Verrous qu'on peut passer pour une dose de REPAS acceptée explicitement (décision de Caroline du 01/12/2026).
    /// Jamais : pompe incertaine (V7, une dose est peut-être déjà partie), nuit (V9), ni bolus en cours (vérifié à part).
    static let overridableForMeals: Set<SafetyLock> = [.lowGlucose, .lowPrediction, .falling, .highIOB, .staleGlucose,
                                                       .unreliableSensor, .activity, .alcohol]

    /// « insuline active 9 U (limite 8 U) ; glycémie prévue 82 à 20:30 (seuil 90) ».
    static func describe(_ locks: [SafetyLock], input: GhostInput, timeZone: TimeZone = .current) -> String {
        let n: (Double) -> String = { LoopActions.number($0) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        let now = input.date
        let last = input.glucose.filter { $0.date <= now }.max { $0.date < $1.date }
        return locks.map { lock -> String in
            switch lock {
            case .lowGlucose:
                return "glycémie \(last.map { n($0.mgdl.rounded()) } ?? "?") (seuil \(n(lowGlucoseLimit)))"
            case .lowPrediction:
                let low = input.predicted.filter { $0.date >= now && $0.date <= now.addingTimeInterval(3 * 3600) }
                    .min { $0.mgdl < $1.mgdl }
                return "glycémie prévue " + (low.map { "\(n($0.mgdl.rounded())) à \(f.string(from: $0.date))" } ?? "basse")
                    + " (seuil \(n(lowPredictionLimit)))"
            case .falling:
                let slope = glucoseSlope(input.glucose, over: 15, at: now)
                return "glycémie en baisse " + (slope.map { "de \(n((abs($0) * 10).rounded() / 10)) mg/dL par minute" } ?? "rapide")
            case .highIOB:
                return "insuline active \(n((input.insulinOnBoard * 10).rounded() / 10)) U (limite \(n(highIOBLimit)) U)"
            case .staleGlucose:
                return "dernière mesure il y a " + (last.map { "\(Int(now.timeIntervalSince($0.date) / 60)) min" } ?? "longtemps")
            default:
                return lock.label
            }
        }.joined(separator: " ; ")
    }
}
