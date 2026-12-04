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
        /// « Envoyer le reste » touché (04/12/2026) : plus aucun envoi automatique pour ce repas.
        case remainderSent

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
            case .remainderSent: return "reste envoyé à ta demande"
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

// MARK: - « Envoyer le reste » (validé par Caroline le 01/12/2026)

/// Taille du repas annoncée au moment d'envoyer le reste, par rapport au repas habituel.
public enum AutoMealSize: String, CaseIterable, Identifiable, Sendable {
    case smaller, usual, larger

    public var id: String { rawValue }
    public var factor: Double {
        switch self {
        case .smaller: return 0.7
        case .usual: return 1
        case .larger: return 1.3
        }
    }
    public var label: String {
        switch self {
        case .smaller: return "Plus petit"
        case .usual: return "Habituel"
        case .larger: return "Plus gros"
        }
    }
}

/// Ce qu'il faut savoir pour proposer « Envoyer le reste » d'un repas automatique.
public struct AutoMealRemainderContext: Equatable, Sendable {
    public var moment: MealMoment
    /// Dose estimée du repas habituel.
    public var estimatedUnits: Double
    public var sentUnits: Double
    public var carbRatio: Double
    public var sensitivity: Double
    public var target: Double
    public var glucose: Double?
    public var insulinOnBoard: Double?

    public init(moment: MealMoment, estimatedUnits: Double, sentUnits: Double, carbRatio: Double, sensitivity: Double,
                target: Double, glucose: Double?, insulinOnBoard: Double?) {
        self.moment = moment
        self.estimatedUnits = estimatedUnits
        self.sentUnits = sentUnits
        self.carbRatio = carbRatio
        self.sensitivity = sensitivity
        self.target = target
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
    }
}

/// Dose du reste : le plus petit entre (prévu − déjà envoyé) et le calcul du moment (repas + correction − insuline
/// active), jamais négatif, arrondi au pas de la pompe vers le bas.
public struct AutoMealRemainder: Equatable, Sendable {
    /// Dose du repas : estimée (taille) ou d'après les glucides saisis.
    public var mealUnits: Double
    public var sentUnits: Double
    /// Prévu − déjà envoyé.
    public var planned: Double
    /// Calcul du moment, nil si glycémie ou insuline active inconnues (alors : rien n'est envoyé).
    public var computed: Double?
    public var units: Double

    public static func make(_ context: AutoMealRemainderContext, size: AutoMealSize, carbs: Double?) -> AutoMealRemainder {
        let meal: Double
        if let carbs, carbs.isFinite, carbs > 0, context.carbRatio > 0 {
            meal = carbs / context.carbRatio
        } else {
            meal = context.estimatedUnits * size.factor
        }
        let planned = meal - context.sentUnits
        var computed: Double?
        if let glucose = context.glucose, glucose.isFinite, context.sensitivity > 0,
           let iob = context.insulinOnBoard, iob.isFinite {
            computed = meal + (glucose - context.target) / context.sensitivity - max(0, iob)
        }
        let units = computed.map { CorrectionPolicy.roundDown(max(0, min(planned, $0))) } ?? 0
        return AutoMealRemainder(mealUnits: meal, sentUnits: context.sentUnits, planned: planned, computed: computed, units: units)
    }

    /// « Prévu 7 U − déjà envoyé 1,6 U = 5,4 U ; calcul du moment (glycémie, insuline active) : 5,1 U. »
    public var explanation: String {
        let n: (Double) -> String = { LoopActions.number($0) }
        var text = "Prévu \(n(mealUnits)) U − déjà envoyé \(n(sentUnits)) U = \(n(max(0, planned))) U"
        if let computed {
            text += " ; calcul du moment (glycémie, insuline active) : \(n(max(0, computed))) U"
        } else {
            text += " ; glycémie ou insuline active inconnue : rien n'est envoyé"
        }
        return text + "."
    }
}

/// Repas finalement plus petit que ce qui a été envoyé (validé le 01/12/2026) : insuline en trop et glucides à prévoir.
public enum AutoMealExcess {
    /// Sous ce seuil, rien n'est signalé.
    public static let minimumUnits = 0.3

    /// Insuline en trop : la part négative du calcul (repas + correction − insuline active) ; nil sous le seuil.
    public static func excess(mealUnits: Double, correction: Double, deductedInsulin: Double) -> Double? {
        let raw = mealUnits + correction - deductedInsulin
        guard raw.isFinite, -raw >= minimumUnits else { return nil }
        return -raw
    }

    /// Glucides qui couvrent cette insuline (ratio du moment), arrondis au gramme supérieur.
    public static func carbs(for units: Double, carbRatio: Double) -> Double {
        guard units > 0, carbRatio > 0 else { return 0 }
        return (units * carbRatio).rounded(.up)
    }

    /// Durée de basale à 0 qui retire cette insuline : excès ÷ basale programmée, entre 30 min et 2 h, par 15 min.
    public static func cutMinutes(units: Double, scheduledRate: Double?) -> Int {
        guard let rate = scheduledRate, rate > 0, units > 0 else { return 30 }
        let minutes = units / rate * 60
        let stepped = Int((minutes / 15).rounded(.up)) * 15
        return min(120, max(30, stepped))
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
