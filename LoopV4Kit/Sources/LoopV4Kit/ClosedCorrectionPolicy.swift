//
//  ClosedCorrectionPolicy.swift
//  LoopV4Kit
//
//  Boucle fermée : que faire d'une correction calculée par Loop (déjà revérifiée : verrous, plafond de 25 U sur 3 h) ?
//  Décision de Caroline du 30/11/2026 (remplace celle du 28/11, seuils 190/230 dans les 2 h après un repas) :
//  - nuit, 0 h – 6 h (heure locale) : SUGGESTION seulement (rien n'est injecté) ;
//  - de 6 h à minuit, partout (après un repas ou non) :
//      glycémie sous 190 → suggestion ; de 190 à 209 → PROPOSITION à valider ; 210 ou plus → envoi AUTOMATIQUE,
//      si la glycémie prévue dans 30 min reste au-dessus de 180 (sinon : proposition) ;
//  - dose automatique : dans les 2 h après un repas, la correction entière (5 U au plus) ; hors repas, 40 % de la
//    correction (2 U au plus), 15 min au moins entre deux envois ; jamais de quoi descendre sous 110 même sans manger.
//  Semi-fermée : toujours une proposition à valider. Ouverte : rien.
//  Dans le doute (glycémie inconnue ou non finie) : proposition, jamais d'envoi automatique.
//

import Foundation

public enum ClosedCorrectionPolicy {
    public enum Tier: Equatable, Sendable {
        /// Notification d'information : rien n'est proposé ni injecté.
        case suggest
        /// Proposition « Valider » / « Refuser ».
        case propose
        /// Bolus de correction envoyé par Loop sans validation.
        case automatic
    }

    /// Fenêtre après un repas.
    public static let mealWindow: TimeInterval = 2 * 3600
    /// Sous ce seuil : suggestion seulement.
    public static let proposeFrom = 190.0
    /// À ce seuil ou au-dessus : correction automatique.
    public static let automaticFrom = 210.0
    /// L'envoi automatique exige une glycémie prévue dans 30 min au-dessus de ce seuil.
    public static let predictedAbove = 180.0
    /// Une dose automatique ne peut pas faire descendre sous ce seuil, même sans manger.
    public static let floor = 110.0
    public static let mealMaximum = 5.0
    public static let outsideMealFraction = 0.4
    public static let outsideMealMaximum = 2.0
    /// Délai minimal entre deux corrections automatiques.
    public static let automaticSpacing: TimeInterval = 15 * 60

    /// - Parameters:
    ///   - glucose: dernière glycémie, mg/dL.
    ///   - predicted30: glycémie prévue dans 30 min ; nil : inconnue (pas d'envoi automatique).
    public static func tier(mode: LoopMode, glucose: Double?, predicted30: Double?, now: Date,
                            timeZone: TimeZone) -> Tier {
        guard mode == .closed else { return .propose }
        if NightWindow.contains(now, timeZone: timeZone) { return .suggest }
        guard let glucose, glucose.isFinite else { return .propose }
        if glucose < proposeFrom { return .suggest }
        if glucose < automaticFrom { return .propose }
        guard let predicted30, predicted30.isFinite, predicted30 > predictedAbove else { return .propose }
        return .automatic
    }

    /// Dans les 2 h après un repas (saisi dans Gluciprote) ?
    public static func inMealWindow(lastMeal: Date?, now: Date) -> Bool {
        guard let lastMeal, lastMeal <= now.addingTimeInterval(60) else { return false }
        return now.timeIntervalSince(lastMeal) < mealWindow
    }

    /// Unités d'une correction automatique. 0 : rien à envoyer (la correction redevient une proposition).
    public static func automaticUnits(correction: Double, inMealWindow: Bool, glucose: Double, sensitivity: Double,
                                      insulinOnBoard: Double) -> Double {
        guard correction.isFinite, correction > 0, glucose.isFinite, sensitivity.isFinite, sensitivity > 0,
              insulinOnBoard.isFinite else { return 0 }
        let wanted = inMealWindow ? min(correction, mealMaximum)
                                  : min(correction * outsideMealFraction, outsideMealMaximum)
        let room = (glucose - floor) / sensitivity - max(0, insulinOnBoard)
        return CorrectionPolicy.roundDown(max(0, min(wanted, room)))
    }

    /// Glycémie prévue la plus proche de `now + 30 min` (à 10 min près).
    public static func predicted30(_ predicted: [GlucosePoint], now: Date) -> Double? {
        let target = now.addingTimeInterval(30 * 60)
        guard let point = predicted.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
              abs(point.date.timeIntervalSince(target)) <= 10 * 60, point.mgdl.isFinite else { return nil }
        return point.mgdl
    }

    /// Dernier repas à `now` au plus tard (un repas daté dans le futur est ignoré).
    public static func lastMeal(_ meals: [MealRecord], now: Date) -> Date? {
        meals.map(\.date).filter { $0 <= now.addingTimeInterval(60) }.max()
    }
}
