//
//  AutoMealDosing.swift
//  LoopV4Kit
//
//  Boucle fermée : dose de repas envoyée par Loop lui-même, en plusieurs fois (protocole validé par Caroline le
//  29/11/2026). Logique pure : rien ici ne commande la pompe.
//
//  - Semi-fermée : exactement le même déroulé, mais chaque envoi est une proposition à valider.
//  - « Je ne mange pas / plus tard » arrête ; « Je vais manger » envoie alors le reste de la dose estimée.
//  - Départ, à l'heure de l'alerte de repas : Fermée ou semi-fermée, pompe pilotée par Loop, 6 h – minuit, aucun bolus de 2 U ou
//    plus dans les 90 min, aucun repas saisi dans les 90 min, dose estimée par Gluciprote > 0.
//  - 1re partie : 40 % de la dose estimée, au plus ce qui ne peut pas faire descendre sous 100 mg/dL même sans
//    manger ((glycémie − 100) ÷ sensibilité − insuline active), au plus 5 U. Peut valoir 0 : on attend la montée.
//  - Suite : seulement quand la glycémie monte (+15 mg/dL depuis le départ, ou pente > 1 mg/dL/min sur 15 min),
//    5 U au plus par envoi, 15 min au moins entre deux envois, jamais plus que la dose estimée au total.
//  - Arrêt : dose complète ; aucune montée dans l'heure (alerte « as-tu mangé ? ») ; 2 h écoulées ; et, côté Loop :
//    repas saisi, bolus fait par l'utilisateur, « Je ne mange pas / plus tard ».
//  Les verrous de sécurité, le plafond de 25 U sur 3 h et le verrou d'insuline active porté à 15 U (pendant le seul
//  repas automatique, option B du 29/11/2026) sont vérifiés par Loop avant chaque envoi.
//

import Foundation

/// Un repas automatique en cours ou terminé.
public struct AutoMealEpisode: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var moment: MealMoment
    /// Heure habituelle du repas.
    public var mealTime: Date
    /// Départ (alerte de repas).
    public var start: Date
    /// Dose estimée par Gluciprote pour le repas habituel.
    public var estimatedUnits: Double
    /// Glycémie au départ : repère de la montée.
    public var baselineGlucose: Double
    /// Unités envoyées (confirmées ou peut-être injectées).
    public var sentUnits: Double
    public var lastSend: Date?
    /// Envois faits (ou proposés et validés).
    public var parts: Int
    /// Une montée a été vue : plus d'arrêt « aucune montée ».
    public var riseSeen: Bool
    public var ended: Date?
    public var endReason: AutoMealDosing.EndReason?

    public init(id: UUID = UUID(), moment: MealMoment, mealTime: Date, start: Date, estimatedUnits: Double,
                baselineGlucose: Double) {
        self.id = id
        self.moment = moment
        self.mealTime = mealTime
        self.start = start
        self.estimatedUnits = estimatedUnits
        self.baselineGlucose = baselineGlucose
        self.sentUnits = 0
        self.lastSend = nil
        self.parts = 0
        self.riseSeen = false
        self.ended = nil
        self.endReason = nil
    }

    public var isActive: Bool { ended == nil }
    public var remainingUnits: Double { max(0, estimatedUnits - sentUnits) }
}

public enum AutoMealDosing {
    public static let firstFraction = 0.4
    /// La 1re partie ne peut pas faire descendre sous ce seuil, même sans manger.
    public static let glucoseFloor = 100.0
    public static let riseDelta = 15.0
    /// mg/dL par minute, sur `slopeMinutes`.
    public static let riseSlope = 1.0
    public static let slopeMinutes = 15.0
    public static let noRiseTimeout: TimeInterval = 3600
    public static let window: TimeInterval = 2 * 3600
    public static let maximumStep = 5.0
    public static let stepSpacing: TimeInterval = 15 * 60
    /// Verrou d'insuline active pendant un repas automatique (au lieu de 8 U).
    public static let mealInsulinOnBoardLimit = 15.0
    /// Un bolus de cette taille dans `recentWindow` : l'utilisateur s'est occupé du repas.
    public static let recentBolusUnits = 2.0
    public static let recentWindow: TimeInterval = 90 * 60
    /// Une mesure plus ancienne ne compte pas pour la montée.
    static let freshGlucose: TimeInterval = 15 * 60

    public enum EndReason: String, Codable, Sendable {
        case complete, noRise, windowOver, mealEntered, userBolus, userStopped, refused

        /// En clair, pour le journal et les alertes.
        public var label: String {
            switch self {
            case .complete: return "dose complète envoyée"
            case .noRise: return "aucune montée de la glycémie dans l'heure"
            case .windowOver: return "2 h écoulées"
            case .mealEntered: return "repas saisi dans Gluciprote"
            case .userBolus: return "bolus fait par l'utilisateur"
            case .userStopped: return "« Je ne mange pas / plus tard »"
            case .refused: return "envoi impossible"
            }
        }
    }

    public enum Step: Equatable, Sendable {
        case wait
        case send(Double)
        case end(EndReason)
    }

    /// Le repas automatique peut-il démarrer ? `recentBolusUnits` : bolus des 90 dernières minutes (nil : illisible,
    /// donc non). `lastMeal` : dernier repas saisi dans Gluciprote.
    public static func canStart(mode: LoopMode, pumpPiloted: Bool, now: Date, timeZone: TimeZone, estimate: Double,
                                recentBolusUnits: Double?, lastMeal: Date?) -> Bool {
        // Fermée : envois automatiques ; semi-fermée : même déroulé, chaque envoi proposé à valider (29/11/2026).
        guard mode != .open, pumpPiloted, !NightWindow.contains(now, timeZone: timeZone) else { return false }
        guard estimate.isFinite, estimate > 0 else { return false }
        guard let recentBolusUnits, recentBolusUnits.isFinite, recentBolusUnits < Self.recentBolusUnits else { return false }
        if let lastMeal, lastMeal <= now.addingTimeInterval(60), now.timeIntervalSince(lastMeal) < recentWindow {
            return false
        }
        return true
    }

    /// 1re partie. 0 si une donnée manque ou si la glycémie ne laisse aucune marge.
    public static func firstPart(estimate: Double, glucose: Double?, sensitivity: Double, insulinOnBoard: Double) -> Double {
        guard estimate.isFinite, estimate > 0, let glucose, glucose.isFinite, sensitivity.isFinite, sensitivity > 0,
              insulinOnBoard.isFinite else { return 0 }
        let room = (glucose - glucoseFloor) / sensitivity - max(0, insulinOnBoard)
        let units = min(estimate * firstFraction, room, maximumStep, estimate)
        return CorrectionPolicy.roundDown(max(0, units))
    }

    /// La glycémie monte-t-elle depuis le départ ? Mesure de moins de 15 min exigée.
    public static func isRising(baseline: Double, glucose: [GlucosePoint], now: Date) -> Bool {
        guard let last = glucose.filter({ $0.date <= now }).max(by: { $0.date < $1.date }),
              now.timeIntervalSince(last.date) <= freshGlucose, last.mgdl.isFinite, baseline.isFinite else { return false }
        if last.mgdl - baseline >= riseDelta { return true }
        if let slope = SafetyLocks.glucoseSlope(glucose, over: slopeMinutes, at: now), slope > riseSlope { return true }
        return false
    }

    /// Arrondi au pas de la pompe (0,05 U), vers le bas.
    public static func roundDown(_ value: Double) -> Double { CorrectionPolicy.roundDown(value) }

    /// Étape suivante d'un repas en cours (l'appelant note `riseSeen` quand `isRising` est vrai).
    public static func next(_ episode: AutoMealEpisode, glucose: [GlucosePoint], now: Date) -> Step {
        guard episode.isActive else { return .wait }
        if episode.remainingUnits < CorrectionPolicy.pumpStep { return .end(.complete) }
        let elapsed = now.timeIntervalSince(episode.start)
        if elapsed >= window || elapsed < -60 { return .end(.windowOver) }
        let rising = isRising(baseline: episode.baselineGlucose, glucose: glucose, now: now)
        if !rising {
            if !episode.riseSeen && elapsed >= noRiseTimeout { return .end(.noRise) }
            return .wait
        }
        if let last = episode.lastSend, now >= last, now.timeIntervalSince(last) < stepSpacing { return .wait }
        let units = CorrectionPolicy.roundDown(min(episode.remainingUnits, maximumStep))
        return units > 0 ? .send(units) : .end(.complete)
    }
}

public extension MealMoment {
    /// « Déjeuner », pour les notifications de Loop.
    var frenchLabel: String {
        switch self {
        case .breakfast: return "Petit-déjeuner"
        case .morningSnack: return "Collation du matin"
        case .lunch: return "Déjeuner"
        case .afternoonSnack: return "Goûter"
        case .dinner: return "Dîner"
        case .eveningSnack: return "Collation du soir"
        }
    }
}
