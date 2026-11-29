import SwiftUI

/// Aliment du plat en cours de réglage.
private struct AdvisedItem: Identifiable {
    let id = UUID()
    var food: Food
    var quantity: Double
    var mode: QuantityMode
    /// Quantité réglée par le calcul (souvent la viande, le poisson ou le plat).
    var adjustable: Bool
    /// Quantité avant le dernier calcul, rappelée à côté de la nouvelle.
    var before: Double?

    var item: MealItem { food.item(quantity: quantity, mode: mode) }
    var line: QuantityAdvisor.Line { .init(food: food, quantity: quantity, mode: mode, adjustable: adjustable) }
}

/// Onglet Conseils : quelle quantité manger pour rester dans ses repères du jour, calculé sans IA.
struct RecommendationView: View {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @State private var moment = MealMoment.suggested(for: .now)
    @State private var isLastMeal = true
    @State private var nutrients: Set<Nutrient> = [.protein]
    /// Parts du repas tapées à la main ; absente : celle calculée.
    @State private var customParts: [Nutrient: Double] = [:]
    @State private var items: [AdvisedItem] = []
    @State private var showingPicker = false
    @State private var outcome: String?
    @State private var showingSaved = false
    @FocusState private var keyboardFocused: Bool

    private var settings: Settings { store.settings }
    private var mealItems: [MealItem] { items.map(\.item) }
    private var lines: [QuantityAdvisor.Line] { items.map(\.line) }
    private var isEvening: Bool { moment == .dinner || moment == .eveningSnack }
    /// Valeurs choisies, dans l'ordre de la liste.
    private var selected: [Nutrient] { Nutrient.allCases.filter { nutrients.contains($0) } }

    private func eaten(_ nutrient: Nutrient) -> Double {
        let day = DayTotals(meals: store.meals(on: .now))
        switch nutrient {
        case .protein: return day.protein
        case .carbs: return day.carbs
        case .satFat: return day.satFat
        case .kcal: return day.kcal
        case .fiber: return day.fiber
        }
    }

    private func budget(_ nutrient: Nutrient) -> MealBudget? {
        nutrient.dailyGoal(settings).map {
            MealBudget.make(nutrient: nutrient, moment: moment, isLastMeal: isLastMeal, dailyGoal: $0, eaten: eaten(nutrient))
        }
    }

    private func part(_ nutrient: Nutrient) -> Double? { customParts[nutrient] ?? budget(nutrient)?.budget }

    private func dishValue(_ nutrient: Nutrient) -> Double {
        mealItems.reduce(0) { $0 + (nutrient.value(of: $1) ?? 0) }
    }

    /// Parts des valeurs choisies qui ont un repère.
    private var parts: [Nutrient: Double] {
        Dictionary(uniqueKeysWithValues: selected.compactMap { nutrient in part(nutrient).map { (nutrient, $0) } })
    }

    /// Maximums choisis dont le quota du jour est déjà atteint, ou que le reste du plat dépasse même sans les aliments réglés.
    private var blocked: [Nutrient] {
        guard !items.isEmpty else { return selected.filter { !$0.isMinimum && (budget($0)?.remaining ?? 1) <= 0 } }
        let fixedTooHigh = Set(QuantityAdvisor.advise(lines, parts: parts).fixedTooHigh)
        return selected.filter { nutrient in
            guard !nutrient.isMinimum, let budget = budget(nutrient) else { return false }
            return budget.remaining <= 0 || fixedTooHigh.contains(nutrient)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Une aide pour régler tes quantités, calculée dans l'app, sans IA. Rien n'est enregistré tant que tu ne valides pas.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                momentSection
                nutrientSection
                itemsSection
                analysisSection
                if !blocked.isEmpty {
                    alternativeSection
                }
                if !items.isEmpty {
                    adjustSection
                    resultSection
                    validateSection
                }
            }
            .themedList()
            .navigationTitle("Conseils")
            .menuButton()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !items.isEmpty {
                        Button("Effacer", role: .destructive, action: reset)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .sheet(isPresented: $showingPicker) {
                FoodPicker { food, quantity, mode in add(food, quantity: quantity, mode: mode) }
            }
            .alert("Repas enregistré", isPresented: $showingSaved) {
                Button("OK") {}
            } message: {
                Text("Ajouté à « \(moment.label) » dans l'onglet Journée.")
            }
            .onChange(of: nutrients) {
                outcome = nil
                for index in items.indices {
                    items[index].adjustable = selected.contains { $0.adjustsByDefault(items[index].food) }
                }
            }
            .onChange(of: moment) { customParts = [:] }
            .onChange(of: isLastMeal) { customParts = [:] }
        }
    }

    // MARK: - 1. Le repas

    private var momentSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MealMoment.allCases) { choice in
                        Button(choice.label) { moment = choice }
                            .buttonStyle(ChipButtonStyle(selected: choice == moment))
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            if isEvening {
                Toggle("C'est mon dernier repas de la journée", isOn: $isLastMeal)
            }
        } header: {
            Text("1. Quel repas ?")
        } footer: {
            if isEvening {
                Text(isLastMeal
                     ? "Tout ce qu'il te reste pour la journée est pour ce repas."
                     : "Une petite part est gardée pour ce que tu mangeras encore après.")
            } else {
                Text("Choisi selon l'heure. Le matin, peu de protéines ; le midi, la moitié de ce qu'il te reste ; le soir, le reste.")
            }
        }
    }

    // MARK: - 2. Les valeurs à surveiller

    private var nutrientSection: some View {
        Section {
            ForEach(Nutrient.allCases) { option in
                let isOn = nutrients.contains(option)
                Button {
                    if isOn {
                        // Au moins une valeur reste choisie.
                        if nutrients.count > 1 { nutrients.remove(option) }
                    } else {
                        nutrients.insert(option)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: option.symbol)
                            .font(.title3)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label).font(.headline)
                            Text(option.detail).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName: isOn ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(isOn ? Theme.accent : Theme.muted.opacity(0.5))
                    }
                }
                .tint(.primary)
            }
        } header: {
            Text("2. Sur quoi veux-tu jouer ?")
        } footer: {
            Text("Tu peux en cocher plusieurs, par exemple les protéines et le gras : les quantités respecteront les deux.")
        }
    }

    // MARK: - 3. Le plat

    private var itemsSection: some View {
        Section {
            ForEach($items) { $draft in
                let item = draft.item
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button {
                            draft.adjustable.toggle()
                            outcome = nil
                        } label: {
                            Image(systemName: draft.adjustable ? "slider.horizontal.3" : "lock.fill")
                                .foregroundStyle(draft.adjustable ? Theme.accent : Theme.muted)
                                .frame(width: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(draft.adjustable ? "Quantité réglée par le calcul" : "Quantité gardée")
                        Text(draft.food.name)
                            .font(.headline)
                        if draft.food.potassiumRich {
                            PotassiumBadge()
                        }
                        Spacer()
                        TextField("0", value: $draft.quantity.displayed(for: draft.food, mode: draft.mode), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .focused($keyboardFocused)
                        ModeMenu(food: draft.food, quantity: $draft.quantity, mode: $draft.mode)
                    }
                    MacroPills(
                        carbs: item.carbs,
                        protein: item.protein,
                        kcal: item.kcal,
                        note: draft.mode == .units ? "≈ \(draft.food.amountText(grams: item.grams, digits: 0))" : nil
                    )
                    if let before = draft.before, before != draft.quantity {
                        Text("Avant le calcul : \(quantityText(draft.food, before, draft.mode))")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .padding(.vertical, 2)
            }
            .onDelete {
                items.remove(atOffsets: $0)
                outcome = nil
            }

            Button {
                showingPicker = true
            } label: {
                Label("Ajouter un aliment ou un plat", systemImage: "plus")
            }
            .buttonStyle(SoftButtonStyle())
            .padding(.vertical, 4)
        } header: {
            Text("3. Ton plat")
        } footer: {
            Text("Entre ton plat avec une quantité approximative. \(Image(systemName: "slider.horizontal.3")) : l'app peut régler la quantité (souvent la viande, le poisson ou le plat). \(Image(systemName: "lock.fill")) : ta quantité est gardée. Touche l'icône pour changer.")
        }
    }

    // MARK: - 4. Analyse

    private var analysisSection: some View {
        let others = items.isEmpty ? [] : Nutrient.allCases.filter { nutrient in
            guard !nutrients.contains(nutrient), !nutrient.isMinimum, let part = part(nutrient) else { return false }
            return dishValue(nutrient) > part + 0.05
        }
        return Section {
            ForEach(selected) { nutrient in
                NutrientCard(
                    nutrient: nutrient,
                    budget: budget(nutrient),
                    part: part(nutrient),
                    lines: lines,
                    customPart: Binding(get: { customParts[nutrient] }, set: { customParts[nutrient] = $0 }),
                    focus: $keyboardFocused
                )
            }
            ForEach(others) { nutrient in
                HStack {
                    Label {
                        Text("\(nutrient.label) : ton plat dépasse aussi ta part (\(nutrient.format(dishValue(nutrient))) pour \(nutrient.format(part(nutrient) ?? 0))).")
                            .font(.subheadline)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                    Spacer()
                    Button("Jouer aussi dessus") { nutrients.insert(nutrient) }
                        .font(.caption.bold())
                        .buttonStyle(.borderless)
                }
            }
        } header: {
            Text(items.isEmpty ? "4. Ta part pour ce repas" : "4. Analyse de ton plat")
        } footer: {
            Text("Calculé avec tout ce que tu as enregistré aujourd'hui. C'est un repère, pas une prescription.")
        }
    }

    // MARK: - Alternative quand le quota est atteint

    private var alternativeSection: some View {
        let avoid = Set(blocked)
        let rich = items.filter { item in
            avoid.contains { nutrient in
                (nutrient.per100g(item.food) ?? 0) >= nutrient.richPer100g
                    || (nutrient.value(of: item.item) ?? 0) >= 0.4 * max(dishValue(nutrient), 0.1)
            }
        }
        let suggestions = QuantityAdvisor.alternatives(from: store.sortedFoods, avoiding: avoid, excluding: Set(items.map(\.food.name)))
        return Section {
            ForEach(blocked) { nutrient in
                Text(nutrient.alternativeHint)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rich) { item in
                Button(role: .destructive) {
                    items.removeAll { $0.id == item.id }
                    outcome = nil
                } label: {
                    Label("Retirer \(item.food.name) du plat", systemImage: "minus.circle")
                }
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("À la place, dans tes aliments :")
                        .font(.subheadline.bold())
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(suggestions) { food in
                                Button {
                                    let mode = food.defaultMode
                                    add(food, quantity: food.defaultQuantity(mode), mode: mode)
                                } label: {
                                    VStack(spacing: 2) {
                                        Text("\(food.category.emoji) \(food.name)")
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(food.defaultQuantityText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 12)
                                    .background(Theme.neutralSoft, in: RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Une alternative")
        } footer: {
            if !suggestions.isEmpty {
                Text("Touche un aliment pour l'ajouter à ton plat.")
            }
        }
    }

    // MARK: - Calcul

    private var adjustSection: some View {
        Section {
            Button(action: adjust) {
                Label("Ajuster les quantités de mon plat", systemImage: "wand.and.stars")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(parts.isEmpty)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            if let outcome {
                Text(outcome)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
            }
        } footer: {
            Text("Tu peux ensuite changer chaque quantité à la main dans ton plat.")
        }
    }

    // MARK: - Résultat, comme sur l'écran Repas

    private var resultSection: some View {
        let carbs = mealItems.reduce(0) { $0 + $1.carbs }
        let protein = mealItems.reduce(0) { $0 + $1.protein }
        let kcal = mealItems.reduce(0) { $0 + ($1.kcal ?? 0) }
        let salt = mealItems.reduce(0) { $0 + $1.salt }
        return Section {
            HStack(spacing: 8) {
                StatTile(title: "Glucides", value: "\(carbs.fr()) g", foreground: Theme.carbs, background: Theme.carbsSoft)
                StatTile(title: "Protéines", value: "\(protein.fr()) g", foreground: Theme.protein, background: Theme.proteinSoft)
                StatTile(
                    title: "Calories",
                    value: kcal.fr(0),
                    detail: mealItems.contains { $0.kcal == nil } ? "au moins" : "kcal",
                    foreground: Theme.kcal,
                    background: Theme.kcalSoft,
                    icon: .eaten
                )
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            LabeledContent("Sel", value: "\(salt.fr(2)) g")
            LabeledContent("Gras (graisses saturées)", value: "\(dishValue(.satFat).fr(1)) g")
            LabeledContent("Fibres", value: "\(dishValue(.fiber).fr(1)) g")
            ForEach(selected) { nutrient in
                if let part = part(nutrient) {
                    gauge(nutrient, part: part)
                }
            }
        } header: {
            Text("Ton plat avec ces quantités")
        }
    }

    private func gauge(_ nutrient: Nutrient, part: Double) -> some View {
        let value = dishValue(nutrient)
        let fits = nutrient.isMinimum ? value >= part : value <= part + 0.05
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(nutrient.label) : \(nutrient.format(value)) sur \(nutrient.format(part)) \(nutrient.isMinimum ? "visés" : "au plus")")
                    .font(.subheadline.bold())
                Spacer()
                Image(systemName: fits ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(fits ? Theme.good : Theme.warning)
            }
            ProgressView(value: min(value / max(part, 0.1), 1))
                .tint(fits ? Theme.good : Theme.warning)
            if mealItems.contains(where: { nutrient.value(of: $0) == nil }) {
                Text("Valeur inconnue pour un aliment au moins : le total est un minimum.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Validation

    private var validateSection: some View {
        Section {
            Button(action: validate) {
                Label(settings.tracksGlucose ? "Valider et passer au bolus" : "Valider ce repas", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } footer: {
            Text(settings.tracksGlucose
                 ? "Le plat passe dans l'écran Repas, avec ces quantités : il reste à indiquer ta glycémie et à faire le bolus pour l'enregistrer."
                 : "Le repas est enregistré avec ces quantités dans « \(moment.label) », onglet Journée.")
        }
    }

    // MARK: - Actions

    private func add(_ food: Food, quantity: Double, mode: QuantityMode) {
        let adjustable = selected.contains { $0.adjustsByDefault(food) }
        items.append(AdvisedItem(food: food, quantity: quantity, mode: mode, adjustable: adjustable))
        outcome = nil
    }

    private func adjust() {
        keyboardFocused = false
        let advice = QuantityAdvisor.advise(lines, parts: parts, goal: .closest)
        var changes: [String] = []
        for index in items.indices where index < advice.lines.count {
            let line = advice.lines[index]
            items[index].adjustable = line.adjustable
            if line.quantity != items[index].quantity {
                changes.append("\(items[index].food.name) : \(quantityText(line.food, line.quantity, line.mode)) au lieu de \(quantityText(line.food, items[index].quantity, line.mode))")
                items[index].before = items[index].quantity
                items[index].quantity = line.quantity
            }
        }
        var text = changes.isEmpty
            ? "Ton plat tient déjà dans tes parts : rien à changer."
            : "Pour rester dans les clous : \(changes.joined(separator: " ; "))."
        if let limiting = advice.limiting, parts.count > 1, !changes.isEmpty {
            text += " Ce sont \(limiting == .kcal ? "les calories" : limiting == .satFat ? "les graisses saturées" : "les \(limiting.label.lowercased())") qui limitent."
        }
        if advice.lines.contains(where: { $0.adjustable && $0.quantity == 0 }) {
            text += " Un aliment passe à 0 : il n'y a plus de place pour lui, regarde l'alternative proposée."
        }
        if !advice.fixedTooHigh.isEmpty {
            text += " Même sans les aliments réglés, le reste du plat dépasse ta part : réduis-le ou retire-le."
        }
        if advice.minimumNotReached.contains(.fiber) {
            text += " Les fibres restent sous ta part : ajoute des légumes ou un fruit."
        }
        outcome = text
    }

    private func validate() {
        keyboardFocused = false
        let kept = items.filter { $0.quantity > 0 }
        guard !kept.isEmpty else { return }
        if settings.tracksGlucose {
            // Le bolus et Loop restent gérés par l'écran Repas : rien n'est enregistré sans eux.
            navigation.sendToMeal(PendingMeal(moment: moment, lines: kept.map { .init(food: $0.food, quantity: $0.quantity, mode: $0.mode) }))
            reset()
            return
        }
        let meal = Meal(date: .now, items: kept.map(\.item), glucose: nil, bolus: 0, moment: moment)
        store.meals.append(meal)
        store.rememberQuantities(kept.map { (foodID: $0.food.id, quantity: $0.quantity, mode: $0.mode) })
        showingSaved = true
        reset()
    }

    private func reset() {
        keyboardFocused = false
        items = []
        outcome = nil
        customParts = [:]
    }
}

/// Une valeur choisie : repère du jour, part du repas, et ce que ça donne en aliments du plat.
private struct NutrientCard: View {
    @Environment(Store.self) private var store
    let nutrient: Nutrient
    let budget: MealBudget?
    let part: Double?
    let lines: [QuantityAdvisor.Line]
    @Binding var customPart: Double?
    var focus: FocusState<Bool>.Binding

    private enum Status { case good, warning, danger }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(nutrient.label, systemImage: nutrient.symbol)
                .font(.headline)
                .foregroundStyle(Theme.accent)
            if let budget, let part {
                Text("Repère du jour \(nutrient.format(budget.dailyGoal)) · déjà mangé \(nutrient.format(budget.eaten)) · ta part \(nutrient.isMinimum ? "au moins" : "au plus") \(nutrient.format(part))")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                let (status, text) = verdict(budget: budget, part: part)
                Label {
                    Text(text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: status == .good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(status == .good ? Theme.good : status == .warning ? Theme.warning : Theme.danger)
                }
                Text(budget.explanation)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Changer ma part").font(.caption)
                    Spacer()
                    TextField(budget.budget.fr(0), value: $customPart, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                        .focused(focus)
                    Text(nutrient.unit).font(.caption).foregroundStyle(.secondary)
                }
                if nutrient == .carbs { carbGoalField }
            } else if nutrient == .carbs {
                carbGoalField
                Text("Tu n'as pas encore de repère de glucides par jour. Demande-le à ton équipe médicale ou à ta diététicienne, puis note-le ici.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            } else {
                Text("Renseigne ta taille, ton poids, ton année de naissance et ton sexe dans Configuration pour calculer tes calories du jour.")
                    .font(.footnote)
            }
        }
        .padding(.vertical, 4)
    }

    private var carbGoalField: some View {
        @Bindable var store = store
        return HStack {
            Text("Glucides visés par jour").font(.caption)
            Spacer()
            TextField("0", value: $store.settings.carbGoal, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .focused(focus)
            Text("g").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Le verdict, toujours traduit en quantités d'aliments du plat.
    private func verdict(budget: MealBudget, part: Double) -> (Status, String) {
        let format = nutrient.format
        guard !lines.isEmpty else {
            if budget.remaining <= 0 && !nutrient.isMinimum {
                return (.danger, "Plus de place aujourd'hui : prends un plat qui n'en contient presque pas (voir l'alternative plus bas).")
            }
            return (.good, "Ta part : \(format(part)), \(nutrient.equivalent(part)).")
        }
        let values = lines.map { (line: $0, value: nutrient.value(of: $0.item) ?? 0) }
        let total = values.reduce(0) { $0 + $1.value }
        let main = values.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(2)
            .map { "\($0.line.food.name) (\(format($0.value)))" }
        let mainText = main.isEmpty ? "" : ", surtout \(main.joined(separator: " et "))"
        let advice = QuantityAdvisor.advise(lines, parts: [nutrient: part])
        let changed = zip(lines, advice.lines).filter { $0.0.quantity != $0.1.quantity }
        func list(_ more: Bool) -> String {
            changed.map { before, after in
                "\(after.food.name) \(more ? "jusqu'à" : "") \(quantityText(after.food, after.quantity, after.mode)) au lieu de \(quantityText(before.food, before.quantity, before.mode))"
                    .replacingOccurrences(of: "  ", with: " ")
            }.joined(separator: ", ")
        }

        if nutrient.isMinimum {
            if total >= part {
                return (.good, "Assez : ton plat apporte \(format(total)) pour \(format(part)) visés.")
            }
            if advice.nothingToAdjust.contains(nutrient) || changed.isEmpty {
                return (.warning, "Pas assez : \(format(total)) pour \(format(part)) visés. Ajoute des légumes, un fruit ou du pain complet.")
            }
            var text = "Pas assez : \(format(total)) pour \(format(part)) visés. Pour y arriver : \(list(false))."
            if advice.minimumNotReached.contains(nutrient) { text += " Ça reste un peu juste : ajoute aussi des légumes." }
            return (.warning, text)
        }
        if budget.remaining <= 0 {
            return (.danger, "\(budget.eaten - budget.dailyGoal > 0.5 ? "Quota du jour déjà dépassé" : "Quota du jour déjà atteint") : ton plat en ajouterait \(format(total))\(mainText). Mieux vaut un plat sans eux : voir l'alternative plus bas.")
        }
        if total <= part + 0.05 {
            var text = "Ça passe : ton plat apporte \(format(total)) pour \(format(part)) possibles."
            if !changed.isEmpty { text += " Tu pourrais aller \(list(true))." }
            return (.good, text)
        }
        if advice.nothingToAdjust.contains(nutrient) {
            return (.warning, "Trop : ton plat apporte \(format(total))\(mainText), pour \(format(part)) possibles. Ce sont des aliments gardés (\(Image(systemName: "lock.fill"))) : touche leur icône pour que l'app les règle.")
        }
        if advice.fixedTooHigh.contains(nutrient) {
            return (.danger, "Trop : ton plat apporte \(format(total))\(mainText), pour \(format(part)) possibles. Même sans les aliments réglés, le reste dépasse : réduis-le ou choisis l'alternative plus bas.")
        }
        return (.warning, "Trop : ton plat apporte \(format(total))\(mainText), pour \(format(part)) possibles. Pour rester dans les clous : \(list(false)).")
    }
}
