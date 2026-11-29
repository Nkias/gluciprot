import Foundation

/// Contrôle de cohérence d'une fiche aliment (valeurs pour 100 g).
///
/// Origine : la fiche « Chou chinoi » d'Open Food Facts (code-barres 8712785501109) annonçait
/// 47 g de glucides, 6 g de lipides et 9 g de sel pour… 2 kcal. Recopiée telle quelle, elle a compté
/// 70 g de glucides pour 150 g de chou (au lieu de 3 g) et fait injecter environ 11 U de trop.
///
/// Une fiche douteuse n'est jamais corrigée ni bloquée : elle est signalée (badge sur la fiche,
/// alerte rouge dans le repas avant le bolus) pour être vérifiée.
enum FoodPlausibility {
    enum Issue: Equatable {
        /// Plus de 100 g de glucides pour 100 g.
        case carbsOverWeight(carbs: Double)
        /// Les glucides seuls apportent bien plus de calories que la fiche n'en annonce.
        case carbsOverCalories(carbs: Double, kcal: Double)
        /// Glucides, protéines, lipides (et alcool) dépassent nettement les calories annoncées.
        case nutrientsOverCalories(computed: Double, kcal: Double)
        /// Plus de 5 g de sel pour 100 g d'un légume.
        case saltyVegetable(salt: Double)

        /// « 47 g de glucides pour 2 kcal »
        var detail: String {
            switch self {
            case .carbsOverWeight(let carbs):
                "\(carbs.fr()) g de glucides pour 100 g"
            case .carbsOverCalories(let carbs, let kcal):
                "\(carbs.fr()) g de glucides pour \(kcal.fr(0)) kcal"
            case .nutrientsOverCalories(let computed, let kcal):
                "les nutriments font au moins \(computed.fr(0)) kcal, la fiche en annonce \(kcal.fr(0))"
            case .saltyVegetable(let salt):
                "\(salt.fr()) g de sel pour 100 g de légume"
            }
        }

        /// Message affiché dans le repas, avant le bolus.
        var mealWarning: String {
            "Fiche douteuse : \(detail). Vérifie avant d'injecter."
        }
    }

    /// Écart toléré entre les calories calculées et annoncées : arrondis, fibres, polyols…
    static let kcalTolerance = 0.25
    static let kcalMargin = 20.0
    static let vegetableSaltMax = 5.0

    /// Problèmes de la fiche, le plus parlant d'abord ; vide si elle est cohérente.
    /// `fat` et `alcohol` inconnus comptent pour 0 (on ne signale que ce qui est sûr).
    static func issues(carbs: Double, protein: Double, fat: Double?, alcohol: Double? = nil,
                       kcal: Double?, salt: Double, isVegetable: Bool) -> [Issue] {
        var issues: [Issue] = []
        if carbs > 100 { issues.append(.carbsOverWeight(carbs: carbs)) }
        if let kcal {
            let computed = 4 * carbs + 4 * protein + 9 * (fat ?? 0) + 7 * (alcohol ?? 0)
            if kcal < 4 * carbs - kcalMargin {
                issues.append(.carbsOverCalories(carbs: carbs, kcal: kcal))
            } else if computed > kcal * (1 + kcalTolerance) + kcalMargin {
                issues.append(.nutrientsOverCalories(computed: computed, kcal: kcal))
            }
        }
        if isVegetable && salt > vegetableSaltMax { issues.append(.saltyVegetable(salt: salt)) }
        return issues
    }

    static func issues(_ food: Food) -> [Issue] {
        issues(carbs: food.carbs, protein: food.protein, fat: food.fat, alcohol: food.alcohol,
               kcal: food.kcal, salt: food.salt,
               isVegetable: food.category == .legumes || food.tracking == .legume)
    }

    /// Aliment d'un repas enregistré : ses valeurs ramenées à 100 g.
    static func issues(_ item: MealItem) -> [Issue] {
        guard item.grams > 0 else { return [] }
        let per100 = 100 / item.grams
        return issues(carbs: item.carbs * per100, protein: item.protein * per100, fat: item.fat.map { $0 * per100 },
                      alcohol: item.alcohol.map { $0 * per100 }, kcal: item.kcal.map { $0 * per100 },
                      salt: item.salt * per100, isVegetable: item.tracking == .legume)
    }
}

extension Food {
    /// Premier problème de cohérence de la fiche, nil si elle paraît juste.
    var plausibilityIssue: FoodPlausibility.Issue? { FoodPlausibility.issues(self).first }
}
