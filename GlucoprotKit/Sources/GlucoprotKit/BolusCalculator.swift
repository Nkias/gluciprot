import Foundation

struct BolusResult: Equatable {
    var carbs: Double
    var mealBolus: Double
    /// Correction selon la glycémie (négative si on est sous la cible), 0 sans glycémie.
    var correction: Double
    /// Insuline encore active (donnée par Loop ou calculée), 0 si inconnue.
    var insulinOnBoard: Double
    /// Glucides des repas précédents encore en cours d'absorption.
    var carbsOnBoard: Double = 0
    /// Insuline active réellement retirée : celle qui ne couvre pas déjà ces glucides.
    var deductedInsulin: Double = 0
    /// Bolus à faire : arrondi à l'incrément inférieur de la pompe, jamais négatif.
    var total: Double
    var isLowGlucose: Bool
    /// Pas de bolus : glycémie en hypo, ou glucides pris pour se resucrer.
    var isWithheld: Bool
    /// Calcul ramené au bolus maximal (sécurité de Loop, Configuration › Loop).
    var isCapped = false
    /// Glycémie sous le seuil de sécurité de Loop, sans être en hypo : pas de bolus.
    var isBelowSuspendThreshold = false
}

enum BolusCalculator {
    /// Version du calcul du bolus et de la glycémie estimée, notée dans le journal des prévisions.
    static let version = 1

    /// `date` : heure du repas, qui choisit le ratio (plages horaires, comme dans Loop). `carbsOnBoardInsulin` :
    /// insuline qui couvre les glucides encore actifs, chaque repas avec son ratio (`GlucoseModel.carbsOnBoardInsulin`) ;
    /// nil : glucides actifs ÷ ratio de `date`.
    static func compute(carbs: Double, glucose: Double?, settings: Settings, at date: Date, resugar: Bool = false,
                        insulinOnBoard: Double = 0, carbsOnBoard: Double = 0, carbsOnBoardInsulin: Double? = nil) -> BolusResult {
        let ratio = settings.carbRatio(at: date)
        let mealBolus = ratio > 0 ? carbs / ratio : 0

        var correction = 0.0
        if let glucose, settings.sensitivity > 0 {
            correction = (glucose - settings.targetGlucose) / settings.sensitivity
        }

        let isLow = glucose.map { $0 < settings.glucoseUnit.hypoThreshold } ?? false
        // Comme Loop : sous le seuil de sécurité, aucun bolus, même hors hypo.
        let belowSuspend = glucose.map { glucose in settings.suspendThreshold.map { glucose < $0 } ?? false } ?? false
        // Les glucides d'un resucrage servent à remonter : les couvrir d'insuline
        // relancerait l'hypo. En hypo, on ne propose donc jamais de bolus.
        let isWithheld = isLow || resugar || belowSuspend
        // L'insuline active est retirée de la dose, sauf la part qui couvre encore les glucides
        // du repas précédent : sinon deux repas rapprochés sont sous-dosés.
        let iob = max(0, insulinOnBoard)
        let cob = max(0, carbsOnBoard)
        let covered = carbsOnBoardInsulin.map { max(0, $0) } ?? (ratio > 0 ? cob / ratio : 0)
        let deducted = max(0, iob - covered)
        let computed = isWithheld ? 0 : roundDown(max(0, mealBolus + correction - deducted), step: settings.bolusStep)
        // Comme Loop : jamais plus que le bolus maximal.
        let maximum = settings.maxBolus.map { roundDown($0, step: settings.bolusStep) }
        let total = maximum.map { min(computed, $0) } ?? computed

        return BolusResult(
            carbs: carbs,
            mealBolus: mealBolus,
            correction: correction,
            insulinOnBoard: iob,
            carbsOnBoard: cob,
            deductedInsulin: deducted,
            total: total,
            isLowGlucose: isLow,
            isWithheld: isWithheld,
            isCapped: total < computed,
            isBelowSuspendThreshold: belowSuspend && !isLow && !resugar
        )
    }

    /// Glycémie estimée une fois les glucides absorbés et l'insuline (bolus + insuline active) consommée.
    /// 1 g de glucides fait monter de sensibilité ÷ ratio ; 1 U fait baisser de la sensibilité.
    static func predictedGlucose(from glucose: Double, carbs: Double, bolus: Double, insulinOnBoard: Double, settings: Settings,
                                 at date: Date) -> Double? {
        let ratio = settings.carbRatio(at: date)
        guard ratio > 0, settings.sensitivity > 0 else { return nil }
        let rise = carbs / ratio * settings.sensitivity
        let fall = (bolus + max(0, insulinOnBoard)) * settings.sensitivity
        return glucose + rise - fall
    }

    /// Glucides nécessaires pour remonter jusqu'à `goal`, insuline active comprise.
    static func carbsNeeded(from glucose: Double, to goal: Double, insulinOnBoard: Double, settings: Settings, at date: Date) -> Double {
        let ratio = settings.carbRatio(at: date)
        guard ratio > 0, settings.sensitivity > 0 else { return 15 }
        let units = (goal - glucose) / settings.sensitivity + max(0, insulinOnBoard)
        return max(0, units * ratio)
    }

    /// Insuline encore active d'après les bolus enregistrés dans les repas (sans Loop).
    /// Courbe de Loop en vigueur à la date de chaque dose (réglage daté).
    static func insulinOnBoard(meals: [Meal], deletedMeals: [UUID: DeletedMeal] = [:], at date: Date = .now, settings: Settings) -> Double {
        GlucoseModel.insulinOnBoard(meals: meals, deletedMeals: deletedMeals, at: date, settings: settings)
    }

    /// Insuline active retirée du bolus, estimée à partir des repas (repas supprimés compris), jamais 0 faute de réponse.
    /// Avec pompe, la valeur de Loop fait foi dès qu'il la connaît. Sans pompe, Loop peut ne pas encore avoir une dose
    /// (refusée, ou notée dans l'app seule et pas encore reprise) : on garde la plus grande des deux valeurs.
    static func activeInsulin(loop: Double?, pumpConfigured: Bool, meals: [Meal], deletedMeals: [UUID: DeletedMeal],
                              at date: Date = .now, settings: Settings) -> Double {
        let estimate = insulinOnBoard(meals: meals, deletedMeals: deletedMeals, at: date, settings: settings)
        guard let loop else { return estimate }
        return pumpConfigured ? loop : max(loop, estimate)
    }

    /// Arrondit vers le bas pour ne jamais proposer plus que le calcul.
    static func roundDown(_ value: Double, step: Double) -> Double {
        guard step > 0 else { return value }
        // La petite marge évite que 1.5 / 0.05 = 29.999… soit arrondi à 29.
        return ((value / step) + 1e-9).rounded(.down) * step
    }
}

extension BolusResult {
    /// Le calcul en clair (04/12/2026) : « repas 5,16 U + correction 1,6 U − insuline active 1,61 U = 5,1 U ». Montré
    /// quand Loop a déjà envoyé une partie du repas : sans lui, le complément ressemblait à la dose du repas entier.
    var breakdown: String {
        var text = "repas \(mealBolus.fr(2)) U"
        if abs(correction) >= 0.05 {
            text += correction > 0 ? " + correction \(correction.fr(2)) U" : " − correction \((-correction).fr(2)) U"
        }
        if deductedInsulin >= 0.05 { text += " − insuline active \(deductedInsulin.fr(2)) U" }
        return text + " = \(total.fr(2)) U"
    }

    /// Insuline en trop pour ce repas (repas + correction − insuline active négatif), nil sous 0,3 U ou sans bolus.
    var excessUnits: Double? {
        guard !isWithheld else { return nil }
        let excess = deductedInsulin - mealBolus - correction
        return excess >= 0.3 ? excess : nil
    }
}
