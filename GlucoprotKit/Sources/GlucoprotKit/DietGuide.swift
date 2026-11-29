import Foundation

/// Repères de la diététicienne : proposés à la création d'une fiche, réparés au lancement,
/// et recalculés dans les repas quand la fiche change.
enum DietGuide {
    /// Repère proposé pour une fiche : ce qu'elle compte, le poids d'une portion, sa catégorie.
    struct Suggestion: Equatable {
        var tracking: Tracking
        var servingGrams: Double?
        var category: FoodCategory?
    }

    // MARK: Repère proposé

    /// D'après les catégories d'Open Food Facts (`categories_tags`, avec leurs parents) :
    /// fromages 30 g ; yaourts, fromages blancs, desserts lactés 125 g, lait 150 g ;
    /// légumes 150 g (pas les chips ni les frites) ; fruits, compotes et jus : 20 g de glucides.
    static func suggestion(tags: [String], carbs: Double) -> Suggestion? {
        let tags = Set(tags.map { $0.lowercased() })
        func has(_ names: String...) -> Bool { names.contains { tags.contains($0) } }
        // Laitages avant les fromages : le fromage blanc est rangé parmi les fromages frais.
        if has("en:yogurts", "en:fromages-blancs", "en:petits-suisses", "en:dairy-desserts") {
            return Suggestion(tracking: .laitage, servingGrams: 125, category: .laitages)
        }
        if has("en:milks") {
            return Suggestion(tracking: .laitage, servingGrams: 150, category: .laitages)
        }
        if has("en:cheeses") {
            return Suggestion(tracking: .fromage, servingGrams: 30, category: .laitages)
        }
        let processedPotato = tags.contains { $0.contains("crisps") || $0.contains("chips") || $0.contains("fries") }
        if has("en:vegetables", "en:fresh-vegetables", "en:frozen-vegetables", "en:canned-vegetables") && !processedPotato {
            return Suggestion(tracking: .legume, servingGrams: 150, category: .legumes)
        }
        if has("en:dried-fruits", "en:nuts") { return nil }
        if has("en:fruit-juices") {
            return Suggestion(tracking: .fruit, servingGrams: fruitServing(carbs: carbs), category: .boissons)
        }
        if has("en:fruits", "en:fresh-fruits", "en:compotes") {
            return Suggestion(tracking: .fruit, servingGrams: fruitServing(carbs: carbs), category: .fruits)
        }
        return nil
    }

    /// D'après la catégorie trouvée par la recherche web ou la photo, qui ne distingue pas
    /// un fromage d'un yaourt : pour les laitages, le nom tranche, sinon rien n'est proposé.
    static func suggestion(category: FoodCategory, name: String, carbs: Double) -> Suggestion? {
        switch category {
        case .legumes:
            return Suggestion(tracking: .legume, servingGrams: 150)
        case .fruits:
            return Suggestion(tracking: .fruit, servingGrams: fruitServing(carbs: carbs))
        case .laitages:
            let name = name.lowercased()
            if ["yaourt", "yogourt", "skyr", "fromage blanc", "petit-suisse", "dessert lacté", "crème dessert"].contains(where: name.contains) {
                return Suggestion(tracking: .laitage, servingGrams: 125)
            }
            if name.contains("fromage") { return Suggestion(tracking: .fromage, servingGrams: 30) }
            return nil
        default:
            return nil
        }
    }

    /// Portion de fruit : le poids qui apporte 20 g de glucides, arrondi à 5 g (nil sans glucides).
    static func fruitServing(carbs: Double) -> Double? {
        guard carbs > 0 else { return nil }
        return (2000 / carbs / 5).rounded() * 5
    }

    /// Fiche avec le repère proposé, sauf si elle en a déjà un.
    static func applying(_ suggestion: Suggestion?, to food: Food) -> Food {
        guard food.tracking == nil, let suggestion else { return food }
        var food = food
        food.tracking = suggestion.tracking
        food.servingGrams = suggestion.servingGrams
        if let category = suggestion.category { food.category = category }
        return food
    }

    // MARK: Réparation au lancement

    /// Fiches sans repère dont le code-barres est celui d'une fiche de la liste de départ qui en a un :
    /// elles reprennent son repère, sa portion et sa catégorie. Une seule fois par fiche
    /// (`alreadyRepaired`), pour ne pas revenir sur un « Rien » choisi ensuite.
    static func repairedFoods(_ foods: [Food], defaults: [Food], alreadyRepaired: Set<UUID>) -> [Food] {
        let byBarcode = Dictionary(defaults.compactMap { food in food.barcode.map { ($0, food) } },
                                   uniquingKeysWith: { first, _ in first })
        return foods.compactMap { food in
            guard food.tracking == nil, !alreadyRepaired.contains(food.id),
                  let barcode = food.barcode, let known = byBarcode[barcode], let tracking = known.tracking else { return nil }
            var food = food
            food.tracking = tracking
            food.servingGrams = known.servingGrams
            food.category = known.category
            return food
        }
    }

    // MARK: Repas recalculés

    /// Les repas figent le repère et les portions à la saisie : quand la fiche change, ceux du même
    /// aliment (retrouvé par son nom) prennent le nouveau repère et `portions = grammes / portion`.
    static func reapplyTracking(of food: Food, to meals: [Meal]) -> [Meal] {
        let serving = food.servingGrams ?? 0
        return meals.map { meal in
            var meal = meal
            meal.items = meal.items.map { item in
                guard item.foodName.localizedCaseInsensitiveCompare(food.name) == .orderedSame else { return item }
                var item = item
                item.tracking = food.tracking
                item.portions = serving > 0 ? item.grams / serving : 0
                item.drink = food.isDrink ? true : nil
                return item
            }
            return meal
        }
    }

    /// Comme `reapplyTracking(of:to:)`, sauf si plusieurs fiches portent ce nom (casse ignorée) :
    /// les repas ne gardent que le nom, on ne saurait pas de quelle fiche ils viennent.
    static func reapplyTracking(of food: Food, to meals: [Meal], foods: [Food]) -> [Meal] {
        let sameName = foods.filter { $0.name.localizedCaseInsensitiveCompare(food.name) == .orderedSame }
        guard sameName.count <= 1 else { return meals }
        return reapplyTracking(of: food, to: meals)
    }

    /// Fiche enregistrée (modifiée ou nouvelle) : si son repère, sa portion ou sa catégorie
    /// a changé, les repas déjà enregistrés de cet aliment sont recomptés.
    static func upserting(_ food: Food, foods: [Food], meals: [Meal]) -> (foods: [Food], meals: [Meal]) {
        var foods = foods
        guard let index = foods.firstIndex(where: { $0.id == food.id }) else { return (foods + [food], meals) }
        let previous = foods[index]
        foods[index] = food
        guard previous.tracking != food.tracking || previous.servingGrams != food.servingGrams
                || previous.category != food.category else { return (foods, meals) }
        return (foods, reapplyTracking(of: food, to: meals, foods: foods))
    }

    // MARK: Réparation au lancement, une fois par fiche

    /// Fiches déjà réparées, gardées dans l'App Group : Gluciprote et Loop partagent les mêmes fiches.
    static let repairedKey = "glucoprot.foods.trackingRepaired"

    /// Répare les fiches (`repairedFoods`), recompte leurs repas et retient les fiches réparées dans `flags`.
    static func repairTracking(foods: [Food], meals: [Meal], flags: UserDefaults) -> (foods: [Food], meals: [Meal]) {
        let done = Set((flags.stringArray(forKey: repairedKey) ?? []).compactMap(UUID.init(uuidString:)))
        let repaired = repairedFoods(foods, defaults: DefaultFoods.all, alreadyRepaired: done)
        guard !repaired.isEmpty else { return (foods, meals) }
        var foods = foods
        for food in repaired {
            if let index = foods.firstIndex(where: { $0.id == food.id }) { foods[index] = food }
        }
        var meals = meals
        for food in repaired { meals = reapplyTracking(of: food, to: meals, foods: foods) }
        flags.set(done.map(\.uuidString) + repaired.map(\.id.uuidString), forKey: repairedKey)
        return (foods, meals)
    }

    /// Ancienne fiche d'une boisson par défaut (« Vin rouge » rangé dans Autres, sans verre ni alcool) :
    /// repasse en Boissons, avec l'unité, le volume et l'alcool de la fiche par défaut s'ils manquent.
    /// Les valeurs nutritionnelles saisies sont gardées, sauf des glucides et protéines à 0 (fiche incomplète).
    static func repairedDrinks(_ foods: [Food], defaults: [Food] = DefaultFoods.all) -> [Food] {
        let drinks = Dictionary(defaults.filter(\.isDrink).map { ($0.name.lowercased(), $0) },
                                uniquingKeysWith: { first, _ in first })
        return foods.map { food in
            guard food.recipe == nil, let known = drinks[food.name.lowercased()] else { return food }
            var food = food
            // Glucides et protéines à 0 sur une ancienne fiche : ceux de la fiche par défaut (Ciqual).
            if food.carbs == 0 && food.protein == 0 && (known.carbs > 0 || known.protein > 0) {
                food.carbs = known.carbs
                food.protein = known.protein
            }
            food.category = .boissons
            if !food.canCount {
                food.unit = known.unit
                food.unitGrams = known.unitGrams
                food.servingGrams = known.servingGrams
            }
            if food.alcohol == nil { food.alcohol = known.alcohol }
            return food
        }
    }

    /// Boissons des repas d'avant la 3.14 : reconnues d'après la fiche du même nom, pour les afficher en cl.
    static func markingDrinks(_ meals: [Meal], foods: [Food]) -> [Meal] {
        let drinks = Set(foods.filter(\.isDrink).map { $0.name.lowercased() })
        return meals.map { meal in
            var meal = meal
            meal.items = meal.items.map { item in
                var item = item
                if item.drink == nil && drinks.contains(item.foodName.lowercased()) { item.drink = true }
                return item
            }
            return meal
        }
    }
}

extension Store {
    /// Espace partagé avec Loop (même suite que `UnmatchedInsulin`), ou les réglages de l'app à défaut.
    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: AppGroup.identifier) ?? .standard
    }

    /// Au lancement : répare les fiches scannées sans repère (`DietGuide.repairTracking`), recalcule
    /// leurs repas, range en Boissons les anciennes fiches de boissons, et reconnaît les boissons des anciens repas.
    func repairTracking() {
        let repaired = DietGuide.repairTracking(foods: foods, meals: meals, flags: Self.sharedDefaults)
        if repaired.foods != foods { foods = repaired.foods }
        let drinks = DietGuide.repairedDrinks(foods)
        if drinks != foods { foods = drinks }
        let marked = DietGuide.markingDrinks(repaired.meals, foods: foods)
        if marked != meals { meals = marked }
    }
}
