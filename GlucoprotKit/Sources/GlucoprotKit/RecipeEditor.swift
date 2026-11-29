import SwiftUI

/// Création d'un plat maison à partir de ses ingrédients : l'app calcule ses valeurs pour 100 g.
struct RecipeEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var food: Food
    @State private var recipe: Recipe
    @State private var choosingIngredient = false
    @FocusState private var keyboardFocused: Bool

    init(food: Food? = nil) {
        let food = food ?? Food(name: "", category: .platsMaison, carbs: 0, protein: 0, servingGrams: 300)
        _food = State(initialValue: food)
        _recipe = State(initialValue: food.recipe ?? Recipe())
    }

    private var isNew: Bool { !store.foods.contains { $0.id == food.id } }
    private var unit: String { recipe.byPercent ? "%" : "g" }
    /// En %, le plat est complet quand les parts font 100 % (à 2 % près).
    private var percentComplete: Bool { abs(recipe.total - 100) <= 2 }

    private var isValid: Bool {
        !food.name.trimmingCharacters(in: .whitespaces).isEmpty && recipe.total > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom du plat (ex. : Soupe de légumes)", text: $food.name)
                    HStack {
                        Text("Portion habituelle")
                        Spacer()
                        TextField("—", value: $food.servingGrams, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .focused($keyboardFocused)
                        Text("g").foregroundStyle(.secondary)
                    }
                    Toggle(isOn: $food.isFavorite) {
                        Label("Favori", systemImage: "star.fill")
                    }
                } header: {
                    Text("1. Le plat")
                }

                Section {
                    Picker("Saisie", selection: $recipe.byPercent) {
                        Text("En grammes").tag(false)
                        Text("En % du plat").tag(true)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("2. Comment indiquer les quantités")
                } footer: {
                    Text(recipe.byPercent
                         ? "Donne la part approximative de chaque ingrédient dans le plat (ex. : 40 % de pommes de terre). Le total doit faire 100 %."
                         : "Indique le poids de chaque ingrédient dans la marmite. L'app calcule la part de chacun.")
                }

                ingredientsSection

                if !recipe.byPercent {
                    Section {
                        HStack {
                            Text("Poids du plat fini")
                            Spacer()
                            TextField("—", value: $recipe.cookedWeight, format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 80)
                                .focused($keyboardFocused)
                            Text("g").foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("4. Après cuisson (facultatif)")
                    } footer: {
                        Text("Pèse le plat cuit (sans le récipient) si de l'eau s'est évaporée : les valeurs pour 100 g en tiennent compte. Laisse vide sinon (\(recipe.total.fr(0)) g, la somme des ingrédients).")
                    }
                }

                if recipe.total > 0 {
                    resultSection
                }
            }
            .themedList()
            .navigationTitle(isNew ? "Nouveau plat maison" : "Modifier le plat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save)
                        .disabled(!isValid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .sheet(isPresented: $choosingIngredient) {
                IngredientPicker(excluding: food.id) { picked in
                    let amount = recipe.byPercent ? 0 : (picked.servingGrams ?? 100)
                    recipe.ingredients.append(Recipe.Ingredient(food: picked, amount: amount))
                }
            }
            .onChange(of: recipe.byPercent) { _, nowPercent in
                convertAmounts(toPercent: nowPercent)
            }
            .onAppear(perform: refreshIngredients)
        }
    }

    private var ingredientsSection: some View {
        Section {
            ForEach($recipe.ingredients) { $ingredient in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(ingredient.name)
                        Spacer()
                        TextField("0", value: $ingredient.amount, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .focused($keyboardFocused)
                        Text(unit).foregroundStyle(.secondary)
                    }
                    Text(detail(for: ingredient))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
            .onDelete { recipe.ingredients.remove(atOffsets: $0) }

            Button {
                choosingIngredient = true
            } label: {
                Label("Ajouter un ingrédient", systemImage: "plus")
            }
            Button {
                recipe.ingredients.append(.water(amount: recipe.byPercent ? 0 : 500))
            } label: {
                Label("Ajouter de l'eau ou du bouillon", systemImage: "drop")
            }
        } header: {
            Text("3. Les ingrédients")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if recipe.byPercent {
                    let rest = 100 - recipe.total
                    Text(percentComplete
                         ? "Total : \(recipe.total.fr(0)) %, tout est réparti."
                         : rest > 0
                            ? "Total : \(recipe.total.fr(0)) %, il reste \(rest.fr(0)) % à répartir."
                            : "Total : \(recipe.total.fr(0)) %, c'est \((-rest).fr(0)) % de trop.")
                        .font(.subheadline.bold())
                        .foregroundStyle(percentComplete ? Theme.good : Theme.warning)
                }
                Text("Prends les féculents cuits (riz cuit, pâtes cuites) : ce sont leurs valeurs dans tes aliments. Une soupe contient surtout de l'eau : n'oublie pas de l'ajouter. Glisse vers la gauche pour retirer un ingrédient.")
            }
        }
    }

    /// Valeurs du plat pour 100 g et pour une portion, en grand sur une carte sombre.
    private var resultSection: some View {
        let values = recipe.per100g
        let serving = food.servingGrams ?? 0
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                OverlineText("Pour 100 g de plat")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(values.carbs.fr()) g")
                        .font(.system(size: 44, weight: .heavy, design: .rounded))
                    Text("de glucides")
                        .font(.headline)
                        .foregroundStyle(Theme.heroMuted)
                }
                Text("\(values.protein.fr()) g protéines · \(values.kcal.map { "\($0.fr(0)) kcal" } ?? "kcal inconnues") · sel \(values.salt.fr(2)) g")
                    .font(.subheadline)
                    .foregroundStyle(Theme.heroMuted)
                if let fat = values.fat {
                    Text("Lipides \(fat.fr()) g")
                        .font(.subheadline)
                        .foregroundStyle(Theme.heroMuted)
                }
                if let satFat = values.satFat, let fiber = values.fiber {
                    Text("Graisses saturées \(satFat.fr()) g · fibres \(fiber.fr()) g")
                        .font(.subheadline)
                        .foregroundStyle(Theme.heroMuted)
                }
                if serving > 0 {
                    Text("Une portion de \(serving.fr(0)) g : \((values.carbs * serving / 100).fr(0)) g de glucides")
                        .font(.subheadline.bold())
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 6)
            .heroRows()
        } footer: {
            if recipe.byPercent && !percentComplete {
                Text("Les parts ne font pas 100 % : le calcul les ramène à 100 %. Complète la répartition pour une estimation plus juste.")
            } else {
                Text("Estimation d'après les valeurs moyennes de tes aliments. Le plat est enregistré dans « Plats maison » avec ses ingrédients : tu pourras les modifier plus tard.")
            }
        }
    }

    /// « 35 % du plat · 15 g glucides / 100 g » sous chaque ingrédient.
    private func detail(for ingredient: Recipe.Ingredient) -> String {
        var parts: [String] = []
        if !recipe.byPercent && recipe.total > 0 {
            parts.append("\((recipe.share(of: ingredient) * 100).fr(0)) % du plat")
        }
        parts.append("\(ingredient.carbs.fr()) g glucides / 100 g")
        return parts.joined(separator: " · ")
    }

    /// Passe les quantités de grammes en % (ou l'inverse) en gardant les mêmes proportions.
    private func convertAmounts(toPercent: Bool) {
        let total = recipe.total
        guard total > 0 else { return }
        // Retour aux grammes : on reprend le poids du plat fini, ou 1 kg par défaut.
        let weight = recipe.cookedWeight ?? 1000
        for index in recipe.ingredients.indices {
            let share = max(0, recipe.ingredients[index].amount) / total
            recipe.ingredients[index].amount = (share * (toPercent ? 100 : weight)).rounded()
        }
        if toPercent { recipe.cookedWeight = nil }
    }

    /// Reprend les valeurs des aliments corrigés depuis la création du plat.
    private func refreshIngredients() {
        for index in recipe.ingredients.indices {
            guard let id = recipe.ingredients[index].foodID,
                  let current = store.foods.first(where: { $0.id == id }) else { continue }
            let amount = recipe.ingredients[index].amount
            let ingredientID = recipe.ingredients[index].id
            recipe.ingredients[index] = Recipe.Ingredient(food: current, amount: amount)
            recipe.ingredients[index].id = ingredientID
        }
    }

    private func save() {
        let values = recipe.per100g
        food.name = food.name.trimmingCharacters(in: .whitespaces)
        food.category = .platsMaison
        food.carbs = values.carbs
        food.protein = values.protein
        food.salt = values.salt
        food.kcal = values.kcal
        food.fat = values.fat
        food.satFat = values.satFat
        food.fiber = values.fiber
        food.recipe = recipe
        store.upsert(food)
        dismiss()
    }
}

/// Choix d'un ingrédient parmi les aliments, avec recherche.
private struct IngredientPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    /// Le plat en cours de création, qui ne peut pas être son propre ingrédient.
    let excluding: UUID
    let onPick: (Food) -> Void

    var body: some View {
        NavigationStack {
            List {
                let results = store.searchResults(search)
                if !search.isEmpty && !results.fresh.isEmpty {
                    Section {
                        ForEach(results.fresh) { food in
                            Button {
                                onPick(food)
                                dismiss()
                            } label: {
                                FoodRow(food: food)
                            }
                            .tint(.primary)
                        }
                    } header: {
                        Label("Frais (Ciqual)", systemImage: "leaf.fill")
                    }
                }
                ForEach(search.isEmpty ? store.foodsByCategory(matching: search) : results.groups) { group in
                    Section(group.category.label) {
                        ForEach(group.foods.filter { $0.id != excluding }) { food in
                            Button {
                                onPick(food)
                                dismiss()
                            } label: {
                                FoodRow(food: food)
                            }
                            .tint(.primary)
                        }
                    }
                }
            }
            .overlay {
                if !search.isEmpty && store.foodsByCategory(matching: search).isEmpty && store.freshFoods(matching: search).isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, prompt: "Rechercher un ingrédient")
            .themedList()
            .navigationTitle("Ajouter un ingrédient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }
}
