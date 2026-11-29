import Foundation

/// Valeur nutritionnelle sur laquelle jouer pour régler les quantités d'un repas.
enum Nutrient: String, CaseIterable, Identifiable {
    case protein, carbs, satFat, kcal, fiber

    var id: String { rawValue }

    var label: String {
        switch self {
        case .protein: "Protéines"
        case .carbs: "Glucides"
        case .satFat: "Gras"
        case .kcal: "Calories"
        case .fiber: "Fibres"
        }
    }

    var detail: String {
        switch self {
        case .protein: "Pour ne pas dépasser ton apport conseillé"
        case .carbs: "Pour limiter les glucides du repas"
        case .satFat: "Graisses saturées, celles qui font monter le cholestérol"
        case .kcal: "Pour rester dans ton objectif de calories"
        case .fiber: "Pour en manger assez : elles font baisser le cholestérol"
        }
    }

    var symbol: String {
        switch self {
        case .protein: "fish.fill"
        case .carbs: "takeoutbag.and.cup.and.straw.fill"
        case .satFat: "drop.fill"
        case .kcal: "flame.fill"
        case .fiber: "leaf.fill"
        }
    }

    var unit: String { self == .kcal ? "kcal" : "g" }

    /// Les fibres sont un minimum à atteindre ; les autres, un maximum à ne pas dépasser.
    var isMinimum: Bool { self == .fiber }

    /// Valeur d'un aliment du repas ; nil si elle est inconnue pour cet aliment.
    func value(of item: MealItem) -> Double? {
        switch self {
        case .protein: item.protein
        case .carbs: item.carbs
        case .satFat: item.satFat
        case .kcal: item.kcal
        case .fiber: item.fiber
        }
    }

    /// Repère de la journée ; nil s'il n'est pas renseigné (glucides, ou calories sans profil).
    func dailyGoal(_ settings: Settings) -> Double? {
        switch self {
        case .protein: settings.proteinGoal > 0 ? settings.proteinGoal : nil
        case .carbs: settings.carbGoal > 0 ? settings.carbGoal : nil
        case .satFat: CholesterolAnalysis.satFatMax(settings)
        case .kcal: settings.energyNeeds?.goal
        case .fiber: CholesterolAnalysis.fiberGoal
        }
    }

    /// Aliments dont la quantité est réglée par défaut : ceux qui apportent le plus de cette valeur.
    func adjustsByDefault(_ food: Food) -> Bool {
        switch self {
        case .protein:
            [.viandes, .platsMaison].contains(food.category) || food.tracking == .viande
        case .carbs:
            [.feculents, .pains, .viennoiseries, .platsMaison].contains(food.category)
        case .fiber:
            [.legumes, .fruits, .platsMaison].contains(food.category)
        case .satFat, .kcal:
            true
        }
    }

    func format(_ value: Double) -> String {
        "\(value.fr(self == .kcal ? 0 : value < 10 ? 1 : 0)) \(unit)"
    }
}

/// Part du repère de la journée prévue pour un repas.
struct MealBudget: Equatable {
    var nutrient: Nutrient
    var dailyGoal: Double
    var eaten: Double
    /// Pour ce repas : au plus (au moins pour les fibres).
    var budget: Double
    /// Comment la part a été calculée, en une ou deux phrases.
    var explanation: String

    var remaining: Double { max(0, dailyGoal - eaten) }

    /// Part réservée à un petit encas quand le repas du soir n'est pas le dernier, ou pour un goûter.
    static let snackShare = 0.10
    /// Le matin, les protéines restent au minimum : 15 % de l'apport conseillé.
    static let breakfastProteinShare = 0.15

    static func make(nutrient: Nutrient, moment: MealMoment, isLastMeal: Bool, dailyGoal: Double, eaten: Double) -> MealBudget {
        let remaining = max(0, dailyGoal - eaten)
        let goal = nutrient.format(dailyGoal)
        var budget: Double
        var explanation: String
        switch moment {
        case .breakfast, .morningSnack:
            if nutrient == .protein {
                // Les protéines du matin comptent peu pour la satiété : on les garde pour midi et soir.
                budget = min(remaining, roundedToFive(dailyGoal * breakfastProteinShare))
                explanation = "Le matin, les protéines restent au minimum : \(nutrient.format(budget)) au plus, pour garder l'essentiel pour le midi et le soir. Par exemple un yaourt nature (environ 5 g) et une tartine de pain (environ 3 g)."
            } else {
                let share = moment == .breakfast ? 0.25 : snackShare
                budget = min(remaining, dailyGoal * share)
                explanation = "Le matin : environ \(Int(share * 100)) % de ton repère du jour (\(goal))."
            }
        case .lunch:
            budget = remaining / 2
            explanation = "Il te reste \(nutrient.format(remaining)) pour aujourd'hui : la moitié ce midi, l'autre moitié ce soir."
        case .afternoonSnack:
            budget = min(remaining, dailyGoal * snackShare)
            explanation = "Un goûter reste léger : environ 10 % de ton repère du jour (\(goal))."
        case .dinner, .eveningSnack:
            if isLastMeal {
                budget = remaining
                explanation = "Dernier repas de la journée : tout ce qu'il te reste, soit \(nutrient.format(remaining))."
            } else {
                budget = max(0, remaining - dailyGoal * snackShare)
                explanation = "Il te reste \(nutrient.format(remaining)) : on en garde environ 10 % pour ce que tu mangeras encore après."
            }
        }
        if nutrient.isMinimum {
            explanation += " Pour les fibres, c'est un minimum : plus, c'est mieux."
        }
        if remaining <= 0 && !nutrient.isMinimum {
            budget = 0
            let over = eaten - dailyGoal
            explanation = over > 0.5
                ? "Quota du jour déjà dépassé : \(nutrient.format(eaten)) mangés pour \(goal), soit \(nutrient.format(over)) de trop."
                : "Quota du jour déjà atteint : \(nutrient.format(eaten)) mangés pour \(goal)."
            explanation += " Pour ce repas, choisis des aliments qui en apportent le moins possible."
        }
        return MealBudget(nutrient: nutrient, dailyGoal: dailyGoal, eaten: eaten, budget: budget, explanation: explanation)
    }

    private static func roundedToFive(_ value: Double) -> Double {
        max(5, (value / 5).rounded() * 5)
    }
}

/// Quantités proposées pour un repas, pour que chaque valeur choisie tienne dans sa part.
enum QuantityAdvisor {
    struct Line: Equatable {
        var food: Food
        var quantity: Double
        var mode: QuantityMode
        /// Quantité réglée par le calcul ; les autres restent telles quelles.
        var adjustable: Bool

        var item: MealItem { food.item(quantity: quantity, mode: mode) }
    }

    struct Advice: Equatable {
        var lines: [Line]
        /// Valeur qui fixe la quantité (la plus serrée) ; nil si aucune ne limite.
        var limiting: Nutrient?
        /// Les aliments gardés tels quels dépassent déjà la part : les aliments réglés passent à 0.
        var fixedTooHigh: [Nutrient] = []
        /// Minimum (fibres) que la quantité permise ne suffit pas à atteindre.
        var minimumNotReached: [Nutrient] = []
        /// Les aliments réglés n'apportent pas cette valeur (ou elle est inconnue) : rien à régler pour elle.
        var nothingToAdjust: [Nutrient] = []
    }

    /// Une quantité ne monte jamais au-delà de 3 fois celle saisie : au-delà, le calcul n'a plus de sens.
    static let maxScale = 3.0

    /// Toutes les quantités réglées sont multipliées par un même facteur : le plus grand qui respecte
    /// chaque maximum, et au moins celui qui atteint les minimums quand c'est possible.
    enum Goal {
        /// Le plus possible sans dépasser : « au plus 70 g de poulet ».
        case largest
        /// Le moins de changement possible : rien ne bouge si le plat tient déjà dans ses parts.
        case closest
    }

    static func advise(_ input: [Line], parts: [Nutrient: Double], goal: Goal = .largest) -> Advice {
        // Sans aliment coché, tout le repas est réglé.
        let lines = input.contains(where: \.adjustable) ? input : input.map { var line = $0; line.adjustable = true; return line }
        var advice = Advice(lines: lines)
        var upper: Double?
        var lower: Double?
        var minima: [(Nutrient, Double)] = []
        for nutrient in Nutrient.allCases {
            guard let part = parts[nutrient] else { continue }
            let fixed = lines.filter { !$0.adjustable }.reduce(0) { $0 + (nutrient.value(of: $1.item) ?? 0) }
            let adjustable = lines.filter(\.adjustable).reduce(0) { $0 + (nutrient.value(of: $1.item) ?? 0) }
            guard adjustable > 0 else {
                advice.nothingToAdjust.append(nutrient)
                if nutrient.isMinimum ? fixed < part : fixed > part + 0.05 {
                    if nutrient.isMinimum { advice.minimumNotReached.append(nutrient) } else { advice.fixedTooHigh.append(nutrient) }
                }
                continue
            }
            let raw = (part - fixed) / adjustable
            if nutrient.isMinimum {
                minima.append((nutrient, raw))
                lower = max(lower ?? 0, raw)
            } else {
                if raw <= 0 { advice.fixedTooHigh.append(nutrient) }
                if raw < (upper ?? .infinity) {
                    upper = max(raw, 0)
                    advice.limiting = nutrient
                }
            }
        }
        guard upper != nil || lower != nil else { return advice }
        let lo = lower ?? 0
        let hi = min(upper ?? maxScale, maxScale)
        let scale: Double
        switch goal {
        case .largest: scale = upper != nil ? hi : min(lo, hi)
        case .closest: scale = lo > hi ? hi : min(max(1, lo), hi)
        }
        if let upper, abs(scale - upper) < 1e-9 {} else { advice.limiting = nil }
        let roundUp = lower != nil && abs(scale - lo) < 1e-9 && advice.limiting == nil
        advice.minimumNotReached += minima.filter { $0.1 > scale + 1e-6 }.map(\.0)
        guard abs(scale - 1) > 1e-9 else { return advice }
        advice.lines = lines.map { line in
            guard line.adjustable else { return line }
            var line = line
            line.quantity = rounded(line.quantity * scale, mode: line.mode, up: roundUp)
            return line
        }
        return advice
    }

    /// Grammes arrondis à 5 g, unités à la demie ; vers le bas pour un maximum, vers le haut pour un minimum.
    static func rounded(_ quantity: Double, mode: QuantityMode, up: Bool) -> Double {
        let step = mode == .grams ? 5.0 : 0.5
        let steps = quantity / step
        // Petite marge : 119,999 g doit donner 120 g, pas 115 g.
        return (up ? (steps - 0.001).rounded(.up) : (steps + 0.001).rounded(.down)) * step
    }

    /// Aliments de la liste qui apportent peu des valeurs à éviter, pour remplacer ceux du plat.
    static func alternatives(from foods: [Food], avoiding nutrients: Set<Nutrient>, excluding names: Set<String>, limit: Int = 6) -> [Food] {
        let categories: Set<FoodCategory> = [.legumes, .feculents, .pains, .fruits, .platsMaison, .laitages]
        let maxima = nutrients.filter { !$0.isMinimum }
        let candidates = foods.filter { food in
            categories.contains(food.category) && !names.contains(food.name)
                && maxima.allSatisfy { nutrient in nutrient.per100g(food).map { $0 <= nutrient.lowPer100g } ?? false }
        }
        // Favoris et aliments déjà mangés d'abord : ceux qu'on a sous la main.
        return candidates.sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            if (a.lastQuantity != nil) != (b.lastQuantity != nil) { return a.lastQuantity != nil }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
        .prefix(limit)
        .map { $0 }
    }
}

extension Nutrient {
    func per100g(_ food: Food) -> Double? {
        switch self {
        case .protein: food.protein
        case .carbs: food.carbs
        case .satFat: food.satFat
        case .kcal: food.kcal
        case .fiber: food.fiber
        }
    }

    /// Au-delà, pour 100 g, un aliment est riche de cette valeur : c'est lui qu'on retire en premier.
    var richPer100g: Double {
        switch self {
        case .protein: 8
        case .carbs: 15
        case .satFat: 3
        case .kcal: 200
        case .fiber: .infinity
        }
    }

    /// En dessous, pour 100 g, un aliment en apporte peu : il peut remplacer un aliment riche.
    /// Les pâtes cuites (5 g de protéines) passent, le pain (9 g) non.
    var lowPer100g: Double {
        switch self {
        case .protein: 5.5
        case .carbs: 8
        case .satFat: 0.5
        case .kcal: 80
        case .fiber: .infinity
        }
    }

    /// La part traduite en aliments du quotidien, pour qui ne compte pas en grammes de nutriments.
    func equivalent(_ amount: Double) -> String {
        func grams(_ per100g: Double) -> String { "\(max(5, (amount / per100g * 100 / 5).rounded() * 5).fr(0)) g" }
        switch self {
        case .protein:
            return "soit environ \(grams(25)) de viande ou de poisson (100 g en apportent environ 25 g)"
        case .carbs:
            return "soit environ \(grams(30)) de pâtes ou de riz cuits (100 g en apportent environ 30 g)"
        case .satFat:
            return "soit environ \(grams(17)) de fromage, ou \(grams(50)) de beurre"
        case .kcal:
            return "soit environ \(grams(150)) de pâtes cuites (150 kcal pour 100 g)"
        case .fiber:
            return "soit environ \(grams(3)) de légumes cuits (100 g en apportent environ 3 g)"
        }
    }

    /// Idée de plat quand le quota du jour est déjà atteint.
    var alternativeHint: String {
        switch self {
        case .protein:
            "Prends plutôt un plat sans viande, poisson, œuf ni fromage : des légumes avec du riz, des pâtes ou des pommes de terre, une soupe de légumes. Attention, les lentilles, pois chiches et le tofu sont riches en protéines eux aussi."
        case .carbs:
            "Prends plutôt des légumes (haricots verts, courgettes, salade, brocolis) avec ta viande ou ton poisson, sans féculent ni pain."
        case .satFat:
            "Prends plutôt un plat sans fromage, beurre, crème ni charcuterie : du poisson ou de la volaille, des légumes, un filet d'huile d'olive."
        case .kcal:
            "Prends plutôt un plat léger : une soupe ou une grande assiette de légumes, avec une petite portion de viande maigre ou de poisson."
        case .fiber:
            "Ajoute des légumes, un fruit ou du pain complet."
        }
    }
}

/// « 70 g », « 2 œufs ».
func quantityText(_ food: Food, _ quantity: Double, _ mode: QuantityMode) -> String {
    food.quantityText(quantity, mode)
}
