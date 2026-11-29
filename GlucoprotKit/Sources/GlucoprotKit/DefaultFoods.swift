import Foundation

/// Aliments par défaut, d'après les fiches du service diététique :
/// - glucides : « Guide pratique pour calculer les glucides » (insulinothérapie fonctionnelle) ;
/// - protéines : 100 g de viande ou poisson ≈ 22 g, 2 œufs ≈ 12 g, 1 laitage ou 30 g de
///   fromage ≈ 5 g, 125 g de féculents cuits ≈ 5 g ;
/// - sel : 80 g de pain, 1 viennoiserie, 50 g de jambon blanc, 20 g de jambon cru, 100 g de
///   thon ≈ 1 g ; 4 biscottes, 30 g de fromage, 50 g de sardines, 1 càs de moutarde ≈ 0,5 g ;
/// - potassium : liste des aliments très riches (fiche « Le potassium »).
/// Les poids des unités, les calories et les autres valeurs sont des moyennes indicatives
/// (table Ciqual) : calories pour 100 g (aliment au poids) ou pour 1 unité (aliment qui se compte).
enum DefaultFoods {
    /// Aliment au poids : valeurs pour 100 g.
    private static func weighed(
        _ name: String, _ category: FoodCategory,
        carbs: Double, protein: Double, kcal: Double, salt: Double = 0,
        serving: Double? = nil, tracking: Tracking? = nil, potassium: Bool = false
    ) -> Food {
        Food(
            name: name, category: category, carbs: carbs, protein: protein, salt: salt, kcal: kcal,
            servingGrams: serving, tracking: tracking, potassiumRich: potassium
        )
    }

    /// Aliment qui se compte : valeurs pour 1 `unit` de `grams` g, converties pour 100 g.
    private static func counted(
        _ name: String, _ category: FoodCategory, unit: String, grams: Double,
        carbs: Double, protein: Double, kcal: Double, salt: Double = 0,
        serving: Double? = nil, tracking: Tracking? = nil, potassium: Bool = false
    ) -> Food {
        Food(
            name: name, category: category,
            carbs: carbs * 100 / grams, protein: protein * 100 / grams, salt: salt * 100 / grams,
            kcal: kcal * 100 / grams,
            unit: unit, unitGrams: grams, servingGrams: serving ?? grams,
            tracking: tracking, potassiumRich: potassium
        )
    }

    /// Boisson servie en `unit` de `cl` centilitres (1 cl = 10 g) : valeurs pour 100 g, alcool compris.
    /// Un jus compte en fruit : sa portion est le volume qui apporte 20 g de glucides.
    private static func drink(
        _ name: String, unit: String, cl: Double,
        carbs: Double, protein: Double = 0, kcal: Double, alcohol: Double? = nil, satFat: Double = 0,
        tracking: Tracking? = nil
    ) -> Food {
        var food = Food(
            name: name, category: .boissons, carbs: carbs, protein: protein, salt: 0, kcal: kcal,
            unit: unit, unitGrams: cl * 10,
            servingGrams: tracking == .fruit ? DietGuide.fruitServing(carbs: carbs) : cl * 10,
            tracking: tracking
        )
        food.alcohol = alcohol
        food.satFat = satFat
        food.fiber = 0
        return food
    }

    /// Produit scanné ou aliment saisi sur un iPhone : valeurs pour 100 g, comme dans l'app.
    private static func scanned(
        _ name: String, _ category: FoodCategory,
        carbs: Double, protein: Double, kcal: Double, salt: Double = 0,
        unit: String? = nil, unitGrams: Double? = nil, serving: Double? = nil,
        tracking: Tracking? = nil, barcode: String? = nil
    ) -> Food {
        Food(
            name: name, category: category, carbs: carbs, protein: protein, salt: salt, kcal: kcal,
            unit: unit, unitGrams: unitGrams, servingGrams: serving ?? unitGrams,
            tracking: tracking, barcode: barcode
        )
    }

    /// Aliment enregistré sur un des iPhones, repris tel quel (valeurs pour 100 g) : lipides, graisses
    /// saturées et fibres saisies gardées. Favori et dernière quantité restent propres à chaque iPhone.
    private static func shared(
        _ name: String, _ category: FoodCategory,
        carbs: Double, protein: Double, kcal: Double, salt: Double = 0,
        fat: Double? = nil, satFat: Double? = nil, fiber: Double? = nil,
        unit: String? = nil, unitGrams: Double? = nil, serving: Double? = nil,
        tracking: Tracking? = nil, potassium: Bool = false, barcode: String? = nil
    ) -> Food {
        var food = Food(
            name: name, category: category, carbs: carbs, protein: protein, salt: salt, kcal: kcal,
            unit: unit, unitGrams: unitGrams, servingGrams: serving ?? unitGrams,
            tracking: tracking, potassiumRich: potassium, barcode: barcode
        )
        food.fat = fat
        food.satFat = satFat
        food.fiber = fiber
        return food
    }

    /// Aliments ajoutés en 3.1 : proposés automatiquement une fois sur les iPhones déjà installés.
    static let addedIn31: Set<String> = Set(homeMade.map(\.name) + scannedProducts.map(\.name))
        .subtracting(addedIn310)

    /// Aliments ajoutés en 3.10, saisis sur l'iPhone d'André : proposés une fois, comme ceux de la 3.1.
    static let addedIn310: Set<String> = [
        "Soupe de légumes (poireaux, carottes, pomme de terre)",
        "Bao (brioche vapeur farcie)",
        "Salade veggie",
    ]

    /// Boissons ajoutées en 3.14 (vins, bières, alcools, cocktails, jus, sodas) : proposées une fois.
    static let addedIn314: Set<String> = Set(drinks.map(\.name))

    /// Aliments enregistrés sur les iPhones de Caroline et d'André au 1er novembre 2026 : proposés une fois à tous.
    static let addedIn316: Set<String> = Set(sharedProducts.map(\.name))

    /// Aliments de l'iPhone d'André au 3 novembre 2026 : proposés une fois à tous.
    static let addedIn317: Set<String> = Set(sharedProductsIn317.map(\.name))
    static let addedIn51: Set<String> = Set(sharedProductsIn51.map(\.name))

    static let all: [Food] = (homeMade + base + scannedProducts + drinks + sharedProducts + sharedProductsIn317 + sharedProductsIn51).map { food in
        var food = food
        // Lipides : ceux de la fiche s'ils sont connus, sinon déduits des calories, des glucides et des protéines (table Ciqual).
        food.fat = food.fat ?? food.estimatedFat
        if let values = lipids[food.name] {
            food.satFat = values.satFat
            food.fiber = values.fiber
        }
        return food
    }

    /// Acides gras saturés et fibres pour 100 g, pour le suivi du cholestérol : moyennes de la
    /// table Ciqual, et Open Food Facts pour les produits scannés.
    private static let lipids: [String: (satFat: Double, fiber: Double)] = [
        "Phở bò (pho au bœuf)": (0.8, 0.5),
        "Soupe de légumes (poireaux, carottes, pomme de terre)": (0.1, 0.9),
        "Bao (brioche vapeur farcie)": (1.8, 1.5),
        "Salade veggie": (0.8, 1.8),
        "Phở gà (pho au poulet)": (0.4, 0.5),
        "Couscous viande et légumes": (2, 2),
        "Tajine de poulet aux légumes": (1, 2),
        "Tajine d'agneau aux pruneaux et amandes": (4, 2.5),
        "10 Pains au lait au levain – Marque Repère": (2.3, 2.3),
        "Jus de Mangue – Belle France": (0, 0.1),
        "Croustilles goût Emmental – BELIN": (15, 1.9),
        "Jackfruit Chips – Vinamit": (0, 5),
        "Tortellioni oesto – Toque du Chef": (2.7, 1.6),
        "Crème fraîche 30% mg – Délisse": (20, 0),
        "Excellence Noir Prodigieux 90% Cacao – Lindt": (30, 12),
        "Olives à la Méditerranéenne, dénoyautées – Croc frais": (2.6, 2.8),
        "Biscottes sans sel x 34 – Marque Repère": (0.6, 3.9),
        "Paysan Breton - Beurre moulé doux": (60, 0),
        "Arancia – Gatorade": (0, 0),
        "Camembert – Bons mayennais": (16, 0),
        "Saint Albray - format familial": (24, 0),
        "Brillat-Savarin Affiné – Leclerc": (27, 0),
        "Parmigiano Reggiano – Casa Azzurra": (20, 0),
        "Emmental râpé – Marque Repère": (21, 0.5),
        "Actifidus Délisse, Vanille12x125g – Marque Repère": (1.9, 0),
        "Actifidus nature – Délisse": (2.1, 0),
        "Gourmand & Végétal Brassé Cerise Griotte – Andros": (2.7, 0.5),
        "Gourmand & Végétal ferme fondant Nature – Andros": (4.1, 0),
        "Galette de maïs – Bio Village": (0.2, 1.6),
        "Légumes secs cuits (lentilles, pois chiches, haricots…)": (0.1, 6),
        "Pommes de terre cuites (eau, four, purée)": (0.3, 1.8),
        "Purée en flocons (préparée)": (1, 1),
        "Frites maison": (1.5, 3),
        "Frites au four": (1, 2.5),
        "Chips (sachet individuel 45 g)": (2.5, 4.5),
        "Quinoa cuit": (0.2, 2.8),
        "Riz cuit": (0.1, 0.4),
        "Pâtes cuites": (0.2, 1.8),
        "Pâtes complètes cuites": (0.2, 4),
        "Blé cuit": (0.2, 2.5),
        "Semoule cuite": (0.1, 1.2),
        "Gnocchi cuits": (0.3, 1.5),
        "Pommes dauphines ou noisette": (3, 2),
        "Pain, baguette (1 morceau = 1/6 de baguette)": (0.3, 2.7),
        "Pain complet": (0.4, 7),
        "Pain de mie (petite tranche)": (0.8, 3),
        "American Sandwich": (0.7, 3),
        "Biscotte": (1.2, 4),
        "Cracotte": (0.6, 5),
        "Croissant": (12, 2),
        "Pain au lait (35 g)": (3, 2),
        "Brioche (40 g)": (7, 2),
        "Gaufre nature": (6, 1.5),
        "Crêpe à la confiture": (2, 1),
        "Beignet nature": (5, 1.5),
        "Chouquette": (6, 1),
        "Flan": (3, 0.3),
        "Pain au chocolat": (12, 2.5),
        "Éclair au chocolat": (7, 1),
        "Brownie": (8, 2.5),
        "Beignet à la confiture": (4, 1.5),
        "Gaufre au chocolat": (8, 2),
        "Tarte aux fruits": (5, 1.5),
        "Religieuse": (8, 1),
        "Galette des rois": (13, 2),
        "Chausson aux pommes": (6, 1.5),
        "Croissant aux amandes": (10, 3),
        "Millefeuille": (7, 0.7),
        "Pain aux raisins": (7, 2),
        "Viande rouge ou blanche cuite": (3.5, 0),
        "Volaille cuite": (1.5, 0),
        "Poisson cuit": (0.8, 0),
        "Œuf cuit": (3, 0),
        "Jambon blanc": (1.2, 0),
        "Jambon cru": (6, 0),
        "Thon au naturel (égoutté)": (0.3, 0),
        "Sardine à l'huile": (2.5, 0),
        "Lait (verre de 150 ml)": (1.1, 0),
        "Yaourt nature": (1.5, 0),
        "Yaourt aromatisé vanille": (1.5, 0),
        "Yaourt aromatisé aux fruits": (1.5, 0.3),
        "Petit-suisse": (4, 0),
        "Fromage blanc (3 càs = 75 g)": (2, 0),
        "Fromage": (18, 0),
        "Mousse au chocolat": (5, 1.5),
        "Riz au lait": (2, 0.3),
        "Crème dessert": (1.5, 0.3),
        "Liégeois chocolat ou café": (5, 0.5),
        "Flanby": (1.5, 0),
        "Yop": (1, 0),
        "Légumes verts cuits": (0, 2.5),
        "Carottes cuites": (0, 2.7),
        "Crudités": (0, 2),
        "Soupe industrielle": (0.4, 1),
        "Pomme": (0, 2.4),
        "Poire": (0, 3),
        "Orange": (0, 2),
        "Pêche (grosse)": (0, 1.5),
        "Nectarine": (0, 1.7),
        "Pamplemousse (gros)": (0, 1.5),
        "Banane (petite, ou ½ grande)": (0.1, 2),
        "Mangue (½ grosse)": (0.1, 1.7),
        "Ananas (½)": (0, 1.3),
        "Melon (½)": (0, 0.9),
        "Fraises (barquette 300 g)": (0, 2),
        "Cerise": (0, 1.6),
        "Raisin": (0, 1.4),
        "Litchi": (0, 1.3),
        "Mirabelle": (0, 2),
        "Abricot": (0, 2),
        "Kiwi": (0, 3),
        "Clémentine": (0, 1.7),
        "Prune": (0, 1.6),
        "Figue": (0, 2.5),
        "Compote sans sucre ajouté": (0, 1.5),
        "Compote": (0, 1.3),
        "Jus de fruits (verre 200 ml)": (0, 0.2),
        "Datte": (0, 7),
        "Abricots secs": (0, 7),
        "Pruneaux": (0, 6),
        "Raisins secs": (0.1, 4),
        "Amandes, noix, noisettes": (4.5, 9),
        "Cacahuètes": (7, 8),
        "Sucre": (0, 0),
        "Confiture": (0, 1),
        "Miel": (0, 0),
        "Nutella": (10.6, 3.4),
        "Chocolat en poudre (Poulain, Nesquik…)": (1.5, 6),
        "Chocolat": (19, 5),
        "Kinder (barre)": (22, 0.5),
        "Kinder Délice": (13, 1.5),
        "Bounty": (21, 3),
        "Snickers": (9, 2.5),
        "Lion": (12, 1.5),
        "Kit Kat": (15, 2),
        "M&M's": (12, 2),
        "Ovomaltine (barre)": (9, 3),
        "Mars": (8, 1),
        "Twix": (14, 1.5),
        "Glace": (7, 0.5),
        "Petit pot de glace": (7, 0.5),
        "Mars glacé": (12, 0.5),
        "Mystère vanille": (9, 0.5),
        "Cornet de glace": (10, 1),
        "Magnum": (18, 1),
        "Profiterole au chocolat": (8, 0.5),
        "Pêche melba ou banana split": (4, 1),
        "Ice-tea (verre 200 ml)": (0, 0),
        "Soda (verre 200 ml)": (0, 0),
        "Soda (canette 33 cl)": (0, 0),
        "Sel (sachet individuel)": (0, 0),
        "Moutarde": (0.7, 3),
    ]

    /// 3.2 : les aliments qui se mangent cuits le disent dans leur nom (valeurs pour le poids cuit).
    static let renamedIn32: [String: String] = [
        "Légumes secs (lentilles, pois chiches, haricots…)": "Légumes secs cuits (lentilles, pois chiches, haricots…)",
        "Pommes de terre (eau, four, purée)": "Pommes de terre cuites (eau, four, purée)",
        "Quinoa": "Quinoa cuit",
        "Riz": "Riz cuit",
        "Pâtes": "Pâtes cuites",
        "Pâtes complètes": "Pâtes complètes cuites",
        "Blé": "Blé cuit",
        "Semoule": "Semoule cuite",
        "Gnocchi": "Gnocchi cuits",
        "Viande rouge ou blanche": "Viande rouge ou blanche cuite",
        "Volaille": "Volaille cuite",
        "Poisson": "Poisson cuit",
        "Œuf": "Œuf cuit",
        "Légumes verts": "Légumes verts cuits",
    ]

    /// 3.2 : produits scannés dont les valeurs sont celles du produit cru (pâtes, perles de blé).
    static let removedBarcodesIn32: Set<String> = ["8076800195057", "3600900006972"]

    /// Noms des aliments d'origine, pour reconnaître ceux ajoutés sur l'iPhone.
    static let names: Set<String> = Set(all.map { $0.name.lowercased() })

    /// Plats maison : valeurs d'une portion normale de 400 g (un grand bol fait 650 g).
    private static let homeMade: [Food] = [
        counted("Phở bò (pho au bœuf)", .platsMaison, unit: "bol", grams: 400, carbs: 34, protein: 22, kcal: 300),
        counted("Phở gà (pho au poulet)", .platsMaison, unit: "bol", grams: 400, carbs: 35.2, protein: 20.4, kcal: 272),
        counted("Couscous viande et légumes", .platsMaison, unit: "portion", grams: 400, carbs: 62, protein: 34, kcal: 540),
        counted("Tajine de poulet aux légumes", .platsMaison, unit: "portion", grams: 400, carbs: 20, protein: 34, kcal: 420),
        counted("Tajine d'agneau aux pruneaux et amandes", .platsMaison, unit: "portion", grams: 400, carbs: 56, protein: 36, kcal: 740),
        // Saisis sur l'iPhone d'André : valeurs pour 100 g, reprises telles quelles.
        scanned("Soupe de légumes (poireaux, carottes, pomme de terre)", .platsMaison, carbs: 3.2, protein: 0.6, kcal: 22, unit: "bol", unitGrams: 300),
        scanned("Bao (brioche vapeur farcie)", .platsMaison, carbs: 34, protein: 8.5, kcal: 225, salt: 0.9, unit: "bao", unitGrams: 120),
    ]

    /// Aliments des iPhones de Caroline et d'André (1er novembre 2026). « Salade verte » : sel saisi à 18,3 g
    /// (erreur de scan), remplacé par celui de la laitue (Ciqual).
    private static let sharedProducts: [Food] = [
        shared("Snickers ice cream", .transformes, carbs: 27, protein: 4.1, kcal: 271, salt: 0.17, satFat: 9.3, barcode: "5000159510271"),  // André
        shared("Beurre doux gastronomique – Président", .transformes, carbs: 1, protein: 0.7, kcal: 745, salt: 0.03, satFat: 57, unit: "portion", unitGrams: 10, barcode: "3155251205500"),  // André
        shared("Arachides Coques Grillées – Haudecoeur", .transformes, carbs: 12.9, protein: 24.4, kcal: 613, salt: 0.02, fat: 49.7, satFat: 7.7, barcode: "3276650120567"),  // André
        shared("Tartiflette – Reflets de France", .transformes, carbs: 11, protein: 6.8, kcal: 163, salt: 0.73, fat: 9.9, satFat: 6, fiber: 1.6, barcode: "3245390181954"),  // André
        shared("Salade verte", .transformes, carbs: 1, protein: 1.3, kcal: 16, salt: 0.03, fat: 0.3, satFat: 0.1, barcode: "00005081"),  // André
        shared("Courgettes cuisinées", .legumes, carbs: 5, protein: 1.4, kcal: 88, salt: 1, fat: 6.6, satFat: 0.9, fiber: 0, serving: 150, tracking: .legume, barcode: "3580282110552"),  // André
        shared("L'Ortolan Familial 330g - Marque – Fromagerie Milleret", .laitages, carbs: 0.22, protein: 18.7, kcal: 341, salt: 1.2, fat: 28, satFat: 18.9, unit: "portion", unitGrams: 30, tracking: .fromage, barcode: "3272320012231"),  // André
        shared("Gourmand & Végétal Cassis-Myrtille – Andros", .transformes, carbs: 15.3, protein: 0.4, kcal: 89, salt: 0.07, fat: 2.9, satFat: 1.7, unit: "portion", unitGrams: 100, barcode: "3608580131700"),  // André
        shared("La vache qui rit 17,5%MG", .laitages, carbs: 6.5, protein: 11, kcal: 232, salt: 1.7, fat: 18, satFat: 12, unit: "portion", unitGrams: 16, serving: 30, tracking: .fromage, barcode: "3073781192216"),  // André
        // Valeurs et tranche de 28 g corrigées par André après le 1er novembre.
        shared("Pain 100% mie nature sans sucre ajouté – Harrys", .transformes, carbs: 45, protein: 6.9, kcal: 261, salt: 1, fat: 4.8, satFat: 0.4, fiber: 5, unit: "portion", unitGrams: 28, serving: 50, barcode: "3228857001118"),  // André
        shared("Yaourts à la grecque nature – Auchan", .laitages, carbs: 3.4, protein: 3, kcal: 97, salt: 0.1, fat: 7.9, satFat: 5.1, fiber: 0.5, unit: "portion", unitGrams: 150, serving: 125, tracking: .laitage, barcode: "3596710461004"),  // André
        shared("Perles de fruit Mangue – MYO BUBBLE TEA", .transformes, carbs: 21, protein: 0, kcal: 90, salt: 0.03, fat: 0, satFat: 0, fiber: 0, barcode: "7611883301004"),  // André
        shared("6 wraps de blé – Auchan", .transformes, carbs: 55, protein: 9.4, kcal: 326, salt: 0.9, fat: 7.3, satFat: 0.9, fiber: 2.3, unit: "portion", unitGrams: 62, barcode: "3596710357307"),  // André
        shared("Couenne de Porc Frite – Oriental Kitchen", .transformes, carbs: 0.5, protein: 70, kcal: 484, salt: 3.7, fat: 22.7, satFat: 7.7, barcode: "3447574401807"),  // André
        shared("Ramen Korean Hot Chili Flavour Pocket Snack – Nissin Ramen", .transformes, carbs: 17.4847, protein: 3.22086, kcal: 130.368, salt: 1.84049, fat: 5.06135, satFat: 2.45399, unit: "portion", unitGrams: 65.2, barcode: "4016810470304"),  // Caroline
        shared("Snickers gold ice cream", .transformes, carbs: 40, protein: 6.25, kcal: 375, salt: 0.25, fat: 21.5, satFat: 10.5, unit: "pièce", unitGrams: 40, barcode: "5000159570565"),  // Caroline
    ]

    /// Aliments de l'iPhone d'André au 3 novembre 2026. « Chou chinoi » : scan faux (47 g de glucides et 9 g de sel
    /// pour 2 kcal), remplacé par le chou chinois pé-tsaï cru de Ciqual 2025 (code 20167).
    private static let sharedProductsIn317: [Food] = [
        shared("Chou chinois (pé-tsaï)", .legumes, carbs: 2.1, protein: 1.25, kcal: 16.4, salt: 0.023, fat: 0.2, satFat: 0.042, fiber: 0.73, serving: 150, tracking: .legume, barcode: "8712785501109"),
        shared("Butter chicken", .platsMaison, carbs: 4.2857, protein: 12.8571, kcal: 114.2857, salt: 0.6071, fat: 5, satFat: 2.5, barcode: "0841161094367"),
        shared("Cheese naan", .platsMaison, carbs: 26.3, protein: 4.6, kcal: 160, salt: 1.625, fat: 3.6, satFat: 0.5, unit: "pièce", unitGrams: 65, barcode: "9556587103722"),
        shared("Carotte, cuite", .legumes, carbs: 6.24, protein: 0.37, kcal: 33, salt: 0.11, fat: 0.2, satFat: 0.026, fiber: 3.43, serving: 150, tracking: .legume),
    ]

    /// Aliments des iPhones d'André et de Caroline au 11 novembre 2026, ajoutés à celui qui ne les a pas.
    /// Doublons écartés (un seul gardé) : « Saint Albray » (même fromage que « Saint Albray - format familial »),
    /// « Carotte, cuite à l'eau » (doublon de « Carotte, cuite »), « Pomme de terre nouvelle ou primeur, cuite à
    /// l'eau » (mêmes valeurs que la pomme de terre de conservation, gardée car mangée par André).
    private static let sharedProductsIn51: [Food] = [
        shared("Assortiment de Charcuterie – Pays Gourmand", .transformes, carbs: 1, protein: 14, kcal: 224, salt: 2.5, fat: 18, satFat: 6.5, fiber: 0, barcode: "26067148"),  // André
        shared("Aubergine cuite", .legumes, carbs: 3.8, protein: 1, kcal: 34, salt: 0, fat: 0.3, satFat: 0.1, fiber: 1.9, serving: 150, tracking: .legume),  // André
        shared("Courgette, chair et peau, cuite", .legumes, carbs: 1.4, protein: 0.93, kcal: 15.5, salt: 0.098, fat: 0.36, satFat: 0.1, fiber: 1.5, serving: 150, tracking: .legume),  // André ; Ciqual 20021
        shared("Japanese mochi – Royal Family", .transformes, carbs: 71.0526, protein: 2.6316, kcal: 352.632, salt: 1.3158, fat: 7.8947, satFat: 5.2632, unit: "portion", unitGrams: 38, barcode: "4711931029515"),  // André
        shared("Légume cuit", .legumes, carbs: 3.67, protein: 1.68, kcal: 28.7, salt: 0.11, fat: 0.3, satFat: 0.09, fiber: 2.6, serving: 150, tracking: .legume),  // André ; Ciqual 20499
        shared("Nouilles Instantanées - Saveur Crevettes – Apollo", .transformes, carbs: 13, protein: 2.2, kcal: 95, salt: 0.7, fat: 3.5, satFat: 1.6, fiber: 0.9, unit: "portion", unitGrams: 389, serving: 85, barcode: "6091091000189"),  // André
        shared("Nouilles udon sèches", .feculents, carbs: 80, protein: 10.5, kcal: 377, salt: 1.4, fat: 1.1, satFat: 0.2, barcode: "6977113304001"),  // André
        shared("Oreo Cookies", .transformes, carbs: 72.4728, protein: 4.7065, kcal: 481.875, salt: 0.6793, fat: 19.5652, satFat: 6.519, fiber: 1.875, unit: "portion", unitGrams: 36.8, barcode: "7622201765286"),  // André
        shared("Pomme de terre de conservation, sans peau, cuite à l'eau", .feculents, carbs: 15.4, protein: 1.81, kcal: 72.6, salt: 0.0063, fat: 0.25, fiber: 1.9, serving: 200, tracking: .legume),  // André ; Ciqual 4028
        shared("Pralus", .transformes, carbs: 39, protein: 11, kcal: 611, salt: 0.15, fat: 46, satFat: 20, barcode: "3760085328723"),  // André
        shared("Raclette graines de moutarde – Marque Repère", .laitages, carbs: 1.5, protein: 24, kcal: 345, salt: 1.7, fat: 27, satFat: 17, fiber: 0, serving: 30, tracking: .fromage, barcode: "3564706601130"),  // André
        shared("Rillettes Bordeau Chesnel Format Familial – Savencia", .transformes, carbs: 0.4, protein: 16, kcal: 431, salt: 1.1, fat: 40.5, satFat: 15.2, barcode: "3024720020329"),  // André
        shared("Salade ou chicorée frisée, crue", .legumes, carbs: 2.13, protein: 1.7, kcal: 26, salt: 0.11, fat: 0.3, satFat: 0.073, fiber: 4, serving: 150, tracking: .legume),  // André ; Ciqual 20012
        shared("Cordon bleu de poulet – Maître CoQ", .transformes, carbs: 16, protein: 10, kcal: 232, salt: 1.3, fat: 14, satFat: 3.5, fiber: 0, barcode: "3230890014000"),  // Caroline
    ]

    /// Fiches fausses ou périmées déjà enregistrées sur un iPhone, corrigées à chaque lecture (les deux apps du
    /// même iPhone se relisent : une correction faite une seule fois serait défaite par l'autre). Seules les
    /// valeurs changent ; favori et dernière quantité sont gardés. Les repas enregistrés gardent leurs valeurs.
    static func corrected(_ foods: [Food]) -> [Food] {
        let fixes = Dictionary(all.filter { $0.barcode != nil }.map { ($0.barcode!, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return foods.compactMap { food in
            var food = food
            if let barcode = food.barcode, let fix = fixes[barcode], needsFix(food, barcode: barcode) {
                food.name = fix.name
                food.category = fix.category
                food.carbs = fix.carbs
                food.protein = fix.protein
                food.salt = fix.salt
                food.kcal = fix.kcal
                food.fat = fix.fat
                food.satFat = fix.satFat
                food.fiber = fix.fiber
                food.unit = fix.unit
                food.unitGrams = fix.unitGrams
                food.servingGrams = fix.servingGrams
                food.tracking = fix.tracking
            }
            // Fiche corrigée en double d'une autre (même nom) : une seule gardée.
            return seen.insert(food.name.lowercased()).inserted ? food : nil
        }
    }

    /// Seulement les valeurs fausses connues : une fiche modifiée ensuite par l'utilisateur n'est pas touchée.
    private static func needsFix(_ food: Food, barcode: String) -> Bool {
        switch barcode {
        case "8712785501109": food.carbs > 20 || food.name == "Chou chinoi"
        case "00005081": food.salt > 5
        case "3228857001118": food.unitGrams == 50 && food.carbs == 44.7
        default: false
        }
    }

    private static let scannedProducts: [Food] = [
        // Produits scannés sur les iPhones (Open Food Facts), valeurs pour 100 g
        scanned("10 Pains au lait au levain – Marque Repère", .viennoiseries, carbs: 52, protein: 9, kcal: 366, salt: 0.85, unit: "pain au lait", unitGrams: 35, barcode: "3564700019252"),
        scanned("Jus de Mangue – Belle France", .boissons, carbs: 12.2, protein: 0.3, kcal: 51, salt: 0, unit: "verre", unitGrams: 200, barcode: "3258561301396"),
        scanned("Croustilles goût Emmental – BELIN", .transformes, carbs: 54, protein: 7.3, kcal: 543, salt: 1.5, serving: 30, barcode: "7622202019074"),
        scanned("Jackfruit Chips – Vinamit", .transformes, carbs: 78.6, protein: 7.1, kcal: 457, salt: 0, unit: "portion", unitGrams: 30, barcode: "8934743012131"),
        scanned("Tortellioni oesto – Toque du Chef", .transformes, carbs: 41, protein: 10, kcal: 306, salt: 0.89, serving: 180, barcode: "4335619335813"),
        scanned("Crème fraîche 30% mg – Délisse", .laitages, carbs: 3.5, protein: 2.2, kcal: 294, salt: 0.07, serving: 30, barcode: "3564700007792"),
        scanned("Excellence Noir Prodigieux 90% Cacao – Lindt", .sucres, carbs: 14, protein: 10, kcal: 592, salt: 0.03, unit: "carré", unitGrams: 10, barcode: "3046920029759"),
        scanned("Olives à la Méditerranéenne, dénoyautées – Croc frais", .autres, carbs: 0.5, protein: 0.9, kcal: 240, salt: 3.05, serving: 30, barcode: "3524130005690"),
        scanned("Biscottes sans sel x 34 – Marque Repère", .pains, carbs: 74.8, protein: 11.9, kcal: 405, salt: 0, serving: 33, barcode: "3564700009666"),
        scanned("Paysan Breton - Beurre moulé doux", .autres, carbs: 0.6, protein: 0.8, kcal: 744, salt: 0.05, serving: 10, barcode: "3184030001187"),
        scanned("Arancia – Gatorade", .boissons, carbs: 5.9, protein: 0, kcal: 24, salt: 0, serving: 500, barcode: "8001160003346"),
        scanned("Camembert – Bons mayennais", .laitages, carbs: 0.5, protein: 20, kcal: 280, salt: 1.4, serving: 30, tracking: .fromage, barcode: "3275240312016"),
        scanned("Saint Albray - format familial", .laitages, carbs: 0.5, protein: 17, kcal: 365, salt: 1.2, serving: 30, tracking: .fromage, barcode: "3222110028775"),
        scanned("Brillat-Savarin Affiné – Leclerc", .laitages, carbs: 1, protein: 10, kcal: 386, salt: 1, serving: 30, tracking: .fromage, barcode: "3564709040790"),
        scanned("Parmigiano Reggiano – Casa Azzurra", .laitages, carbs: 0, protein: 32, kcal: 402, salt: 1.6, serving: 30, tracking: .fromage, barcode: "3760056260076"),
        scanned("Emmental râpé – Marque Repère", .laitages, carbs: 0.5, protein: 27, kcal: 371, salt: 0.83, serving: 30, tracking: .fromage, barcode: "3564700014660"),
        scanned("Actifidus Délisse, Vanille12x125g – Marque Repère", .laitages, carbs: 12, protein: 3.4, kcal: 88, salt: 0.12, unit: "pot", unitGrams: 125, tracking: .laitage, barcode: "3564700391372"),
        scanned("Actifidus nature – Délisse", .laitages, carbs: 4.1, protein: 3.7, kcal: 63, salt: 0.1, unit: "pot", unitGrams: 125, tracking: .laitage, barcode: "3564700007198"),
        scanned("Gourmand & Végétal Brassé Cerise Griotte – Andros", .laitages, carbs: 15.1, protein: 0.4, kcal: 89, salt: 0.08, unit: "pot", unitGrams: 100, barcode: "3608580963479"),
        scanned("Gourmand & Végétal ferme fondant Nature – Andros", .laitages, carbs: 6.5, protein: 0.6, kcal: 73, salt: 0.08, unit: "pot", unitGrams: 100, barcode: "3608580055792"),
        scanned("Galette de maïs – Bio Village", .pains, carbs: 86, protein: 8.2, kcal: 394, salt: 0.35, unit: "galette", unitGrams: 10, barcode: "3564707102056"),
        // Comptée en légumes : 1 portion = 200 g (choix de Caroline, 29/10).
        scanned("Salade veggie", .transformes, carbs: 8, protein: 4.7, kcal: 179, salt: 0.69, serving: 200, tracking: .legume, barcode: "4056489277002"),
    ]

    /// Boissons, valeurs pour 100 g : table Ciqual (2020, ou 2025 avec le code de l'aliment), étiquette, ou estimation pour les
    /// cocktails (recette usuelle, volume servi glaçons compris). Alcool en g pour 100 g ; un verre
    /// de vin de 12,5 cl, un demi de bière, une dose de 4 cl d'alcool fort en apportent chacun 10 à 13 g.
    private static let drinks: [Food] = [
        // Vins et bières (Ciqual 2020 : vin rouge, vin blanc sec, champagne, bière blonde ; Ciqual 2025 :
        // vin rosé code 5216, bière sans alcool code 5030, cidre moyen code 5003).
        // La bière sans alcool (moins de 0,5 % vol.) compte sans alcool.
        drink("Vin rouge", unit: "verre", cl: 12.5, carbs: 0.2, protein: 0.1, kcal: 68, alcohol: 9.6),
        drink("Vin blanc sec", unit: "verre", cl: 12.5, carbs: 0.6, protein: 0.1, kcal: 67, alcohol: 9.2),
        drink("Vin rosé", unit: "verre", cl: 12.5, carbs: 1.4, protein: 0.1, kcal: 69.2, alcohol: 9),
        drink("Champagne", unit: "flûte", cl: 10, carbs: 1.4, protein: 0.2, kcal: 73, alcohol: 9.6),
        drink("Bière blonde", unit: "demi", cl: 25, carbs: 3.1, protein: 0.4, kcal: 41, alcohol: 3.9),
        drink("Bière sans alcool", unit: "demi", cl: 25, carbs: 6.08, protein: 0.3, kcal: 29.4),
        drink("Cidre", unit: "verre", cl: 25, carbs: 3.67, kcal: 36.5, alcohol: 3.18),
        // Alcools forts et apéritifs : Ciqual 2025 (whisky, vodka, gin ; pastis code 1000 ;
        // porto = vin doux code 1006 ; Martini = apéritif à base de vin ou vermouth code 1007 ;
        // liqueur code 1003), rhum : Ciqual 2020.
        drink("Whisky", unit: "dose", cl: 4, carbs: 0, kcal: 252, alcohol: 36),
        drink("Rhum", unit: "dose", cl: 4, carbs: 0, kcal: 234, alcohol: 33.4),
        drink("Vodka", unit: "dose", cl: 4, carbs: 0, kcal: 250, alcohol: 35.7),
        drink("Gin", unit: "dose", cl: 4, carbs: 0, kcal: 265, alcohol: 37.9),
        drink("Pastis", unit: "dose", cl: 2, carbs: 2.86, kcal: 274, alcohol: 37.5),
        drink("Porto", unit: "verre", cl: 6, carbs: 9.96, protein: 0.1, kcal: 148, alcohol: 15.3),
        drink("Martini", unit: "verre", cl: 6, carbs: 11.3, kcal: 137, alcohol: 13.1),
        drink("Liqueur", unit: "dose", cl: 3, carbs: 25.4, kcal: 225, alcohol: 17.3),
        // Cocktails : estimations d'après la recette usuelle, les valeurs varient beaucoup selon le bar.
        drink("Mojito", unit: "verre", cl: 20, carbs: 8, kcal: 74, alcohol: 6),
        drink("Spritz", unit: "verre", cl: 20, carbs: 6, kcal: 66, alcohol: 6),
        drink("Piña colada", unit: "verre", cl: 20, carbs: 22.7, protein: 0.4, kcal: 174, alcohol: 9.3, satFat: 1.6),
        drink("Gin tonic", unit: "verre", cl: 20, carbs: 6.8, kcal: 71, alcohol: 6.3),
        drink("Punch", unit: "verre", cl: 15, carbs: 14, kcal: 112, alcohol: 8),
        drink("Sangria", unit: "verre", cl: 15, carbs: 10, kcal: 82, alcohol: 6),
        drink("Margarita", unit: "verre", cl: 20, carbs: 10, kcal: 96, alcohol: 8),
        // Jus de fruits, pur jus (Ciqual 2020) : comptés en fruit, comme « Jus de fruits ».
        drink("Jus d'orange", unit: "verre", cl: 20, carbs: 8.9, protein: 0.7, kcal: 42, tracking: .fruit),
        drink("Jus de pomme", unit: "verre", cl: 20, carbs: 10.6, protein: 0.1, kcal: 44, tracking: .fruit),
        drink("Jus de raisin", unit: "verre", cl: 20, carbs: 16, protein: 0.3, kcal: 67, tracking: .fruit),
        drink("Jus d'ananas", unit: "verre", cl: 20, carbs: 11.6, protein: 0.4, kcal: 50, tracking: .fruit),
        drink("Jus multifruit", unit: "verre", cl: 20, carbs: 11, protein: 0.4, kcal: 49, tracking: .fruit),
        // Sodas et sirops (Ciqual 2020 : cola, cola sans sucres, limonade, tonic ; Orangina : étiquette ;
        // sirop à l'eau = sirop dilué, Ciqual 2025 code 18058).
        drink("Cola", unit: "verre", cl: 20, carbs: 10.6, kcal: 42),
        drink("Cola zéro", unit: "verre", cl: 20, carbs: 0, kcal: 0),
        drink("Limonade", unit: "verre", cl: 20, carbs: 9, kcal: 37),
        drink("Orangina", unit: "verre", cl: 20, carbs: 9.7, kcal: 41),
        drink("Tonic", unit: "verre", cl: 20, carbs: 8.6, kcal: 35),
        drink("Sirop à l'eau", unit: "verre", cl: 20, carbs: 7.7, kcal: 31.2),
    ]

    private static let base: [Food] = [
        // Féculents, poids cuit : 100 g = 20 g ou 30 g de glucides
        weighed("Légumes secs cuits (lentilles, pois chiches, haricots…)", .feculents, carbs: 20, protein: 7, kcal: 115, salt: 0.3, serving: 100, potassium: true),
        weighed("Pommes de terre cuites (eau, four, purée)", .feculents, carbs: 20, protein: 2, kcal: 90, salt: 0.1, serving: 200, tracking: .legume),
        weighed("Purée en flocons (préparée)", .feculents, carbs: 13, protein: 2.5, kcal: 85, salt: 0.5, serving: 200, tracking: .legume, potassium: true),
        weighed("Frites maison", .feculents, carbs: 40, protein: 3.5, kcal: 290, salt: 0.1, serving: 100, tracking: .legume),
        weighed("Frites au four", .feculents, carbs: 28.6, protein: 3.5, kcal: 200, salt: 0.5, serving: 140, tracking: .legume),
        weighed("Chips (sachet individuel 45 g)", .feculents, carbs: 44.4, protein: 6, kcal: 540, salt: 1.3, serving: 45, potassium: true),
        weighed("Quinoa cuit", .feculents, carbs: 20, protein: 4.4, kcal: 120, salt: 0.1, serving: 100),
        weighed("Riz cuit", .feculents, carbs: 30, protein: 4, kcal: 130, salt: 0.1, serving: 100),
        weighed("Pâtes cuites", .feculents, carbs: 30, protein: 4, kcal: 145, salt: 0.1, serving: 100),
        weighed("Pâtes complètes cuites", .feculents, carbs: 26, protein: 5, kcal: 125, salt: 0.1, serving: 100, potassium: true),
        weighed("Blé cuit", .feculents, carbs: 30, protein: 4, kcal: 140, salt: 0.1, serving: 100),
        weighed("Semoule cuite", .feculents, carbs: 30, protein: 4, kcal: 140, salt: 0.1, serving: 100),
        weighed("Gnocchi cuits", .feculents, carbs: 30, protein: 4, kcal: 150, salt: 0.9, serving: 100),
        weighed("Pommes dauphines ou noisette", .feculents, carbs: 30, protein: 3, kcal: 220, salt: 0.8, serving: 100, tracking: .legume),

        // Pains et biscottes : 20 g de glucides
        counted("Pain, baguette (1 morceau = 1/6 de baguette)", .pains, unit: "morceau", grams: 40, carbs: 20, protein: 3.3, kcal: 108, salt: 0.5),
        weighed("Pain complet", .pains, carbs: 44, protein: 9, kcal: 240, salt: 1.1, serving: 40, potassium: true),
        counted("Pain de mie (petite tranche)", .pains, unit: "tranche", grams: 20, carbs: 10, protein: 1.6, kcal: 53, salt: 0.3),
        counted("American Sandwich", .pains, unit: "tranche", grams: 40, carbs: 20, protein: 3.5, kcal: 105, salt: 0.5),
        counted("Biscotte", .pains, unit: "biscotte", grams: 9.5, carbs: 6.7, protein: 1, kcal: 39, salt: 0.125),
        counted("Cracotte", .pains, unit: "cracotte", grams: 5.5, carbs: 4, protein: 0.7, kcal: 22, salt: 0.07),

        // Viennoiseries et pâtisseries (1 viennoiserie ≈ 1 g de sel)
        counted("Croissant", .viennoiseries, unit: "pièce", grams: 45, carbs: 20, protein: 4, kcal: 190, salt: 1),
        counted("Pain au lait (35 g)", .viennoiseries, unit: "pièce", grams: 35, carbs: 18.5, protein: 3.1, kcal: 130, salt: 0.38),
        counted("Brioche (40 g)", .viennoiseries, unit: "pièce", grams: 40, carbs: 20, protein: 3.5, kcal: 145, salt: 1),
        counted("Gaufre nature", .viennoiseries, unit: "pièce", grams: 40, carbs: 20, protein: 3, kcal: 160, salt: 0.3),
        counted("Crêpe à la confiture", .viennoiseries, unit: "pièce", grams: 60, carbs: 20, protein: 3, kcal: 150, salt: 0.2),
        counted("Beignet nature", .viennoiseries, unit: "pièce", grams: 45, carbs: 20, protein: 3, kcal: 170, salt: 0.4),
        counted("Chouquette", .viennoiseries, unit: "chouquette", grams: 10, carbs: 5, protein: 1, kcal: 40, salt: 0.05),
        counted("Flan", .viennoiseries, unit: "part", grams: 100, carbs: 30, protein: 4, kcal: 160, salt: 0.2),
        counted("Pain au chocolat", .viennoiseries, unit: "pièce", grams: 65, carbs: 30, protein: 5, kcal: 270, salt: 1, potassium: true),
        counted("Éclair au chocolat", .viennoiseries, unit: "pièce", grams: 75, carbs: 30, protein: 4, kcal: 200, salt: 0.3, potassium: true),
        counted("Brownie", .viennoiseries, unit: "pièce", grams: 60, carbs: 30, protein: 3, kcal: 260, salt: 0.2, potassium: true),
        counted("Beignet à la confiture", .viennoiseries, unit: "pièce", grams: 70, carbs: 30, protein: 4, kcal: 230, salt: 0.4),
        counted("Gaufre au chocolat", .viennoiseries, unit: "pièce", grams: 60, carbs: 30, protein: 4, kcal: 270, salt: 0.3, potassium: true),
        counted("Tarte aux fruits", .viennoiseries, unit: "part", grams: 120, carbs: 40, protein: 3, kcal: 290, salt: 0.3),
        counted("Religieuse", .viennoiseries, unit: "pièce", grams: 100, carbs: 40, protein: 5, kcal: 270, salt: 0.3),
        counted("Galette des rois", .viennoiseries, unit: "part", grams: 100, carbs: 40, protein: 5, kcal: 450, salt: 0.5),
        counted("Chausson aux pommes", .viennoiseries, unit: "pièce", grams: 110, carbs: 40, protein: 4, kcal: 330, salt: 1),
        counted("Croissant aux amandes", .viennoiseries, unit: "pièce", grams: 90, carbs: 40, protein: 7, kcal: 400, salt: 1),
        counted("Millefeuille", .viennoiseries, unit: "pièce", grams: 130, carbs: 50, protein: 5, kcal: 380, salt: 0.4),
        counted("Pain aux raisins", .viennoiseries, unit: "pièce", grams: 110, carbs: 50, protein: 6, kcal: 330, salt: 1),

        // Viandes, poissons, œufs : 100 g ≈ 20 à 25 g de protéines, repère 120 g par jour
        weighed("Viande rouge ou blanche cuite", .viandes, carbs: 0, protein: 22, kcal: 160, salt: 0.15, tracking: .viande),
        weighed("Volaille cuite", .viandes, carbs: 0, protein: 22, kcal: 150, salt: 0.2, tracking: .viande),
        weighed("Poisson cuit", .viandes, carbs: 0, protein: 22, kcal: 110, salt: 0.2, tracking: .viande),
        counted("Œuf cuit", .viandes, unit: "œuf", grams: 55, carbs: 0.2, protein: 6, kcal: 80, salt: 0.2, tracking: .viande),
        counted("Jambon blanc", .viandes, unit: "tranche", grams: 50, carbs: 0.5, protein: 10, kcal: 55, salt: 1, tracking: .viande),
        counted("Jambon cru", .viandes, unit: "tranche", grams: 20, carbs: 0, protein: 5, kcal: 50, salt: 1, tracking: .viande),
        weighed("Thon au naturel (égoutté)", .viandes, carbs: 0, protein: 25, kcal: 115, salt: 1, serving: 100, tracking: .viande),
        counted("Sardine à l'huile", .viandes, unit: "sardine", grams: 25, carbs: 0, protein: 6, kcal: 55, salt: 0.25, tracking: .viande),

        // Produits laitiers et desserts lactés : 1 laitage ≈ 5 g de protéines, repère 2 à 3 par jour
        weighed("Lait (verre de 150 ml)", .laitages, carbs: 4.8, protein: 3.3, kcal: 46, salt: 0.1, serving: 150, tracking: .laitage),
        counted("Yaourt nature", .laitages, unit: "pot", grams: 125, carbs: 6, protein: 5, kcal: 65, salt: 0.15, tracking: .laitage),
        counted("Yaourt aromatisé vanille", .laitages, unit: "pot", grams: 125, carbs: 12.5, protein: 3.9, kcal: 105, salt: 0.13, tracking: .laitage),
        counted("Yaourt aromatisé aux fruits", .laitages, unit: "pot", grams: 125, carbs: 20, protein: 5, kcal: 120, salt: 0.15, tracking: .laitage),
        counted("Petit-suisse", .laitages, unit: "pot", grams: 60, carbs: 2.5, protein: 5, kcal: 70, salt: 0.05, tracking: .laitage),
        weighed("Fromage blanc (3 càs = 75 g)", .laitages, carbs: 4, protein: 6.7, kcal: 75, salt: 0.1, serving: 75, tracking: .laitage),
        weighed("Fromage", .laitages, carbs: 0.5, protein: 16.7, kcal: 370, salt: 1.67, serving: 30, tracking: .fromage),
        counted("Mousse au chocolat", .laitages, unit: "pot", grams: 60, carbs: 10, protein: 3, kcal: 120, salt: 0.1, tracking: .laitage, potassium: true),
        counted("Riz au lait", .laitages, unit: "pot", grams: 125, carbs: 20, protein: 4, kcal: 160, salt: 0.1, tracking: .laitage),
        counted("Crème dessert", .laitages, unit: "pot", grams: 125, carbs: 20, protein: 4, kcal: 150, salt: 0.15, tracking: .laitage),
        counted("Liégeois chocolat ou café", .laitages, unit: "pot", grams: 100, carbs: 20, protein: 4, kcal: 140, salt: 0.1, tracking: .laitage, potassium: true),
        counted("Flanby", .laitages, unit: "pot", grams: 100, carbs: 20, protein: 3, kcal: 120, salt: 0.1, tracking: .laitage),
        counted("Yop", .laitages, unit: "verre", grams: 180, carbs: 20, protein: 5, kcal: 150, salt: 0.15, tracking: .laitage),

        // Légumes : repère 2 portions de légumes ou pommes de terre par jour
        weighed("Légumes verts cuits", .legumes, carbs: 4, protein: 1.5, kcal: 25, salt: 0.05, serving: 150, tracking: .legume),
        weighed("Carottes cuites", .legumes, carbs: 6, protein: 0.8, kcal: 30, salt: 0.1, serving: 150, tracking: .legume),
        weighed("Crudités", .legumes, carbs: 4, protein: 1, kcal: 25, salt: 0.05, serving: 100, tracking: .legume),
        counted("Soupe industrielle", .legumes, unit: "bol", grams: 250, carbs: 12, protein: 2.5, kcal: 100, salt: 2, potassium: true),

        // Fruits : 1 portion = 20 g de glucides, repère 2 par jour
        counted("Pomme", .fruits, unit: "fruit", grams: 150, carbs: 20, protein: 0.5, kcal: 80, tracking: .fruit),
        counted("Poire", .fruits, unit: "fruit", grams: 160, carbs: 20, protein: 0.6, kcal: 85, tracking: .fruit),
        counted("Orange", .fruits, unit: "fruit", grams: 180, carbs: 20, protein: 1.5, kcal: 85, tracking: .fruit),
        counted("Pêche (grosse)", .fruits, unit: "fruit", grams: 200, carbs: 20, protein: 1.5, kcal: 80, tracking: .fruit),
        counted("Nectarine", .fruits, unit: "fruit", grams: 130, carbs: 13.3, protein: 1, kcal: 55, serving: 195, tracking: .fruit),
        counted("Pamplemousse (gros)", .fruits, unit: "fruit", grams: 300, carbs: 20, protein: 1.5, kcal: 110, tracking: .fruit),
        counted("Banane (petite, ou ½ grande)", .fruits, unit: "fruit", grams: 100, carbs: 20, protein: 1.2, kcal: 90, tracking: .fruit),
        counted("Mangue (½ grosse)", .fruits, unit: "demi", grams: 150, carbs: 20, protein: 1, kcal: 95, tracking: .fruit),
        counted("Ananas (½)", .fruits, unit: "demi", grams: 170, carbs: 20, protein: 1, kcal: 90, tracking: .fruit),
        counted("Melon (½)", .fruits, unit: "demi", grams: 300, carbs: 20, protein: 1.5, kcal: 105, tracking: .fruit),
        weighed("Fraises (barquette 300 g)", .fruits, carbs: 6.7, protein: 0.7, kcal: 32, serving: 300, tracking: .fruit),
        counted("Cerise", .fruits, unit: "cerise", grams: 8, carbs: 1.33, protein: 0.1, kcal: 5, serving: 120, tracking: .fruit),
        counted("Raisin", .fruits, unit: "grain", grams: 5.5, carbs: 0.9, protein: 0.03, kcal: 4, serving: 124, tracking: .fruit),
        counted("Litchi", .fruits, unit: "litchi", grams: 10, carbs: 1.5, protein: 0.1, kcal: 7, serving: 135, tracking: .fruit),
        counted("Mirabelle", .fruits, unit: "mirabelle", grams: 10, carbs: 1.25, protein: 0.1, kcal: 6, serving: 160, tracking: .fruit),
        counted("Abricot", .fruits, unit: "abricot", grams: 55, carbs: 5.7, protein: 0.4, kcal: 25, serving: 192, tracking: .fruit),
        counted("Kiwi", .fruits, unit: "kiwi", grams: 75, carbs: 6.7, protein: 0.8, kcal: 45, serving: 225, tracking: .fruit),
        counted("Clémentine", .fruits, unit: "clémentine", grams: 65, carbs: 6.7, protein: 0.5, kcal: 30, serving: 195, tracking: .fruit),
        counted("Prune", .fruits, unit: "prune", grams: 30, carbs: 3.3, protein: 0.2, kcal: 15, serving: 180, tracking: .fruit),
        counted("Figue", .fruits, unit: "figue", grams: 50, carbs: 8, protein: 0.4, kcal: 35, serving: 125, tracking: .fruit),
        counted("Compote sans sucre ajouté", .fruits, unit: "pot", grams: 100, carbs: 12.5, protein: 0.3, kcal: 55, tracking: .fruit),
        counted("Compote", .fruits, unit: "pot", grams: 100, carbs: 20, protein: 0.3, kcal: 85, tracking: .fruit),
        counted("Jus de fruits (verre 200 ml)", .fruits, unit: "verre", grams: 200, carbs: 20, protein: 1, kcal: 90, tracking: .fruit, potassium: true),

        // Fruits secs et oléagineux : très riches en potassium
        counted("Datte", .fruitsSecs, unit: "datte", grams: 9, carbs: 5.7, protein: 0.2, kcal: 25, serving: 32, tracking: .fruit, potassium: true),
        weighed("Abricots secs", .fruitsSecs, carbs: 60, protein: 3, kcal: 270, serving: 30, potassium: true),
        weighed("Pruneaux", .fruitsSecs, carbs: 55, protein: 2.5, kcal: 240, serving: 30, potassium: true),
        weighed("Raisins secs", .fruitsSecs, carbs: 70, protein: 3, kcal: 300, serving: 30, potassium: true),
        weighed("Amandes, noix, noisettes", .fruitsSecs, carbs: 7, protein: 20, kcal: 620, serving: 30, potassium: true),
        weighed("Cacahuètes", .fruitsSecs, carbs: 10, protein: 25, kcal: 600, salt: 1, serving: 30, potassium: true),

        // Sucre, chocolat et confiseries (le chocolat est très riche en potassium)
        counted("Sucre", .sucres, unit: "morceau", grams: 5, carbs: 5, protein: 0, kcal: 20),
        counted("Confiture", .sucres, unit: "càs", grams: 30, carbs: 20, protein: 0.1, kcal: 75),
        counted("Miel", .sucres, unit: "càs", grams: 30, carbs: 20, protein: 0.1, kcal: 95),
        counted("Nutella", .sucres, unit: "càc", grams: 15, carbs: 10, protein: 0.9, kcal: 80, salt: 0.02, potassium: true),
        counted("Chocolat en poudre (Poulain, Nesquik…)", .sucres, unit: "càs", grams: 9, carbs: 7.5, protein: 0.4, kcal: 35, potassium: true),
        counted("Chocolat", .sucres, unit: "carré", grams: 5, carbs: 2.5, protein: 0.4, kcal: 27, potassium: true),
        counted("Kinder (barre)", .sucres, unit: "barre", grams: 12.5, carbs: 6.7, protein: 1, kcal: 70, salt: 0.04, potassium: true),
        counted("Kinder Délice", .sucres, unit: "pièce", grams: 39, carbs: 20, protein: 2, kcal: 170, salt: 0.1, potassium: true),
        counted("Bounty", .sucres, unit: "barre", grams: 52, carbs: 30, protein: 2, kcal: 250, salt: 0.1, potassium: true),
        counted("Snickers", .sucres, unit: "barre", grams: 50, carbs: 30, protein: 4, kcal: 245, salt: 0.3, potassium: true),
        counted("Lion", .sucres, unit: "barre", grams: 45, carbs: 30, protein: 3, kcal: 215, salt: 0.2, potassium: true),
        counted("Kit Kat", .sucres, unit: "barre", grams: 45, carbs: 30, protein: 3, kcal: 230, salt: 0.1, potassium: true),
        weighed("M&M's", .sucres, carbs: 66.7, protein: 5, kcal: 490, salt: 0.1, serving: 45, potassium: true),
        counted("Ovomaltine (barre)", .sucres, unit: "barre", grams: 20, carbs: 15, protein: 1.5, kcal: 90, salt: 0.05, potassium: true),
        counted("Mars", .sucres, unit: "barre", grams: 55, carbs: 40, protein: 2.5, kcal: 250, salt: 0.2, potassium: true),
        counted("Twix", .sucres, unit: "barre", grams: 55, carbs: 40, protein: 2.5, kcal: 250, salt: 0.2, potassium: true),

        // Glaces
        counted("Glace", .glaces, unit: "boule", grams: 50, carbs: 10, protein: 1, kcal: 100, salt: 0.05),
        counted("Petit pot de glace", .glaces, unit: "pot", grams: 80, carbs: 20, protein: 2, kcal: 150, salt: 0.1),
        counted("Mars glacé", .glaces, unit: "pièce", grams: 55, carbs: 20, protein: 2, kcal: 190, salt: 0.1, potassium: true),
        counted("Mystère vanille", .glaces, unit: "pièce", grams: 70, carbs: 20, protein: 2.5, kcal: 210, salt: 0.1),
        counted("Cornet de glace", .glaces, unit: "pièce", grams: 80, carbs: 30, protein: 3, kcal: 220, salt: 0.15),
        counted("Magnum", .glaces, unit: "pièce", grams: 86, carbs: 30, protein: 3.5, kcal: 250, salt: 0.1, potassium: true),
        counted("Profiterole au chocolat", .glaces, unit: "profiterole", grams: 45, carbs: 13.3, protein: 2, kcal: 120, salt: 0.1, potassium: true),
        counted("Pêche melba ou banana split", .glaces, unit: "coupe", grams: 250, carbs: 50, protein: 4, kcal: 400, salt: 0.2),

        // Boissons sucrées
        counted("Ice-tea (verre 200 ml)", .boissons, unit: "verre", grams: 200, carbs: 10, protein: 0, kcal: 40),
        counted("Soda (verre 200 ml)", .boissons, unit: "verre", grams: 200, carbs: 20, protein: 0, kcal: 85),
        counted("Soda (canette 33 cl)", .boissons, unit: "canette", grams: 330, carbs: 30, protein: 0, kcal: 140),

        // Autres
        counted("Sel (sachet individuel)", .autres, unit: "sachet", grams: 1, carbs: 0, protein: 0, kcal: 0, salt: 1),
        counted("Moutarde", .autres, unit: "càs", grams: 15, carbs: 0.5, protein: 1, kcal: 25, salt: 0.5),
    ]
}
