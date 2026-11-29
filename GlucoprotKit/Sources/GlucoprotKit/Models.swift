import Foundation

enum FoodCategory: String, Codable, CaseIterable, Identifiable {
    case platsMaison, feculents, pains, viennoiseries, viandes, laitages, legumes, fruits, fruitsSecs, sucres, glaces, boissons, transformes, autres

    var id: String { rawValue }

    var label: String {
        switch self {
        case .platsMaison: "Plats maison"
        case .feculents: "Féculents (poids cuit)"
        case .pains: "Pains et biscottes"
        case .viennoiseries: "Viennoiseries et pâtisseries"
        case .viandes: "Viandes, poissons, œufs"
        case .laitages: "Produits laitiers et desserts lactés"
        case .legumes: "Légumes"
        case .fruits: "Fruits"
        case .fruitsSecs: "Fruits secs et oléagineux"
        case .sucres: "Sucre, chocolat et confiseries"
        case .glaces: "Glaces"
        case .boissons: "Boissons"
        case .transformes: "Produits transformés"
        case .autres: "Autres"
        }
    }

    var emoji: String {
        switch self {
        case .platsMaison: "🍲"
        case .feculents: "🍝"
        case .pains: "🥖"
        case .viennoiseries: "🥐"
        case .viandes: "🍗"
        case .laitages: "🥛"
        case .legumes: "🥦"
        case .fruits: "🍎"
        case .fruitsSecs: "🥜"
        case .sucres: "🍫"
        case .glaces: "🍦"
        case .boissons: "🥤"
        case .transformes: "🏷️"
        case .autres: "🍽️"
        }
    }
}

/// Repère quotidien de la diététicienne dans lequel un aliment est compté.
enum Tracking: String, Codable, CaseIterable, Identifiable {
    /// Compté en grammes (repère : 120 g par jour).
    case viande
    /// Compté en portions (repère : 2 à 3 par jour, fromage compris).
    case laitage
    /// Compté en portions de laitage et de fromage (repère : 1 fromage maximum).
    case fromage
    /// Compté en portions (repère : 2 par jour).
    case fruit
    /// Compté en portions (repère : 2 portions de légumes ou pommes de terre par jour).
    case legume

    var id: String { rawValue }

    var label: String {
        switch self {
        case .viande: "Viande, poisson, œufs"
        case .laitage: "Produit laitier"
        case .fromage: "Fromage"
        case .fruit: "Fruit"
        case .legume: "Légume ou pomme de terre"
        }
    }
}

enum QuantityMode: String, Codable {
    case grams, units
}

/// Aliment prédéfini. Les valeurs nutritionnelles sont toujours pour 100 g ; une unité de
/// comptage (« pièce », « biscotte »…) avec son poids permet de saisir un nombre.
struct Food: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var category: FoodCategory = .autres
    var carbs: Double
    var protein: Double
    var salt: Double = 0
    /// Énergie pour 100 g, en kcal. nil si inconnue (aliment créé avant l'ajout des calories).
    var kcal: Double?
    var unit: String?
    var unitGrams: Double?
    /// Poids d'une portion : grammage proposé par défaut, et base du compte des portions
    /// de fruits, laitages et légumes.
    var servingGrams: Double?
    var tracking: Tracking?
    var potassiumRich = false
    var isFavorite = false
    /// Dernière quantité enregistrée dans un repas, proposée la fois suivante.
    var lastQuantity: Double?
    var lastMode: QuantityMode?
    /// Code-barres (EAN) d'un produit scanné, pour le reconnaître au scan suivant.
    var barcode: String?
    /// Lipides (matières grasses) pour 100 g, écrits dans Santé (nil : inconnus).
    var fat: Double?
    /// Acides gras saturés et fibres pour 100 g, pour le suivi du cholestérol (nil : inconnus).
    var satFat: Double?
    var fiber: Double?
    /// Ingrédients d'un plat maison créé dans l'app ; nil pour un aliment ordinaire.
    var recipe: Recipe?
    /// Alcool pour 100 g (nil : pas d'alcool, ou inconnu). 7 kcal par gramme.
    var alcohol: Double?
    /// Code de l'aliment dans la table Ciqual, pour un aliment frais tiré du catalogue (`FreshFoods`).
    var ciqualCode: Int?

    /// Vrai si l'aliment peut se saisir en nombre d'unités.
    var canCount: Bool { unit != nil && (unitGrams ?? 0) > 0 }

    var defaultMode: QuantityMode {
        if let lastMode, lastMode == .grams || canCount { return lastMode }
        return canCount ? .units : .grams
    }

    func defaultQuantity(_ mode: QuantityMode) -> Double {
        if mode == lastMode, let lastQuantity, lastQuantity > 0 { return lastQuantity }
        return mode == .units ? 1 : (servingGrams ?? unitGrams ?? 100)
    }

    /// « 2 biscottes », « 150 g », « 1 verre (12,5 cl) » : la quantité proposée par défaut.
    var defaultQuantityText: String {
        let mode = defaultMode
        return quantityText(defaultQuantity(mode), mode)
    }

    /// Quantité saisie dans un mode, comme dans les repas : « 25 cl », « 2 verres (25 cl) ».
    func quantityText(_ quantity: Double, _ mode: QuantityMode) -> String {
        guard mode == .units else { return amountText(grams: quantity) }
        let text = "\(quantity.fr()) \(unitLabel(mode).pluralized(for: quantity))"
        return isDrink ? "\(text) (\(amountText(grams: grams(quantity, mode))))" : text
    }

    // MARK: Boissons

    /// Boisson : la saisie au poids se fait en cl (1 cl = 10 g). Les quantités restent
    /// enregistrées en grammes, seuls l'affichage et la saisie changent.
    var isDrink: Bool { category == .boissons }

    /// Unité affichée pour la saisie : « cl » pour une boisson au poids.
    func displayUnit(_ mode: QuantityMode) -> String {
        mode == .grams && isDrink ? "cl" : unitLabel(mode)
    }

    /// Quantité enregistrée (grammes ou nombre) telle qu'elle s'affiche.
    func displayQuantity(_ quantity: Double, _ mode: QuantityMode) -> Double {
        mode == .grams && isDrink ? quantity / 10 : quantity
    }

    /// Quantité saisie à l'écran, ramenée à ce qui est enregistré.
    func storedQuantity(_ displayed: Double, _ mode: QuantityMode) -> Double {
        mode == .grams && isDrink ? displayed * 10 : displayed
    }

    /// « 150 g », ou « 15 cl » pour une boisson (`digits` : décimales des grammes).
    func amountText(grams: Double, digits: Int = 1) -> String {
        isDrink ? "\((grams / 10).fr()) cl" : "\(grams.fr(digits)) g"
    }

    func grams(_ quantity: Double, _ mode: QuantityMode) -> Double {
        mode == .units ? quantity * (unitGrams ?? 0) : quantity
    }

    /// Convertit une quantité d'un mode de saisie à l'autre (grammes ↔ nombre).
    func convert(_ quantity: Double, from: QuantityMode, to: QuantityMode) -> Double {
        guard from != to, let unitGrams, unitGrams > 0 else { return quantity }
        if to == .grams { return (quantity * unitGrams).rounded() }
        return ((quantity / unitGrams) * 10).rounded() / 10
    }

    func unitLabel(_ mode: QuantityMode) -> String {
        mode == .units ? (unit ?? "") : "g"
    }

    /// Lipides pour 100 g déduits des calories, quand l'étiquette ne les donne pas :
    /// 4 kcal par gramme de glucides ou de protéines, 7 par gramme d'alcool, 9 par gramme de lipides.
    var estimatedFat: Double? {
        kcal.map { Self.fat(kcal: $0, carbs: carbs, protein: protein, alcohol: alcohol ?? 0) }
    }

    /// Même calcul pour n'importe quelle quantité (100 g d'aliment, ou un aliment de repas).
    /// Sans l'alcool, un vin aurait environ 8 g de lipides pour 100 g.
    static func fat(kcal: Double, carbs: Double, protein: Double, alcohol: Double = 0) -> Double {
        (max(0, kcal - 4 * carbs - 4 * protein - 7 * alcohol) / 9 * 10).rounded() / 10
    }

    /// Valeur pour une unité, à partir d'une valeur pour 100 g.
    func perUnit(_ per100g: Double) -> Double? {
        unitGrams.map { per100g * $0 / 100 }
    }

    func item(quantity: Double, mode: QuantityMode) -> MealItem {
        let grams = grams(quantity, mode)
        var portions = 0.0
        if let servingGrams, servingGrams > 0 {
            portions = grams / servingGrams
        }
        return MealItem(
            foodName: name,
            quantity: quantity,
            unit: unitLabel(mode),
            grams: grams,
            carbs: grams * carbs / 100,
            protein: grams * protein / 100,
            salt: grams * salt / 100,
            kcal: kcal.map { grams * $0 / 100 },
            fat: (fat ?? estimatedFat).map { grams * $0 / 100 },
            satFat: satFat.map { grams * $0 / 100 },
            fiber: fiber.map { grams * $0 / 100 },
            tracking: tracking,
            portions: portions,
            potassiumRich: potassiumRich,
            alcohol: alcohol.map { grams * $0 / 100 },
            drink: isDrink ? true : nil
        )
    }
}

/// Aliment tel qu'il a été mangé dans un repas enregistré.
struct MealItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var foodName: String
    var quantity: Double
    var unit: String
    var grams: Double
    var carbs: Double
    var protein: Double
    var salt: Double
    /// nil si l'aliment n'avait pas de calories connues.
    var kcal: Double?
    /// Lipides en g ; nil si inconnus.
    var fat: Double?
    /// Acides gras saturés et fibres, en g ; nil si inconnus.
    var satFat: Double?
    var fiber: Double?
    var tracking: Tracking?
    var portions: Double
    var potassiumRich: Bool
    /// Alcool en g ; nil : pas d'alcool (ou repas enregistré avant son suivi).
    var alcohol: Double?
    /// Boisson : `quantity` et `grams` restent en grammes, affichés en cl (1 cl = 10 g).
    /// nil pour un aliment, ou une boisson d'avant la 3.14 pas encore reconnue (`DietGuide.markingDrinks`).
    var drink: Bool?

    /// « 150 g », « 2 biscottes », « 25 cl », « 2 verres (25 cl) »…
    var quantityText: String {
        let isDrink = drink == true
        if unit == "g" {
            return isDrink ? "\((quantity / 10).fr()) cl" : "\(quantity.fr()) g"
        }
        let text = "\(quantity.fr()) \(unit.pluralized(for: quantity))"
        return isDrink ? "\(text) (\((grams / 10).fr()) cl)" : text
    }
}

/// Moment de la journée d'un repas.
enum MealMoment: String, Codable, CaseIterable, Identifiable {
    case breakfast, morningSnack, lunch, afternoonSnack, dinner, eveningSnack

    var id: String { rawValue }

    var label: String {
        switch self {
        case .breakfast: "Petit-déjeuner"
        case .morningSnack: "Collation du matin"
        case .lunch: "Déjeuner"
        case .afternoonSnack: "Goûter"
        case .dinner: "Dîner"
        case .eveningSnack: "Collation du soir"
        }
    }

    var emoji: String {
        switch self {
        case .breakfast: "☕️"
        case .morningSnack: "🍏"
        case .lunch: "🍽️"
        case .afternoonSnack: "🍪"
        case .dinner: "🌙"
        case .eveningSnack: "🫖"
        }
    }

    var title: String { "\(emoji) \(label)" }

    /// Moment proposé selon l'heure : petit-déjeuner de 5 h à 10 h, collation jusqu'à 11 h 30,
    /// déjeuner jusqu'à 14 h 30, goûter jusqu'à 18 h 30, dîner jusqu'à 21 h 30, puis collation du soir.
    static func suggested(for date: Date, calendar: Calendar = .current) -> MealMoment {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        switch minutes {
        case 300..<600: return .breakfast
        case 600..<690: return .morningSnack
        case 690..<870: return .lunch
        case 870..<1110: return .afternoonSnack
        case 1110..<1290: return .dinner
        default: return .eveningSnack
        }
    }
}

/// Repas enregistré dans le journal.
struct Meal: Identifiable, Codable, Hashable {
    var id = UUID()
    var date: Date
    var items: [MealItem]
    var glucose: Double?
    var bolus: Double
    /// Absent pour les repas enregistrés avant l'ajout des moments : déduit de l'heure.
    var moment: MealMoment?
    /// Bolus injecté au stylo alors qu'une pompe est configurée (jamais envoyé à la pompe). Absent : selon le mode.
    var byPen: Bool?

    var resolvedMoment: MealMoment { moment ?? .suggested(for: date) }

    var carbs: Double { items.reduce(0) { $0 + $1.carbs } }
    var protein: Double { items.reduce(0) { $0 + $1.protein } }
    var salt: Double { items.reduce(0) { $0 + $1.salt } }
    /// Calories connues du repas (les aliments sans calories comptent pour 0).
    var kcal: Double { items.reduce(0) { $0 + ($1.kcal ?? 0) } }
    var hasUnknownKcal: Bool { items.contains { $0.kcal == nil } }
    /// Alcool du repas, en g (0 sans boisson alcoolisée).
    var alcohol: Double { items.reduce(0) { $0 + ($1.alcohol ?? 0) } }
    /// Lipides du repas, nil si un aliment ne les connaît pas (pas de total faux dans Santé).
    var fat: Double? { items.contains { $0.fat == nil } ? nil : items.reduce(0) { $0 + ($1.fat ?? 0) } }
}

/// Mesure de glycémie datée, toujours enregistrée en mg/dL (indépendante de l'unité affichée).
struct GlucoseReading: Identifiable, Codable, Hashable {
    enum Source: String, Codable {
        /// Saisie dans l'écran Repas.
        case manual
        /// Récupérée du capteur FreeStyle Libre via LibreLinkUp.
        case libre
        /// Lue dans Loop (le capteur configuré dans Loop).
        case loop

        var isSensor: Bool { self != .manual }
    }

    var id = UUID()
    var date: Date
    var mgdl: Double
    var source: Source

    func value(in unit: GlucoseUnit) -> Double { mgdl * unit.fromMgdl }
}

/// Repas favori : une liste d'aliments avec leur quantité, à ajouter d'une touche.
struct MealTemplate: Identifiable, Codable, Hashable {
    struct Entry: Codable, Hashable {
        var foodID: UUID
        var quantity: Double
        var mode: QuantityMode
    }

    /// Favori : repas qui revient souvent. Type : repas à refaire au prochain repas
    /// (le dîner d'hier remangé ce midi).
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case favorite, repeatable

        var id: String { rawValue }

        var title: String {
            switch self {
            case .favorite: "Repas favoris"
            case .repeatable: "Repas types"
            }
        }

        var singular: String {
            switch self {
            case .favorite: "repas favori"
            case .repeatable: "repas type"
            }
        }

        var symbol: String {
            switch self {
            case .favorite: "star.square.on.square"
            case .repeatable: "arrow.triangle.2.circlepath"
            }
        }
    }

    var id = UUID()
    var name: String
    var moment: MealMoment
    var entries: [Entry]
    var kind = Kind.favorite

    init(name: String, moment: MealMoment, entries: [Entry], kind: Kind = .favorite) {
        self.name = name
        self.moment = moment
        self.entries = entries
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey {
        case id, name, moment, entries, kind
    }

    /// `kind` est absent des repas favoris enregistrés avant l'ajout des repas types.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        moment = try container.decode(MealMoment.self, forKey: .moment)
        entries = try container.decode([Entry].self, forKey: .entries)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .favorite
    }
}

/// Totaux d'une journée pour les repères de la diététicienne.
struct DayTotals {
    var carbs = 0.0
    var protein = 0.0
    var salt = 0.0
    var kcal = 0.0
    /// Un aliment au moins n'a pas de calories connues : `kcal` est un minimum.
    var hasUnknownKcal = false
    /// Lipides en g ; un aliment au moins sans lipides connus : `fat` est un minimum.
    var fat = 0.0
    var hasUnknownFat = false
    var insulin = 0.0
    var meatGrams = 0.0
    var dairyPortions = 0.0
    var cheesePortions = 0.0
    var fruitPortions = 0.0
    var vegetablePortions = 0.0
    /// Pour le cholestérol : acides gras saturés et fibres, en g.
    var satFat = 0.0
    var fiber = 0.0
    /// Un aliment au moins n'a pas de graisses saturées connues : `satFat` et `fiber` sont des minimums.
    var hasUnknownLipids = false
    /// Aliments très riches en potassium mangés dans la journée, sans doublon.
    var potassiumFoods: [String] = []

    init(meals: [Meal]) {
        for meal in meals {
            insulin += meal.bolus
            for item in meal.items {
                carbs += item.carbs
                protein += item.protein
                salt += item.salt
                kcal += item.kcal ?? 0
                if item.kcal == nil { hasUnknownKcal = true }
                fat += item.fat ?? 0
                if item.fat == nil { hasUnknownFat = true }
                satFat += item.satFat ?? 0
                fiber += item.fiber ?? 0
                if item.satFat == nil { hasUnknownLipids = true }
                switch item.tracking {
                case .viande: meatGrams += item.grams
                case .laitage: dairyPortions += item.portions
                case .fromage:
                    dairyPortions += item.portions
                    cheesePortions += item.portions
                case .fruit: fruitPortions += item.portions
                case .legume: vegetablePortions += item.portions
                case nil: break
                }
                if item.potassiumRich && !potassiumFoods.contains(item.foodName) {
                    potassiumFoods.append(item.foodName)
                }
            }
        }
    }
}

/// Algorithme de la prévision principale de Gluciprote. La prévision de Trio (oref1) n'est jamais
/// principale : elle s'affiche à part (Autre › Prévision), sans alerte.
enum ForecastAlgorithm: String, Codable, CaseIterable, Identifiable {
    /// Modèle « sur mesure » ajusté aux données d'André (`CustomForecast`), par défaut.
    case custom
    /// Modèle v2 de Gluciprote : absorption des glucides observée sur le capteur, élan sur 15 min.
    case v2
    /// Portage de l'algorithme de Loop (`LoopForecast`), gardé pour la comparaison.
    case loop

    var id: String { rawValue }
    var label: String {
        switch self {
        case .custom: "Gluciprote"
        case .v2: "Gluciprote v2"
        case .loop: "Loop (portage)"
        }
    }
}

/// Courbes d'insuline de Loop (ExponentialInsulinModelPreset, mêmes valeurs brutes).
enum InsulinModel: String, Codable, CaseIterable, Identifiable {
    case rapidActingAdult, rapidActingChild, fiasp, lyumjev, afrezza

    var id: String { rawValue }

    /// Pic d'action, pour l'app seule (dans Loop, pic et durée arrivent avec l'historique daté de Loop). Mêmes
    /// valeurs que `ExponentialInsulinModelPreset.peakActivity`.
    var peakMinutes: Double {
        switch self {
        case .rapidActingAdult: 75
        case .rapidActingChild: 65
        case .fiasp, .lyumjev: 55
        case .afrezza: 29
        }
    }

    var label: String {
        switch self {
        case .rapidActingAdult: "Rapide, adulte (Humalog, NovoRapid, Apidra)"
        case .rapidActingChild: "Rapide, enfant"
        case .fiasp: "Fiasp"
        case .lyumjev: "Lyumjev"
        case .afrezza: "Afrezza (inhalée)"
        }
    }
}

/// Réglage d'insuline en vigueur à partir de `date` : durée d'action, pic et délai (courbe exponentielle de Loop).
/// Dans Loop, copie de l'historique daté de Loop (`InsulinActionHistory`, Réglages › Durée d'action de l'insuline).
public struct InsulinActionEntry: Codable, Hashable {
    public var date: Date
    public var durationMinutes: Double
    public var peakMinutes: Double
    public var delayMinutes: Double

    public init(date: Date, durationMinutes: Double, peakMinutes: Double, delayMinutes: Double) {
        self.date = date
        self.durationMinutes = durationMinutes
        self.peakMinutes = peakMinutes
        self.delayMinutes = delayMinutes
    }

    var curve: LoopForecast.InsulinCurve {
        LoopForecast.InsulinCurve(actionDuration: durationMinutes * 60, peak: peakMinutes * 60, delay: delayMinutes * 60)
    }
}

extension Settings {
    /// « 4 h », « 4 h 30 ».
    static func hoursText(_ hours: Double) -> String {
        let minutes = Int((hours * 60).rounded())
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    /// Délai de Loop avant que l'insuline n'agisse (`ExponentialInsulinModelPreset.delay`), pour l'app seule.
    static let insulinDelayMinutes = 10.0

    /// Courbe d'insuline d'une dose injectée à `date` : le réglage en vigueur à cette date. Chaque dose garde la
    /// durée de son injection ; un changement ne vaut que pour l'avenir.
    func insulinCurve(at date: Date) -> LoopForecast.InsulinCurve {
        if let entry = insulinActions.last(where: { $0.date <= date }) ?? insulinActions.first { return entry.curve }
        return LoopForecast.InsulinCurve(actionDuration: insulinDurationHours * 3600,
                                         peak: (insulinModel ?? .rapidActingAdult).peakMinutes * 60,
                                         delay: Self.insulinDelayMinutes * 60)
    }

    /// Durée pendant laquelle une dose injectée à `date` agit encore, délai compris.
    func insulinActiveDuration(at date: Date) -> TimeInterval {
        let curve = insulinCurve(at: date)
        return curve.actionDuration + curve.delay
    }

    /// Plus longue durée d'action de l'historique, délai compris : au-delà, aucune dose n'agit plus.
    var longestInsulinActiveDuration: TimeInterval {
        (insulinActions.map { ($0.durationMinutes + $0.delayMinutes) * 60 }
            + [insulinActiveDuration(at: .now)]).max() ?? 0
    }

    /// App seule : nouvelle durée, valable pour les doses injectées à partir de `date` ; les précédentes gardent
    /// la leur (la première fois, l'ancienne durée est notée pour tout ce qui précède).
    mutating func setInsulinDuration(hours: Double, at date: Date = .now) {
        guard hours != insulinDurationHours else { return }
        let peak = (insulinModel ?? .rapidActingAdult).peakMinutes
        if insulinActions.isEmpty {
            insulinActions = [InsulinActionEntry(date: .distantPast, durationMinutes: insulinDurationHours * 60,
                                                 peakMinutes: peak, delayMinutes: Self.insulinDelayMinutes)]
        }
        insulinActions.append(InsulinActionEntry(date: date, durationMinutes: hours * 60, peakMinutes: peak,
                                                 delayMinutes: Self.insulinDelayMinutes))
        insulinDurationHours = hours
    }
}

enum GlucoseUnit: String, Codable, CaseIterable, Identifiable {
    case mgdl, gl, mmol

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mgdl: "mg/dL"
        case .gl: "g/L"
        case .mmol: "mmol/L"
        }
    }

    /// Multiplicateur pour passer d'une valeur en mg/dL à cette unité.
    var fromMgdl: Double {
        switch self {
        case .mgdl: 1
        case .gl: 0.01
        case .mmol: 1 / 18.0
        }
    }

    /// Seuil d'hypoglycémie (70 mg/dL).
    var hypoThreshold: Double { 70 * fromMgdl }

    /// Nombre de décimales utiles pour afficher une glycémie.
    var fractionDigits: Int {
        switch self {
        case .mgdl: 0
        case .gl: 2
        case .mmol: 1
        }
    }
}

struct Settings: Codable, Hashable {
    /// Grammes de glucides couverts par 1 U d'insuline, à partir de minuit. Pour un repas, lire
    /// `carbRatio(at:)` : des plages peuvent suivre (`carbRatioSegments`, ex. ratio du soir).
    var carbRatio: Double = 10
    /// Plages suivantes du ratio (après minuit) ; vide : un seul ratio toute la journée.
    var carbRatioSegments: [CarbRatioSegment] = []
    var glucoseUnit: GlucoseUnit = .mgdl
    var targetGlucose: Double = 110
    /// Plage cible affichée en vert sur les graphiques de glycémie (dans `glucoseUnit`).
    var rangeLow: Double = 70
    var rangeHigh: Double = 180
    /// Baisse de glycémie attendue pour 1 U (dans `glucoseUnit`).
    var sensitivity: Double = 40
    /// Plus petit incrément de bolus accepté par la pompe.
    var bolusStep: Double = 0.05
    /// Apport conseillé en protéines par jour, en grammes (à ne pas dépasser).
    var proteinGoal: Double = 65
    /// Glucides visés par jour, en grammes (0 : pas de repère), pour les recommandations de quantité.
    var carbGoal: Double = 0
    /// Repères quotidiens des fiches diététiques.
    var meatGoal: Double = 120
    var dairyMin: Double = 2
    var dairyMax: Double = 3
    var cheeseMax: Double = 1
    var fruitMax: Double = 2
    var vegetableMax: Double = 2
    var saltMax: Double = 6
    /// Profil pour estimer les besoins en calories (0 ou nil : non renseigné).
    var heightCm: Double = 0
    var weightKg: Double = 0
    var birthYear = 0
    var sex: Sex?
    var activity = ActivityLevel.light
    var weightPlan = WeightPlan.gentleLoss
    /// Poids à atteindre, en kg (0 : pas de poids cible).
    var targetWeightKg: Double = 0
    var weightGoalMode = WeightGoalMode.pace
    /// Date visée pour le poids cible (mode « Selon une date »). Par défaut : dans 6 mois.
    var targetDate = Calendar.current.date(byAdding: .month, value: 6, to: .now) ?? .now
    /// Profil de basale recopié de la pompe (vide : basale inconnue).
    var basalProfile: [BasalSegment] = []
    /// Date à partir de laquelle la basale est comptée dans les graphiques et les totaux.
    var basalProfileStart = Calendar.current.startOfDay(for: .now)
    /// Basales temporaires répétées chaque jour (ex. 0,8 U/h de minuit à 7 h).
    var basalPrograms: [BasalProgram] = []
    /// Rappel de la basale affiché en haut de l'écran Repas (texte libre, ex. « 0,8 U/h »).
    var basalReminder = ""
    /// Connexion à une IA (la clé est dans le trousseau). Modèle vide = celui choisi plus tard par l'app.
    var aiProvider = AIProvider.claude
    var aiModel = ""
    /// Modèle Claude pour l'analyse des photos d'assiette.
    var plateModel = PlateModel.sonnet
    /// Passe à vrai quand l'utilisateur a validé ses propres valeurs.
    var isConfigured = false
    /// Profil diabétique : glycémie, bolus, basale et insuline. Faux : seuls les glucides,
    /// protéines et calories des repas sont suivis. Dans Loop, coupé à la toute première ouverture (aucun fichier
    /// Gluciprote) : voir `Glucoprot.firstOpening`.
    var tracksGlucose = true
    /// Type de diabète, choisi par l'utilisateur. Non précisé par défaut : l'app ne le devine jamais
    /// (elle affirmait « type 1 » à tort dans les rapports et les consignes à l'IA).
    var diabetesType = DiabetesType.unspecified
    /// Qui pilote la vraie pompe quand Loop ne le fait pas (pompe simulée dans Loop, ou mode PDM).
    var pumpManagedBy = PumpManagement.unspecified
    /// Date où Gluciprote (Loop) a commencé à piloter la vraie pompe : notée seule à la première détection,
    /// modifiable dans la Configuration. Sert à la comparaison avant / après du rapport médical.
    var gluciprotePumpSince: Date?
    /// Durée d'action de l'insuline rapide EN VIGUEUR (affichage, envoi à Claude). Le calcul utilise l'historique
    /// daté `insulinActions` : chaque dose avec la durée de sa date. Dans Loop, les deux viennent de Loop.
    var insulinDurationHours = 4.0
    /// Historique daté des réglages d'insuline : copie de celui de Loop (synchro), ou réglages de l'app seule.
    /// Vide : la durée ci-dessus vaut pour toutes les doses (aucun changement depuis l'installation).
    var insulinActions: [InsulinActionEntry] = []

    // Réglages propres à Loop, recopiés dans Loop avec le ratio, la sensibilité, la cible et la
    // basale (LoopTherapy.swift). nil : pas encore réglé, une alerte le signale dans Loop.
    /// Bolus maximal accepté par Loop, en U.
    var maxBolus: Double?
    /// Débit de basale maximal, en U/h.
    var maxBasalRate: Double?
    /// Seuil de sécurité (dans `glucoseUnit`) : en dessous, ou prévu en dessous, Loop ne propose plus d'insuline.
    var suspendThreshold: Double?
    /// Cible avant repas et cible activité (dans `glucoseUnit`), facultatives.
    var preMealTarget: Double?
    var workoutTarget: Double?
    /// Courbe d'action de l'insuline rapide utilisée par Loop.
    var insulinModel: InsulinModel?
    /// Algorithme de la prévision principale (carte Prévision de l'écran Repas, alertes). Réglage interne,
    /// sans écran : il permet de changer d'algorithme plus tard sans toucher au code.
    var forecastAlgorithm = ForecastAlgorithm.custom
    /// Alertes de prévision : hypo, hyper et variations anormales, vérifiées en arrière-plan.
    var forecastAlerts = true
    /// Son des alarmes d'hyper (prévues ou mesurées) : coupé, l'alerte reste affichée mais silencieuse.
    var hyperAlarms = true
    /// Son des alarmes d'hypo prévues entre 0 h et 6 h : coupé, alerte silencieuse (sauf mesure sous 55 mg/dL).
    var nightHypoAlarms = true
    /// Loop v4, boucle ouverte : alerte « c'est l'heure du bolus » avant ces repas (iPhone où Loop est installé).
    var preBolusMoments: [MealMoment] = [.breakfast, .lunch, .dinner]
    /// Suivi du cholestérol : bilans, graisses saturées et fibres des repas.
    /// Alertes de santé tirées de la montre (cœur au repos, oxygène la nuit, événements cardiaques).
    var healthAlerts = true
    /// Notification du 1er du mois à 10 h qui ouvre le bilan de santé du mois écoulé.
    var monthlyReview = true
    var tracksCholesterol = true
    /// LDL à ne pas dépasser, en g/L (fixé par le médecin selon le risque cardiovasculaire).
    var ldlTarget = 1.16
    /// Santé : Gluciprote y écrit ses repas, ses injections et ses glycémies (« Écrire dans Santé »).
    var writeEnabled = false
    /// Santé : lecture de l'activité (entraînements, pas, énergie active) pour les analyses.
    var readEnabled = false
    /// Îlot dynamique (Live Activity) activé.
    var islandEnabled = false
    /// Îlot affiché en permanence, ou seulement lors d'un événement.
    var islandMode = IslandMode.eventsOnly
    /// « Mes îlots » : îlots proposés, dans l'ordre choisi (toujours un au moins).
    var islandLayouts = IslandLayouts.defaults
    /// Position de l'îlot affiché dans `islandLayouts` ; nil : point de départ selon l'iPhone (`IslandLayouts.current`).
    var islandLayoutIndex: Int?
    /// L'îlot « Glycémie + rotation » a été mis en tête de « Mes îlots » (une seule fois, voir `addRotationIsland`).
    /// Vrai pour des réglages neufs (rien à reprendre) ; absent d'un fichier d'avant cette version : faux.
    var islandRotationAdded = true
    /// Heures de repas réglées pour tous les jours : clé `MealMoment.rawValue`, valeur en minutes depuis minuit.
    var mealTimes: [String: Int] = [:]
    /// Heures propres à certains jours (le week-end, ou lundi et mardi…), prioritaires sur `mealTimes`.
    var mealTimeRules: [MealTimeRule] = []
    /// Apple Watch ancienne : l'événement « Gluciprote montre » affiché par le cadran Modulaire (`WatchCalendar`).
    var watchCalendarEnabled = false
    /// Prénom, seule donnée d'identité des rapports et exports (jamais de nom ni d'e-mail).
    var firstName = ""

    /// Change d'unité de glycémie en convertissant la cible et la sensibilité.
    mutating func setGlucoseUnit(_ unit: GlucoseUnit) {
        guard unit != glucoseUnit else { return }
        let factor = unit.fromMgdl / glucoseUnit.fromMgdl
        targetGlucose *= factor
        rangeLow *= factor
        rangeHigh *= factor
        sensitivity *= factor
        suspendThreshold = suspendThreshold.map { $0 * factor }
        preMealTarget = preMealTarget.map { $0 * factor }
        workoutTarget = workoutTarget.map { $0 * factor }
        glucoseUnit = unit
    }
}

extension Food {
    /// Lecture tolérante : un champ absent (ajouté dans une version plus récente)
    /// prend sa valeur par défaut au lieu de faire échouer tout le chargement.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        category = try container.decodeIfPresent(FoodCategory.self, forKey: .category) ?? .autres
        carbs = try container.decode(Double.self, forKey: .carbs)
        protein = try container.decode(Double.self, forKey: .protein)
        salt = try container.decodeIfPresent(Double.self, forKey: .salt) ?? 0
        kcal = try container.decodeIfPresent(Double.self, forKey: .kcal)
        unit = try container.decodeIfPresent(String.self, forKey: .unit)
        unitGrams = try container.decodeIfPresent(Double.self, forKey: .unitGrams)
        servingGrams = try container.decodeIfPresent(Double.self, forKey: .servingGrams)
        tracking = try container.decodeIfPresent(Tracking.self, forKey: .tracking)
        potassiumRich = try container.decodeIfPresent(Bool.self, forKey: .potassiumRich) ?? false
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastQuantity = try container.decodeIfPresent(Double.self, forKey: .lastQuantity)
        lastMode = try container.decodeIfPresent(QuantityMode.self, forKey: .lastMode)
        barcode = try container.decodeIfPresent(String.self, forKey: .barcode)
        fat = try container.decodeIfPresent(Double.self, forKey: .fat)
        satFat = try container.decodeIfPresent(Double.self, forKey: .satFat)
        fiber = try container.decodeIfPresent(Double.self, forKey: .fiber)
        recipe = try container.decodeIfPresent(Recipe.self, forKey: .recipe)
        alcohol = try? container.decodeIfPresent(Double.self, forKey: .alcohol)
        ciqualCode = try? container.decodeIfPresent(Int.self, forKey: .ciqualCode)
    }
}

/// Recette d'un plat maison : ses ingrédients, en grammes ou en pourcentage du plat.
struct Recipe: Codable, Hashable {
    struct Ingredient: Identifiable, Codable, Hashable {
        var id = UUID()
        /// Aliment d'origine, pour reprendre ses valeurs s'il a été corrigé depuis.
        var foodID: UUID?
        var name: String
        /// Grammes, ou pourcentage du plat quand la recette est saisie en %.
        var amount: Double
        /// Valeurs pour 100 g, copiées de la fiche de l'aliment.
        var carbs: Double
        var protein: Double
        var salt: Double
        var kcal: Double?
        var fat: Double?
        var satFat: Double?
        var fiber: Double?

        init(food: Food, amount: Double) {
            foodID = food.id
            name = food.name
            self.amount = amount
            carbs = food.carbs
            protein = food.protein
            salt = food.salt
            kcal = food.kcal
            fat = food.fat
            satFat = food.satFat
            fiber = food.fiber
        }

        /// Eau ou bouillon : du poids sans glucides, qui dilue le plat.
        static func water(amount: Double) -> Ingredient {
            Ingredient(food: Food(name: "Eau ou bouillon", carbs: 0, protein: 0, salt: 0, kcal: 0), amount: amount)
                .with { $0.foodID = nil; $0.fat = 0; $0.satFat = 0; $0.fiber = 0 }
        }

        private func with(_ change: (inout Ingredient) -> Void) -> Ingredient {
            var copy = self
            change(&copy)
            return copy
        }
    }

    var ingredients: [Ingredient] = []
    var byPercent = false
    /// Poids du plat fini en grammes (cuisson : l'eau s'évapore) ; nil = somme des ingrédients.
    var cookedWeight: Double?

    /// Somme des quantités saisies (grammes, ou pourcentages).
    var total: Double { ingredients.reduce(0) { $0 + max(0, $1.amount) } }

    /// Part de chaque ingrédient dans le plat, de 0 à 1.
    func share(of ingredient: Ingredient) -> Double {
        total > 0 ? max(0, ingredient.amount) / total : 0
    }

    /// Valeurs pour 100 g du plat fini. En %, les parts sont ramenées à 100 % ;
    /// en grammes, les nutriments sont rapportés au poids du plat fini.
    var per100g: (carbs: Double, protein: Double, salt: Double, kcal: Double?, satFat: Double?, fiber: Double?, fat: Double?) {
        // Concentration due à la cuisson : 1 quand le plat garde le poids de ses ingrédients.
        let concentration = !byPercent && (cookedWeight ?? 0) > 0 && total > 0 ? total / cookedWeight! : 1
        func sum(_ value: (Ingredient) -> Double) -> Double {
            ingredients.reduce(0) { $0 + share(of: $1) * value($1) } * concentration
        }
        // Une valeur inconnue pour un ingrédient rend le total inconnu, plutôt que faux.
        func optionalSum(_ value: (Ingredient) -> Double?) -> Double? {
            ingredients.allSatisfy { value($0) != nil || $0.amount <= 0 } ? sum { value($0) ?? 0 } : nil
        }
        return (sum(\.carbs), sum(\.protein), sum(\.salt), optionalSum(\.kcal), optionalSum(\.satFat), optionalSum(\.fiber), optionalSum(\.fat))
    }
}

extension Settings {
    /// Lecture tolérante : un réglage absent (ajouté dans une version plus récente)
    /// prend sa valeur par défaut au lieu de faire échouer tout le chargement.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try container.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        carbRatio = try value(.carbRatio, defaults.carbRatio)
        carbRatioSegments = try value(.carbRatioSegments, defaults.carbRatioSegments)
        glucoseUnit = try value(.glucoseUnit, defaults.glucoseUnit)
        targetGlucose = try value(.targetGlucose, defaults.targetGlucose)
        // Les valeurs par défaut sont en mg/dL : on les convertit si l'unité est le mmol/L.
        let unitFactor = glucoseUnit.fromMgdl
        rangeLow = try value(.rangeLow, defaults.rangeLow * unitFactor)
        rangeHigh = try value(.rangeHigh, defaults.rangeHigh * unitFactor)
        sensitivity = try value(.sensitivity, defaults.sensitivity)
        bolusStep = try value(.bolusStep, defaults.bolusStep)
        proteinGoal = try value(.proteinGoal, defaults.proteinGoal)
        carbGoal = try value(.carbGoal, defaults.carbGoal)
        meatGoal = try value(.meatGoal, defaults.meatGoal)
        dairyMin = try value(.dairyMin, defaults.dairyMin)
        dairyMax = try value(.dairyMax, defaults.dairyMax)
        cheeseMax = try value(.cheeseMax, defaults.cheeseMax)
        fruitMax = try value(.fruitMax, defaults.fruitMax)
        vegetableMax = try value(.vegetableMax, defaults.vegetableMax)
        saltMax = try value(.saltMax, defaults.saltMax)
        heightCm = try value(.heightCm, defaults.heightCm)
        weightKg = try value(.weightKg, defaults.weightKg)
        birthYear = try value(.birthYear, defaults.birthYear)
        sex = try container.decodeIfPresent(Sex.self, forKey: .sex)
        activity = try value(.activity, defaults.activity)
        weightPlan = try value(.weightPlan, defaults.weightPlan)
        targetWeightKg = try value(.targetWeightKg, defaults.targetWeightKg)
        weightGoalMode = try value(.weightGoalMode, defaults.weightGoalMode)
        targetDate = try value(.targetDate, defaults.targetDate)
        basalProfile = try value(.basalProfile, defaults.basalProfile)
        basalProfileStart = try value(.basalProfileStart, defaults.basalProfileStart)
        basalPrograms = try value(.basalPrograms, defaults.basalPrograms)
        basalReminder = try value(.basalReminder, defaults.basalReminder)
        aiProvider = try value(.aiProvider, defaults.aiProvider)
        aiModel = try value(.aiModel, defaults.aiModel)
        plateModel = try value(.plateModel, defaults.plateModel)
        isConfigured = try value(.isConfigured, defaults.isConfigured)
        tracksGlucose = try value(.tracksGlucose, defaults.tracksGlucose)
        diabetesType = try value(.diabetesType, defaults.diabetesType)
        pumpManagedBy = try value(.pumpManagedBy, defaults.pumpManagedBy)
        gluciprotePumpSince = try container.decodeIfPresent(Date.self, forKey: .gluciprotePumpSince)
        insulinDurationHours = try value(.insulinDurationHours, defaults.insulinDurationHours)
        maxBolus = try container.decodeIfPresent(Double.self, forKey: .maxBolus)
        maxBasalRate = try container.decodeIfPresent(Double.self, forKey: .maxBasalRate)
        suspendThreshold = try container.decodeIfPresent(Double.self, forKey: .suspendThreshold)
        preMealTarget = try container.decodeIfPresent(Double.self, forKey: .preMealTarget)
        workoutTarget = try container.decodeIfPresent(Double.self, forKey: .workoutTarget)
        insulinModel = try? container.decodeIfPresent(InsulinModel.self, forKey: .insulinModel)
        insulinActions = (try? container.decodeIfPresent([InsulinActionEntry].self, forKey: .insulinActions)) ?? []
        forecastAlgorithm = (try? container.decodeIfPresent(ForecastAlgorithm.self, forKey: .forecastAlgorithm)) ?? defaults.forecastAlgorithm
        forecastAlerts = try value(.forecastAlerts, defaults.forecastAlerts)
        hyperAlarms = try value(.hyperAlarms, defaults.hyperAlarms)
        nightHypoAlarms = try value(.nightHypoAlarms, defaults.nightHypoAlarms)
        preBolusMoments = try value(.preBolusMoments, defaults.preBolusMoments)
        healthAlerts = try value(.healthAlerts, defaults.healthAlerts)
        monthlyReview = try value(.monthlyReview, defaults.monthlyReview)
        tracksCholesterol = try value(.tracksCholesterol, defaults.tracksCholesterol)
        ldlTarget = try value(.ldlTarget, defaults.ldlTarget)
        writeEnabled = try value(.writeEnabled, defaults.writeEnabled)
        readEnabled = try value(.readEnabled, defaults.readEnabled)
        islandEnabled = try value(.islandEnabled, defaults.islandEnabled)
        islandMode = try value(.islandMode, defaults.islandMode)
        // Une brique inconnue (version plus récente) ou une liste vide : les îlots de départ, sans faire échouer le reste.
        let layouts = (try? container.decodeIfPresent([IslandLayout].self, forKey: .islandLayouts)) ?? nil
        islandLayouts = (layouts?.isEmpty ?? true) ? defaults.islandLayouts : layouts!
        islandLayoutIndex = try? container.decodeIfPresent(Int.self, forKey: .islandLayoutIndex)
        mealTimes = try value(.mealTimes, defaults.mealTimes)
        mealTimeRules = try value(.mealTimeRules, defaults.mealTimeRules)
        watchCalendarEnabled = try value(.watchCalendarEnabled, defaults.watchCalendarEnabled)
        firstName = try value(.firstName, defaults.firstName)
        islandRotationAdded = try value(.islandRotationAdded, false)
        addRotationIsland()
    }

    /// Mise en place, une seule fois : avec suivi du diabète (l'iPhone d'André), l'îlot « Glycémie + rotation »
    /// passe en tête de « Mes îlots » et devient l'îlot affiché, sans qu'il ait à le choisir. Sans suivi, rien :
    /// l'alternance reste proposée dans « Ajouter un îlot ». Jamais de doublon, même si une version précédente
    /// a réécrit le réglage sans le drapeau.
    private mutating func addRotationIsland() {
        guard !islandRotationAdded, tracksGlucose else { return }
        islandRotationAdded = true
        guard !islandLayouts.contains(where: { $0.left == .glucose && $0.right == .rotation }) else { return }
        islandLayouts.insert(IslandLayout(.glucose, .rotation), at: 0)
        islandLayoutIndex = 0
    }
}

/// Situation des protéines de la journée par rapport à l'apport conseillé.
enum ProteinStatus: Equatable {
    /// Encore `remaining` g avant l'apport conseillé.
    case below(remaining: Double)
    /// À ±10 % de l'apport conseillé.
    case onTarget
    /// Au-delà de 110 % de l'apport conseillé, de `excess` g.
    case above(excess: Double)

    init(protein: Double, goal: Double) {
        if goal > 0 && protein > goal * 1.1 {
            self = .above(excess: protein - goal)
        } else if protein >= goal * 0.9 {
            self = .onTarget
        } else {
            self = .below(remaining: goal - protein)
        }
    }
}

// MARK: - Mise en forme

extension Double {
    /// Nombre au format français, avec au plus `digits` décimales.
    func fr(_ digits: Int = 1) -> String {
        formatted(.number.precision(.fractionLength(0...digits)))
    }
}

extension String {
    /// Pluriel simple pour une unité : « 2 biscottes », « 3 œufs », mais « 2 càs ».
    func pluralized(for quantity: Double) -> String {
        guard quantity >= 2, let last = last, !"sxz".contains(last), !contains(" ") else { return self }
        return self + "s"
    }
}

/// Type de diabète déclaré dans la Configuration ou l'écran du rapport médical.
enum DiabetesType: String, Codable, CaseIterable, Identifiable {
    case unspecified, type1, type2, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unspecified: "Non précisé"
        case .type1: "Type 1"
        case .type2: "Type 2"
        case .other: "Autre"
        }
    }

    /// Pour les données envoyées à une IA ou au rapport.
    var reportLabel: String {
        switch self {
        case .unspecified: "type non précisé"
        case .type1: "type 1"
        case .type2: "type 2"
        case .other: "autre type"
        }
    }

    /// « une personne diabétique de type 2 », ou sans type quand il n'est pas connu.
    var person: String {
        switch self {
        case .type1: "une personne diabétique de type 1"
        case .type2: "une personne diabétique de type 2"
        case .unspecified, .other: "une personne diabétique"
        }
    }
}

/// Ce qui pilote la vraie pompe quand ce n'est pas Loop.
enum PumpManagement: String, Codable, CaseIterable, Identifiable {
    case unspecified, pdm, medtrumApp

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unspecified: "Non précisé"
        case .pdm: "PDM de la pompe"
        case .medtrumApp: "Application Medtrum"
        }
    }

    /// « le PDM de la pompe », « l'application Medtrum ».
    var phrase: String {
        switch self {
        case .unspecified: "un appareil non précisé"
        case .pdm: "le PDM de la pompe"
        case .medtrumApp: "l'application Medtrum"
        }
    }
}

/// La pompe vue par le rapport : absente, pilotée par Loop, ou gérée hors de Loop (pompe simulée ou mode PDM).
enum PumpSetup: Equatable {
    case none, loop, outside
}

extension Settings {
    /// Nouvelle date de bascule à noter, ou nil : seulement la première fois que Gluciprote pilote la vraie pompe.
    /// Une date déjà notée (détectée ou saisie) n'est jamais écrasée.
    static func pumpSince(current: Date?, pilotsRealPump: Bool, now: Date) -> Date? {
        guard current == nil, pilotsRealPump else { return nil }
        return now
    }
}
