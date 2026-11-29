import Foundation

/// Aliment frais de la table Ciqual (ANSES) : légume, tubercule, légumineuse, champignon,
/// herbe fraîche ou fruit, cru ou cuit. Valeurs pour 100 g, telles que dans la table.
struct CiqualFood: Codable, Hashable, Identifiable {
    enum Group: String, Codable {
        case legume, champignon, herbe, tubercule, legumineuse, fruit
    }

    /// Code Ciqual de l'aliment (alim_code).
    var code: Int
    /// Nom complet dans la table.
    var ciqualName: String
    /// Nom raccourci affiché dans l'app (« Chou chinois pak choï ou pak choy, cuit »).
    var name: String
    var group: Group
    var carbs: Double
    var sugars: Double?
    var fiber: Double?
    var protein: Double
    var fat: Double?
    var satFat: Double?
    var salt: Double
    var kcal: Double?
    /// Calories absentes de la table, recalculées d'après les nutriments (règlement UE 1169/2011).
    var kcalComputed: Bool?
    /// Potassium en mg pour 100 g.
    var potassium: Double?
    var potassiumRich: Bool

    var id: Int { code }

    enum CodingKeys: String, CodingKey {
        case code
        case ciqualName = "nom"
        case name = "nomCourt"
        case group = "groupe"
        case carbs = "glucides"
        case sugars = "sucres"
        case fiber = "fibres"
        case protein = "proteines"
        case fat = "lipides"
        case satFat = "agSatures"
        case salt = "sel"
        case kcal
        case kcalComputed = "kcalCalcule"
        case potassium
        case potassiumRich = "potassiumRiche"
    }

    /// Identifiant stable tiré du code Ciqual : choisir deux fois le même aliment donne la même fiche
    /// (favori, dernière quantité).
    static func foodID(code: Int) -> UUID {
        UUID(uuidString: String(format: "C1A0A100-0000-4000-8000-%012d", code))!
    }

    /// Fiche aliment de l'app, avec le repère de la diététicienne : légumes et pommes de terre
    /// comptés en légume (150 g, 200 g pour les tubercules comme les pommes de terre par défaut),
    /// fruits en portions de 20 g de glucides, légumineuses en féculents (100 g).
    var food: Food {
        var food = Food(name: name, category: .legumes, carbs: carbs, protein: protein, salt: salt, kcal: kcal,
                        potassiumRich: potassiumRich)
        food.id = Self.foodID(code: code)
        food.fat = fat
        food.satFat = satFat
        food.fiber = fiber
        food.ciqualCode = code
        switch group {
        case .legume, .champignon:
            food.tracking = .legume
            food.servingGrams = 150
        case .herbe:
            food.servingGrams = 5
        case .tubercule:
            food.category = .feculents
            food.tracking = .legume
            food.servingGrams = 200
        case .legumineuse:
            food.category = .feculents
            food.servingGrams = 100
        case .fruit:
            food.category = .fruits
            food.tracking = .fruit
            food.servingGrams = DietGuide.fruitServing(carbs: carbs)
        }
        return food
    }

    /// Texte de provenance affiché sur la fiche.
    var sourceNote: String {
        var text = "Valeurs de la table \(FreshFoods.shortSource), code \(code) : « \(ciqualName) »."
        if let sugars { text += " Dont sucres : \(sugars.fr(2)) g pour 100 g." }
        if kcalComputed == true { text += " Calories absentes de la table, recalculées d'après les nutriments." }
        return text
    }
}

/// Catalogue des aliments frais, embarqué dans l'app (ciqual-frais.json, extrait de la table Ciqual).
enum FreshFoods {
    struct Catalog: Codable {
        var source: String
        var version: String
        var doi: String
        var licence: String
        var potassiumThresholdMg: Double
        var foods: [CiqualFood]

        enum CodingKeys: String, CodingKey {
            case source, version, doi, licence
            case potassiumThresholdMg = "seuilPotassiumMg"
            case foods = "aliments"
        }
    }

    static let shortSource = "Ciqual 2025 (ANSES)"

    /// Catalogue chargé une fois ; vide si le fichier manque (l'app reste utilisable).
    static let catalog: Catalog? = {
        guard let url = catalogURL(),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Catalog.self, from: data)
    }()

    /// Le fichier est dans l'app (Gluciprote) ou dans le paquet de ressources de GlucoprotKit (dans Loop).
    private static func catalogURL() -> URL? {
        if let url = Bundle.main.url(forResource: "ciqual-frais", withExtension: "json") { return url }
        let bundles = Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []
        for bundleURL in bundles {
            if let url = Bundle(url: bundleURL)?.url(forResource: "ciqual-frais", withExtension: "json") { return url }
        }
        return nil
    }

    static var all: [CiqualFood] { catalog?.foods ?? [] }

    /// Ligne « À propos des données ».
    static var aboutText: String {
        guard let catalog else { return "Aliments frais : catalogue Ciqual indisponible." }
        return "À propos des données : aliments frais (\(catalog.foods.count) légumes, fruits, légumineuses, champignons et herbes, crus et cuits) : \(catalog.source), \(catalog.version), \(catalog.licence) (\(catalog.doi))."
    }

    /// Texte replié pour la recherche : sans accents ni majuscules.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    /// Aliments frais dont le nom (court ou complet) contient tous les mots cherchés. Ceux dont le nom
    /// commence par la recherche d'abord, puis ceux dont un mot commence par elle, puis les autres ;
    /// par ordre alphabétique ensuite, pour garder ensemble le cru et le cuit d'un même légume.
    static func matching(_ search: String, in foods: [CiqualFood] = all) -> [CiqualFood] {
        let query = fold(search.trimmingCharacters(in: .whitespacesAndNewlines))
        let words = query.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard let first = words.first else { return [] }
        func rank(_ food: CiqualFood) -> Int? {
            let name = fold(food.name)
            let haystack = name + " " + fold(food.ciqualName)
            guard words.allSatisfy(haystack.contains) else { return nil }
            if name.hasPrefix(query) || name.hasPrefix(first) { return 0 }
            let separators = CharacterSet(charactersIn: " ,-'()")
            if name.components(separatedBy: separators).contains(where: { $0.hasPrefix(first) }) { return 1 }
            return 2
        }
        let ranked: [(food: CiqualFood, rank: Int)] = foods.compactMap { food in
            guard let rank = rank(food) else { return nil }
            return (food, rank)
        }
        let sorted = ranked.sorted { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            return left.food.name.localizedStandardCompare(right.food.name) == .orderedAscending
        }
        return sorted.map(\.food)
    }
}
