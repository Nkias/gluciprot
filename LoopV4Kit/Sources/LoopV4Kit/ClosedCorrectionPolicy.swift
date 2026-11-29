//
//  ClosedCorrectionPolicy.swift
//  LoopV4Kit
//
//  Boucle fermée, décision de Caroline du 28/11/2026 : que faire d'une correction calculée par Loop (déjà revérifiée :
//  verrous, plafond de 25 U sur 3 h, 5 U au plus) ?
//  - nuit, 0 h – 6 h (heure locale) : SUGGESTION seulement (notification d'information, rien n'est injecté) ;
//  - dans les 2 h après un repas :
//      glycémie sous 190 → suggestion ; de 190 à 230 → PROPOSITION à valider ; au-dessus de 230 → correction
//      AUTOMATIQUE (bolus envoyé par Loop, sans validation) ;
//  - hors de ces 2 h : proposition à valider (les corrections automatiques passent par la basale).
//  Semi-fermée : toujours une proposition (inchangé). Ouverte : rien.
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
    /// Sous ce seuil (dans la fenêtre du repas) : suggestion seulement.
    public static let proposeFrom = 190.0
    /// Au-dessus de ce seuil (dans la fenêtre du repas) : correction automatique.
    public static let automaticAbove = 230.0

    /// - Parameters:
    ///   - lastMeal: heure du dernier repas (saisi dans Gluciprote) ; nil : aucun repas connu.
    ///   - glucose: dernière glycémie, mg/dL.
    public static func tier(mode: LoopMode, glucose: Double?, lastMeal: Date?, now: Date,
                            timeZone: TimeZone) -> Tier {
        guard mode == .closed else { return .propose }
        if NightWindow.contains(now, timeZone: timeZone) { return .suggest }
        guard let lastMeal, lastMeal <= now.addingTimeInterval(60),
              now.timeIntervalSince(lastMeal) < mealWindow else { return .propose }
        guard let glucose, glucose.isFinite else { return .propose }
        if glucose < proposeFrom { return .suggest }
        if glucose > automaticAbove { return .automatic }
        return .propose
    }

    /// Dernier repas à `now` au plus tard (un repas daté dans le futur est ignoré).
    public static func lastMeal(_ meals: [MealRecord], now: Date) -> Date? {
        meals.map(\.date).filter { $0 <= now.addingTimeInterval(60) }.max()
    }
}
