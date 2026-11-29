import Foundation

/// Sexe, pour la formule du métabolisme de base.
enum Sex: String, Codable, CaseIterable, Identifiable {
    case female, male

    var id: String { rawValue }

    var label: String {
        switch self {
        case .female: "Femme"
        case .male: "Homme"
        }
    }
}

/// Activité physique habituelle : multiplie le métabolisme de base.
enum ActivityLevel: String, Codable, CaseIterable, Identifiable {
    case sedentary, light, moderate, active

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sedentary: "Sédentaire (assise, peu de marche)"
        case .light: "Légère (marche, 1 à 2 séances par semaine)"
        case .moderate: "Modérée (3 à 5 séances par semaine)"
        case .active: "Intense (sport presque tous les jours)"
        }
    }

    var factor: Double {
        switch self {
        case .sedentary: 1.2
        case .light: 1.375
        case .moderate: 1.55
        case .active: 1.725
        }
    }
}

/// Objectif de poids : calories retirées chaque jour des besoins.
enum WeightPlan: String, Codable, CaseIterable, Identifiable {
    case maintain, gentleLoss, loss

    var id: String { rawValue }

    var label: String {
        switch self {
        case .maintain: "Garder mon poids"
        case .gentleLoss: "Perdre doucement (environ 1 kg par mois)"
        case .loss: "Perdre (environ 2 kg par mois)"
        }
    }

    /// 7 700 kcal ≈ 1 kg de graisse.
    var dailyDeficit: Double {
        switch self {
        case .maintain: 0
        case .gentleLoss: 250
        case .loss: 500
        }
    }
}

/// Façon d'atteindre le poids cible : un rythme choisi (la date est estimée) ou une date choisie (le rythme est calculé).
enum WeightGoalMode: String, Codable, CaseIterable, Identifiable {
    case pace, date

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pace: "Selon un rythme"
        case .date: "Selon une date"
        }
    }
}

/// Besoins estimés à partir du profil.
struct EnergyNeeds: Equatable {
    /// 7 700 kcal ≈ 1 kg de graisse.
    static let kcalPerKg = 7700.0
    /// Au-delà de 0,5 kg par semaine, le rythme est plus rapide que ce qui est généralement conseillé.
    static let maxAdvisedWeeklyLoss = 0.5

    var bmi: Double
    /// Métabolisme de base (Mifflin-St Jeor), en kcal par jour.
    var basal: Double
    /// Besoins du jour avec l'activité, pour garder son poids.
    var maintenance: Double
    /// Objectif du jour, jamais sous le métabolisme de base.
    var goal: Double
    /// Calories retirées chaque jour des besoins pour garder son poids.
    var deficit: Double
    /// Perte de poids attendue avec cet objectif, en kg par semaine.
    var weeklyLoss: Double
    /// Date à laquelle le poids cible serait atteint à ce rythme (nil sans poids cible ou sans perte).
    var estimatedDate: Date?
    /// Le poids actuel est déjà au poids cible ou en dessous.
    var targetReached: Bool
    /// La date choisie demande plus de 0,5 kg par semaine.
    var tooFast: Bool
    /// Le déficit demandé ferait passer sous le métabolisme de base : il a été réduit.
    var limitedByBasal: Bool
}

extension Settings {
    var age: Int? {
        guard birthYear > 1900 else { return nil }
        let year = Calendar.current.component(.year, from: .now)
        return year - birthYear
    }

    /// Un poids cible est renseigné et inférieur au poids actuel.
    var hasWeightTarget: Bool { targetWeightKg > 0 && weightKg > 0 }

    /// Kilos à perdre pour atteindre le poids cible (0 sans poids cible ou s'il est atteint).
    var kgToLose: Double { hasWeightTarget ? max(0, weightKg - targetWeightKg) : 0 }

    /// Calories à retirer par jour, avant la limite du métabolisme de base.
    private func requestedDeficit(now: Date) -> Double {
        guard hasWeightTarget else { return weightPlan.dailyDeficit }
        guard kgToLose > 0 else { return 0 }
        switch weightGoalMode {
        case .pace:
            return weightPlan.dailyDeficit
        case .date:
            let days = targetDate.timeIntervalSince(now) / 86_400
            // Date passée ou trop proche : on garde le rythme choisi plutôt qu'un déficit démesuré.
            guard days >= 1 else { return weightPlan.dailyDeficit }
            return kgToLose * EnergyNeeds.kcalPerKg / days
        }
    }

    /// nil tant que la taille, le poids, l'année de naissance ou le sexe manquent.
    var energyNeeds: EnergyNeeds? { energyNeeds(now: .now) }

    /// Métabolisme de base (Mifflin-St Jeor) à ce poids, non arrondi. nil tant que la taille,
    /// l'année de naissance ou le sexe manquent.
    func basalMetabolism(weightKg: Double) -> Double? {
        guard heightCm > 0, weightKg > 0, let age, let sex else { return nil }
        return 10 * weightKg + 6.25 * heightCm - 5 * Double(age) + (sex == .male ? 5 : -161)
    }

    func energyNeeds(now: Date) -> EnergyNeeds? {
        guard let basal = basalMetabolism(weightKg: weightKg) else { return nil }
        let maintenance = basal * activity.factor
        let requested = requestedDeficit(now: now)
        // Manger moins que son métabolisme de base fatigue et rend les hypos plus probables.
        let deficit = min(requested, max(0, maintenance - basal))
        let goal = maintenance - deficit
        let weeklyLoss = deficit * 7 / EnergyNeeds.kcalPerKg
        var estimatedDate: Date?
        if kgToLose > 0, deficit > 0 {
            let days = kgToLose * EnergyNeeds.kcalPerKg / deficit
            estimatedDate = Calendar.current.date(byAdding: .day, value: Int(days.rounded(.up)), to: now)
        }
        let meters = heightCm / 100
        return EnergyNeeds(
            bmi: weightKg / (meters * meters),
            basal: basal.rounded(),
            maintenance: maintenance.rounded(),
            goal: (goal / 10).rounded() * 10,
            deficit: deficit.rounded(),
            weeklyLoss: weeklyLoss,
            estimatedDate: estimatedDate,
            targetReached: hasWeightTarget && kgToLose == 0,
            tooFast: requested * 7 / EnergyNeeds.kcalPerKg > EnergyNeeds.maxAdvisedWeeklyLoss + 1e-9,
            limitedByBasal: requested > deficit + 0.5
        )
    }
}

extension Meal {
    /// « 520 kcal », ou « au moins 520 kcal » si un aliment n'a pas de calories connues.
    var kcalText: String {
        "\(hasUnknownKcal ? "au moins " : "")\(kcal.fr(0)) kcal"
    }
}

extension Store {
    /// Complète les graisses saturées et les fibres manquantes, comme les calories : aliments
    /// d'origine d'après leur nom, puis aliments des repas d'après l'aliment du même nom.
    func fillMissingLipids() {
        let defaults = Dictionary(DefaultFoods.all.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        if foods.contains(where: { $0.satFat == nil && defaults[$0.name.lowercased()]?.satFat != nil }) {
            foods = foods.map { food in
                var food = food
                if food.satFat == nil, let known = defaults[food.name.lowercased()] {
                    food.satFat = known.satFat
                    food.fiber = known.fiber
                }
                return food
            }
        }
        var known = Dictionary(foods.filter { $0.satFat != nil }.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        // Repas d'avant la 3.2 : « Riz » est devenu « Riz cuit ».
        for (old, new) in DefaultFoods.renamedIn32 where known[old.lowercased()] == nil {
            known[old.lowercased()] = known[new.lowercased()]
        }
        guard meals.contains(where: { $0.items.contains { $0.satFat == nil && known[$0.foodName.lowercased()] != nil } }) else { return }
        meals = meals.map { meal in
            var meal = meal
            meal.items = meal.items.map { item in
                var item = item
                if item.satFat == nil, let food = known[item.foodName.lowercased()] {
                    item.satFat = food.satFat.map { item.grams * $0 / 100 }
                    item.fiber = food.fiber.map { item.grams * $0 / 100 }
                }
                return item
            }
            return meal
        }
    }

    /// Complète les lipides manquants (ajoutés en 3.13) : aliments d'origine d'après leur nom,
    /// puis aliments des repas d'après leurs calories, sur le même calcul que les aliments.
    func fillMissingFat() {
        let defaults = Dictionary(DefaultFoods.all.map { ($0.name.lowercased(), $0.fat) }, uniquingKeysWith: { first, _ in first })
        if foods.contains(where: { $0.fat == nil && defaults[$0.name.lowercased()] != nil }) {
            foods = foods.map { food in
                var food = food
                if food.fat == nil, let known = defaults[food.name.lowercased()] { food.fat = known }
                return food
            }
        }
        guard meals.contains(where: { $0.items.contains { $0.fat == nil && $0.kcal != nil } }) else { return }
        meals = meals.map { meal in
            var meal = meal
            meal.items = meal.items.map { item in
                var item = item
                if item.fat == nil, let kcal = item.kcal {
                    item.fat = Food.fat(kcal: kcal, carbs: item.carbs, protein: item.protein, alcohol: item.alcohol ?? 0)
                }
                return item
            }
            return meal
        }
    }

    /// Complète les calories manquantes : aliments par défaut d'après leur nom, puis
    /// aliments des repas d'après l'aliment de la liste qui porte le même nom.
    func fillMissingCalories() {
        let defaults = Dictionary(DefaultFoods.all.map { ($0.name.lowercased(), $0.kcal) }, uniquingKeysWith: { first, _ in first })
        if foods.contains(where: { $0.kcal == nil && defaults[$0.name.lowercased()] != nil }) {
            foods = foods.map { food in
                var food = food
                if food.kcal == nil, let kcal = defaults[food.name.lowercased()] {
                    food.kcal = kcal
                }
                return food
            }
        }

        let known = Dictionary(foods.compactMap { food in food.kcal.map { (food.name.lowercased(), $0) } },
                               uniquingKeysWith: { first, _ in first })
        let needsUpdate = meals.contains { meal in
            meal.items.contains { $0.kcal == nil && known[$0.foodName.lowercased()] != nil }
        }
        guard needsUpdate else { return }
        meals = meals.map { meal in
            var meal = meal
            meal.items = meal.items.map { item in
                var item = item
                if item.kcal == nil, let per100g = known[item.foodName.lowercased()] {
                    item.kcal = item.grams * per100g / 100
                }
                return item
            }
            return meal
        }
    }
}
