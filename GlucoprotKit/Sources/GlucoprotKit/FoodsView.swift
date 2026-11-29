import SwiftUI

/// Gestion des aliments prédéfinis, classés par catégorie.
struct FoodsView: View {
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var editing: Food?
    @State private var scanning = false
    @State private var photographing = false
    @State private var searchingWeb = false
    /// Plat maison à créer (fiche vide) ou à modifier.
    @State private var editingRecipe: Food?
    /// Catégorie choisie dans les filtres ; nil = toutes.
    @State private var category: FoodCategory?

    var body: some View {
        let results = store.searchResults(search)
        let allGroups = store.foodsByCategory(matching: search)
        let groups = (search.isEmpty ? allGroups : results.groups).filter { category == nil || $0.category == category }
        let fresh = search.isEmpty ? [] : results.fresh.filter { category == nil || $0.category == category }
        NavigationStack {
            List {
                if search.isEmpty {
                    addSection
                }

                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button("Tous") { category = nil }
                                .buttonStyle(ChipButtonStyle(selected: category == nil))
                            ForEach(allGroups) { group in
                                Button {
                                    category = group.category
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle().fill(group.category.color).frame(width: 10, height: 10)
                                        Text(group.category.shortLabel)
                                    }
                                }
                                .buttonStyle(ChipButtonStyle(selected: category == group.category))
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if search.isEmpty && category == nil && !store.favorites.isEmpty {
                    Section {
                        ForEach(store.favorites) { food in
                            editableRow(food)
                        }
                    } header: {
                        Label("Favoris", systemImage: "star.fill")
                    }
                }

                // Aliments frais (table Ciqual) avant les produits scannés ou saisis.
                if !fresh.isEmpty {
                    Section {
                        ForEach(fresh) { food in
                            editableRow(food)
                        }
                    } header: {
                        Label("Frais (Ciqual)", systemImage: "leaf.fill")
                    } footer: {
                        Text("Légumes, fruits, légumineuses, champignons et herbes, crus ou cuits : valeurs de la table officielle \(FreshFoods.shortSource). Choisis la forme mangée (crue, cuite à l'eau, vapeur…) et pèse.")
                    }
                }

                ForEach(groups) { group in
                    Section {
                        ForEach(group.foods) { food in
                            editableRow(food)
                        }
                        .onDelete { offsets in
                            let ids = Set(offsets.map { group.foods[$0].id })
                            store.foods.removeAll { ids.contains($0.id) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Circle().fill(group.category.color).frame(width: 10, height: 10)
                            Text(group.category.label)
                        }
                    }
                }

                if search.isEmpty {
                    recipeSection
                    Section {
                        NavigationLink {
                            ClaudeHistoryView()
                        } label: {
                            Label("Historique des analyses Claude", systemImage: "clock.arrow.circlepath")
                        }
                    } footer: {
                        Text("Photos d'assiettes et d'aliments, explications des repas : à relire sans redemander à Claude.")
                    }
                }

                if search.isEmpty && category == nil {
                    Section {
                        Button("Rajouter les aliments par défaut manquants") {
                            store.restoreDefaultFoods()
                        }
                    } footer: {
                        Text(FreshFoods.aboutText)
                    }
                }
            }
            .overlay {
                if groups.isEmpty && fresh.isEmpty && !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, prompt: "Rechercher")
            .themedList()
            .navigationTitle("Aliments")
            .menuButton()
            .sheet(item: $editing) { food in
                FoodEditor(food: food)
            }
            .sheet(isPresented: $scanning) {
                ProductScanView()
            }
            .sheet(isPresented: $photographing) {
                FoodPhotoView()
            }
            .sheet(isPresented: $searchingWeb) {
                FoodWebSearchView()
            }
            .sheet(item: $editingRecipe) { food in
                RecipeEditor(food: food.recipe == nil ? nil : food)
            }
        }
    }

    /// Les trois façons d'ajouter un aliment, côte à côte.
    private var addSection: some View {
        Section {
            Button {
                searchingWeb = true
            } label: {
                Label("Chercher un aliment sur Internet", systemImage: "globe")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle(filled: true))
            HStack(spacing: 10) {
                addTile("Scanner", detail: "code-barres", systemImage: "barcode.viewfinder") {
                    scanning = true
                }
                addTile("Photo", detail: "plat, fruit…", systemImage: "camera.fill") {
                    photographing = true
                }
                .disabled(!FoodPhotoView.available(store.settings))
                addTile("À la main", detail: "valeurs / 100 g", systemImage: "square.and.pencil") {
                    editing = Food(name: "", carbs: 0, protein: 0)
                }
            }
        } header: {
            Text("Ajouter un aliment")
        } footer: {
            Text("Internet : tu tapes un nom (« bun bao »), l'app trouve ses valeurs pour 100 g et par portion. Scanner : produit emballé. Photo : Claude estime les valeurs d'un plat ou d'un aliment. À la main : tu recopies l'étiquette.")
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }

    private func addTile(_ title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.title2)
                Text(title)
                Text(detail)
                    .font(.caption2)
                    .opacity(0.8)
            }
            .padding(.vertical, 10)
        }
        .buttonStyle(SoftButtonStyle())
    }

    /// Création d'un plat maison à partir de ses ingrédients, en fin de liste.
    private var recipeSection: some View {
        Section {
            Button {
                editingRecipe = Food(name: "", carbs: 0, protein: 0)
            } label: {
                Label("Créer un plat maison", systemImage: "frying.pan")
            }
            .buttonStyle(SoftButtonStyle(filled: true))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        } header: {
            Text("Mes plats maison")
        } footer: {
            Text("Choisis les ingrédients de base (en grammes ou en % du plat) : l'app calcule les glucides et le reste pour 100 g. Le plat rejoint la catégorie « Plats maison ».")
        }
    }

    private func editableRow(_ food: Food) -> some View {
        Button {
            if food.recipe != nil {
                editingRecipe = food
            } else {
                editing = food
            }
        } label: {
            FoodRow(food: food)
        }
        .tint(.primary)
        .swipeActions(edge: .leading) {
            FavoriteButton(food: food)
        }
    }
}

struct FoodRow: View {
    let food: Food

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3)
                .fill(food.category.color)
                .frame(width: 6)
                .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 4) {
                header
                values
            }
        }
        .padding(.vertical, 2)
    }

    /// Valeurs pour 1 unité si l'aliment se compte, sinon pour 100 g.
    @ViewBuilder
    private var values: some View {
        if let issue = food.plausibilityIssue {
            Label("Fiche douteuse : \(issue.detail)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.danger)
        }
        if food.canCount, let unit = food.unit, let grams = food.unitGrams,
           let carbs = food.perUnit(food.carbs), let protein = food.perUnit(food.protein) {
            MacroPills(carbs: carbs, protein: protein, kcal: food.kcal.flatMap(food.perUnit), note: "1 \(unit) (\(food.amountText(grams: grams, digits: 0)))")
        } else {
            MacroPills(carbs: food.carbs, protein: food.protein, kcal: food.kcal, note: "100 g")
        }
    }

    private var header: some View {
            HStack(spacing: 6) {
                if food.isFavorite {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption)
                }
                Text(food.name)
                if food.potassiumRich {
                    PotassiumBadge()
                }
                if food.ciqualCode != nil {
                    FreshBadge()
                }
                if food.plausibilityIssue != nil {
                    DoubtfulBadge()
                }
            }
            .font(.body.weight(.semibold))
    }
}

/// Création ou modification d'un aliment.
///
/// Les valeurs se saisissent pour 100 g ou pour 1 unité ; elles sont enregistrées pour 100 g.
struct FoodEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var food: Food
    @State private var countable: Bool
    @State private var unitName: String
    @State private var unitGrams: Double?
    /// Dernier poids d'une unité valable : sert à ramener des valeurs « pour 1 unité » à 100 g quand le poids vient
    /// d'être vidé ou l'unité retirée (sans lui, des valeurs par portion seraient gardées comme valeurs pour 100 g).
    @State private var lastUnitGrams: Double?
    @State private var valuesPerUnit: Bool
    @State private var carbs: Double
    @State private var protein: Double
    @State private var salt: Double
    @State private var kcal: Double?
    @State private var fat: Double?
    @State private var satFat: Double?
    @State private var fiber: Double?
    @State private var alcohol: Double?
    /// Message affiché en haut du formulaire (origine des valeurs d'un produit scanné).
    private let note: String?
    /// Appelé avec l'aliment enregistré.
    private let onSave: ((Food) -> Void)?

    init(food: Food, note: String? = nil, onSave: ((Food) -> Void)? = nil) {
        self.note = note
        self.onSave = onSave
        _food = State(initialValue: food)
        _countable = State(initialValue: food.canCount)
        _unitName = State(initialValue: food.unit ?? "portion")
        _unitGrams = State(initialValue: food.unitGrams)
        _lastUnitGrams = State(initialValue: (food.unitGrams ?? 0) > 0 ? food.unitGrams : nil)
        // Toujours ouverte « pour 100 g » (valeurs enregistrées) : corriger ensuite le poids d'une portion ne change
        // que la portion, jamais les valeurs pour 100 g. En « pour 1 portion » (valeurs lues sur l'étiquette pour une
        // portion), c'est l'inverse : changer le poids change les valeurs pour 100 g, affichées dans la section Portion.
        _valuesPerUnit = State(initialValue: false)
        _carbs = State(initialValue: food.carbs)
        _protein = State(initialValue: food.protein)
        _salt = State(initialValue: food.salt)
        _kcal = State(initialValue: food.kcal)
        _fat = State(initialValue: food.fat)
        _satFat = State(initialValue: food.satFat)
        _fiber = State(initialValue: food.fiber)
        _alcohol = State(initialValue: food.alcohol)
    }

    /// Poids en grammes vu en cl pour une boisson (1 cl = 10 g), comme dans les repas.
    private func volume(_ grams: Binding<Double?>) -> Binding<Double?> {
        grams.displayed(for: food)
    }

    private var isNew: Bool { !store.foods.contains { $0.id == food.id } }
    private var trimmedUnit: String { unitName.trimmingCharacters(in: .whitespaces) }
    private var hasUnit: Bool { countable && !trimmedUnit.isEmpty && (unitGrams ?? 0) > 0 }
    /// Les valeurs saisies sont pour 1 unité (sinon pour 100 g).
    private var perUnit: Bool { countable && valuesPerUnit }
    private var unitLabel: String { trimmedUnit.isEmpty ? "unité" : trimmedUnit }

    /// Provenance d'un aliment frais du catalogue Ciqual.
    private var ciqualNote: String? {
        food.ciqualCode.flatMap { code in FreshFoods.all.first { $0.code == code }?.sourceNote }
    }

    /// Passe des valeurs saisies aux valeurs pour 100 g (1 si elles le sont déjà).
    private var toPer100: Double { perUnit ? 100 / (unitGrams ?? 100) : 1 }

    /// Cohérence des valeurs saisies, ramenées à 100 g (signalée, jamais bloquante).
    private var currentIssue: FoodPlausibility.Issue? {
        let factor = toPer100
        return FoodPlausibility.issues(
            carbs: carbs * factor, protein: protein * factor, fat: fat.map { $0 * factor },
            alcohol: alcohol.map { $0 * factor }, kcal: kcal.map { $0 * factor }, salt: salt * factor,
            isVegetable: food.category == .legumes || food.tracking == .legume
        ).first
    }

    /// Valeurs ramenées à 100 g dans les bornes, quelle que soit la référence de saisie.
    private var isValid: Bool {
        let factor = toPer100
        return !food.name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!countable || hasUnit)
            && carbs >= 0 && protein >= 0 && salt >= 0
            && carbs * factor <= 100 && protein * factor <= 100 && salt * factor <= 100
            && (kcal ?? 0) >= 0 && (kcal ?? 0) * factor <= 900
    }

    var body: some View {
        NavigationStack {
            Form {
                if let note = note ?? ciqualNote {
                    Section {
                        Label(note, systemImage: "info.circle")
                            .font(.footnote)
                    }
                }

                if let issue = currentIssue {
                    Section {
                        Label("Fiche douteuse : \(issue.detail). Compare avec l'emballage ou choisis l'aliment frais (Ciqual) : un repas avec cette fiche affichera une alerte avant le bolus.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.danger)
                    }
                    .listRowBackground(Theme.dangerSoft)
                }

                Section {
                    TextField("Nom", text: $food.name)
                    Toggle(isOn: $food.isFavorite) {
                        Label("Favori", systemImage: "star.fill")
                    }
                    Picker("Catégorie", selection: $food.category) {
                        ForEach(FoodCategory.allCases) { category in
                            Text("\(category.emoji) \(category.label)").tag(category)
                        }
                    }
                }

                Section {
                    // Valeurs de l'étiquette pour 1 portion : seulement une fois le poids de la portion connu
                    // (sans poids, les valeurs ne pourraient pas être ramenées à 100 g).
                    if hasUnit {
                        Picker("Valeurs", selection: $valuesPerUnit) {
                            Text(food.isDrink ? "Pour 100 mL" : "Pour 100 g").tag(false)
                            Text("Pour 1 \(unitLabel)").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    NumberRow(title: "Glucides", value: $carbs, unit: "g")
                    NumberRow(title: "Protéines", value: $protein, unit: "g")
                    NumberRow(title: "Sel", value: $salt, unit: "g")
                    HStack {
                        Text("Calories")
                        Spacer()
                        TextField("—", value: $kcal, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text("kcal")
                            .foregroundStyle(.secondary)
                    }
                    OptionalNumberRow(title: "Lipides", value: $fat)
                    OptionalNumberRow(title: "dont acides gras saturés", value: $satFat)
                    OptionalNumberRow(title: "Fibres", value: $fiber)
                    if food.isDrink || alcohol != nil {
                        OptionalNumberRow(title: "Alcool", value: $alcohol)
                    }
                } header: {
                    Text(perUnit ? "Valeurs pour 1 \(unitLabel)" : food.isDrink ? "Valeurs pour 100 mL (10 cl)" : "Valeurs pour 100 g")
                } footer: {
                    Text("Prends le total des glucides, pas seulement « dont sucres ». Si l'étiquette donne le sodium, multiplie-le par 2,5 pour avoir le sel. Pour les calories, prends le nombre en kcal, pas en kJ. Les lipides sont les « matières grasses » de l'étiquette, envoyées dans Santé. Les acides gras saturés et les fibres servent au suivi du cholestérol."
                         + (food.isDrink ? " L'alcool, en grammes (un verre de vin de 12,5 cl en a environ 12 g), déclenche le rappel du risque d'hypo." : ""))
                }

                Section {
                    Toggle("Se compte en portions", isOn: $countable)
                    if countable {
                        HStack {
                            Text("Nom")
                            Spacer()
                            TextField("portion, biscotte, pot…", text: $unitName)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text(food.isDrink ? "Volume d'1 \(unitLabel)" : "Poids d'1 \(unitLabel)")
                            Spacer()
                            TextField("—", value: volume($unitGrams), format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 80)
                            Text(food.displayUnit(.grams))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if hasUnit, let unitGrams {
                        let label = perUnit
                            ? (food.isDrink ? "Pour 100 mL" : "Pour 100 g")
                            : "Pour 1 \(unitLabel) (\(food.amountText(grams: unitGrams)))"
                        let factor = perUnit ? 100 / unitGrams : unitGrams / 100
                        LabeledContent(label) {
                            Text(Self.summary(kcal: kcal.map { $0 * factor }, carbs: carbs * factor, protein: protein * factor,
                                              fat: fat.map { $0 * factor }, salt: salt * factor))
                                .multilineTextAlignment(.trailing)
                        }
                        .font(.subheadline)
                    }
                } header: {
                    Text("Portion")
                } footer: {
                    Text(food.isDrink
                         ? (countable
                            ? "Tu pourras saisir cette boisson en nombre (2 verres) ou en cl. Le volume sert à passer de l'un à l'autre et à calculer les apports d'une portion : lis-le sur l'étiquette ou sur le verre."
                            : "La boisson se saisit en cl. Active « Se compte en portions » pour la saisir en verres ou en bouteilles.")
                         : countable
                         ? "Tu pourras saisir cet aliment en portions (2 biscottes) ou en grammes. Le poids sert à passer de l'un à l'autre et à calculer les apports d'une portion : lis-le sur l'étiquette ou pèse une portion une fois."
                         : "L'aliment se saisit en grammes. Active « Se compte en portions » pour le saisir en portions (1 sachet, 2 biscuits).")
                }

                Section {
                    HStack {
                        Text("Portion habituelle")
                        Spacer()
                        TextField("—", value: volume($food.servingGrams), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text(food.displayUnit(.grams))
                            .foregroundStyle(.secondary)
                    }
                    Picker("Compté dans", selection: $food.tracking) {
                        Text("Rien").tag(Tracking?.none)
                        ForEach(Tracking.allCases) { tracking in
                            Text(tracking.label).tag(Tracking?.some(tracking))
                        }
                    }
                    Toggle("Très riche en potassium", isOn: $food.potassiumRich)
                } header: {
                    Text("Repères de la diététicienne")
                } footer: {
                    Text(food.isDrink
                         ? "La portion, en cl, sert de volume par défaut et, pour un jus, à compter les portions de fruits (1 portion = 20 g de glucides, soit environ 22 cl de jus d'orange)."
                         : "La portion sert de grammage par défaut et pour compter les portions de fruits, laitages et légumes (par exemple 1 pomme = 150 g, 1 yaourt = 125 g).")
                }
            }
            .onChange(of: valuesPerUnit) { _, nowPerUnit in
                // Garde les mêmes quantités réelles quand on change de référence (poids vidé : le dernier valable).
                guard let grams = (unitGrams ?? 0) > 0 ? unitGrams : lastUnitGrams, grams > 0 else { return }
                let factor = nowPerUnit ? grams / 100 : 100 / grams
                carbs *= factor
                protein *= factor
                salt *= factor
                kcal = kcal.map { $0 * factor }
                fat = fat.map { $0 * factor }
                satFat = satFat.map { $0 * factor }
                fiber = fiber.map { $0 * factor }
                alcohol = alcohol.map { $0 * factor }
            }
            .onChange(of: unitGrams) { _, grams in
                if let grams, grams > 0 { lastUnitGrams = grams }
            }
            .onChange(of: hasUnit) { _, known in
                // Plus d'unité utilisable (poids ou nom vidé, interrupteur coupé) : retour aux valeurs pour 100 g,
                // converties avec le dernier poids valable.
                if !known { valuesPerUnit = false }
            }
            .navigationTitle(isNew ? "Nouvel aliment" : "Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save)
                        .disabled(!isValid)
                }
            }
        }
    }

    /// « 120 kcal · glucides 18 g · protéines 3 g · lipides 4 g · sel 0,3 g » (valeurs inconnues omises).
    static func summary(kcal: Double?, carbs: Double, protein: Double, fat: Double?, salt: Double) -> String {
        var parts: [String] = []
        if let kcal { parts.append("\(kcal.fr(0)) kcal") }
        parts.append("glucides \(carbs.fr(1)) g")
        parts.append("protéines \(protein.fr(1)) g")
        if let fat { parts.append("lipides \(fat.fr(1)) g") }
        parts.append("sel \(salt.fr(2)) g")
        return parts.joined(separator: " · ")
    }

    private func save() {
        food.name = food.name.trimmingCharacters(in: .whitespaces)
        food.unit = hasUnit ? trimmedUnit : nil
        food.unitGrams = hasUnit ? unitGrams : nil
        // Valeurs toujours enregistrées pour 100 g.
        let factor = toPer100
        food.carbs = carbs * factor
        food.protein = protein * factor
        food.salt = salt * factor
        food.kcal = kcal.map { $0 * factor }
        food.fat = fat.map { $0 * factor }
        food.satFat = satFat.map { $0 * factor }
        food.fiber = fiber.map { $0 * factor }
        food.alcohol = alcohol.map { $0 * factor }.flatMap { $0 > 0 ? $0 : nil }
        if food.servingGrams == nil, let unitGrams = food.unitGrams {
            food.servingGrams = unitGrams
        }
        store.upsert(food)
        onSave?(food)
        dismiss()
    }
}

/// Ligne de formulaire avec un champ numérique aligné à droite.
struct NumberRow: View {
    let title: String
    @Binding var value: Double
    let unit: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", value: $value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
            Text(unit)
                .foregroundStyle(.secondary)
        }
    }
}

/// Valeur facultative en grammes (vide : inconnue).
private struct OptionalNumberRow: View {
    let title: String
    @Binding var value: Double?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: $value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
            Text("g").foregroundStyle(.secondary)
        }
    }
}

/// Pastille d'un aliment frais tiré de la table Ciqual.
struct FreshBadge: View {
    var body: some View {
        Text("Frais (Ciqual)")
            .font(.caption2.bold())
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(.white)
            .background(Theme.good, in: Capsule())
            .accessibilityLabel("Aliment frais, table Ciqual")
    }
}

/// Pastille d'une fiche aux valeurs incohérentes (`FoodPlausibility`).
struct DoubtfulBadge: View {
    var body: some View {
        Label("Douteuse", systemImage: "exclamationmark.triangle.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption2.bold())
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(.white)
            .background(Theme.danger, in: Capsule())
            .accessibilityLabel("Fiche douteuse")
    }
}
