import SwiftUI

/// Modification d'un repas déjà enregistré, ou saisie d'un repas oublié : heure, moment,
/// aliments et quantités, glycémie, bolus.
struct MealEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.loopBridge) private var loop
    @State private var draft: Meal
    @State private var namingTemplate = false
    /// « Garder comme favori » : les repas types se règlent dans Préparer › Gérer.
    private let templateKind = MealTemplate.Kind.favorite
    @State private var templateName = ""
    /// Message après l'enregistrement du repas favori (aliments introuvables compris).
    @State private var templateMessage: String?
    /// Aliments introuvables au moment de refaire le repas, à signaler avant de continuer.
    @State private var reuseMissing: [String] = []
    @State private var showingPicker = false
    @State private var confirmingDelete = false
    @FocusState private var keyboardFocused: Bool
    /// Glucides au moment de l'ouverture, pour signaler un écart avec ce que Loop a reçu.
    private let originalCarbs: Double
    /// Repas oublié, pas encore dans le journal : il est ajouté à l'enregistrement.
    private let isNew: Bool
    /// Repas envoyé à Loop il y a moins de 7 jours : ce qui y suit ses corrections (`LoopMealSync`).
    private let follow: LoopMealSync.Follow

    init(meal: Meal) {
        _draft = State(initialValue: meal)
        originalCarbs = meal.carbs
        isNew = false
        follow = LoopMealSync.follow(mealID: meal.id, links: LoopMealLog.links.byMeal, now: .now)
    }

    /// Nouveau repas à cette date ; son moment suit l'heure tant qu'il n'est pas choisi.
    init(forgottenAt date: Date) {
        _draft = State(initialValue: Meal(date: date, items: [], glucose: nil, bolus: 0, moment: nil))
        originalCarbs = 0
        isNew = true
        follow = LoopMealSync.Follow()
    }

    var body: some View {
        let settings = store.settings
        NavigationStack {
            Form {
                Section {
                    DatePicker("Jour et heure", selection: $draft.date, in: ...Date.now)
                    Picker("Moment", selection: Binding(
                        get: { draft.resolvedMoment },
                        set: { draft.moment = $0 }
                    )) {
                        ForEach(MealMoment.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    if isNew {
                        Text("Choisis le jour et l'heure où tu as mangé : le moment (déjeuner, goûter…) suit l'heure, tu peux aussi le choisir.")
                    }
                }

                Section {
                    ForEach($draft.items) { $item in
                        ItemQuantityRow(item: $item, focused: $keyboardFocused)
                    }
                    .onDelete { draft.items.remove(atOffsets: $0) }

                    Button {
                        showingPicker = true
                    } label: {
                        Label("Ajouter un aliment", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Aliments")
                } footer: {
                    Text("Change une quantité : glucides, protéines et sel suivent. Glisse vers la gauche pour retirer un aliment.")
                }

                Section("Totaux") {
                    LabeledContent("Glucides", value: "\(draft.carbs.fr()) g")
                    LabeledContent("Protéines", value: "\(draft.protein.fr()) g")
                    LabeledContent("Lipides", value: draft.fat.map { "\($0.fr()) g" } ?? "inconnus")
                    LabeledContent("Sel", value: "\(draft.salt.fr(2)) g")
                    LabeledContent {
                        Text(draft.kcalText)
                    } label: {
                        IconTitle(title: "Calories", icon: .eaten)
                    }
                }

                if settings.tracksGlucose {
                Section {
                    HStack {
                        Text("Glycémie")
                        Spacer()
                        TextField("—", value: $draft.glucose, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .focused($keyboardFocused)
                        Text(settings.glucoseUnit.label).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Bolus injecté")
                        Spacer()
                        TextField("0", value: $draft.bolus, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .focused($keyboardFocused)
                        Text("U").foregroundStyle(.secondary)
                    }
                } footer: {
                    if isNew {
                        Text("Les glucides ne sont pas envoyés à Loop et aucun bolus n'est fait : le repas est seulement ajouté au journal. S'il date de moins de 6 h, ajoute aussi ses glucides dans Loop.")
                    } else if let notice = LoopMealSync.editNotice(follow, mealCarbs: draft.carbs) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(notice)
                            // Bolus maximal de Loop, ou celui de la Configuration (recopié depuis Loop) dans Gluciprote seule.
                            if follow.dose, let overMax = LoopMealSync.doseOverMaxNotice(
                                units: draft.bolus, maxDose: LoopMealSync.maxDose(loop: loop?.therapy().maxBolus ?? settings.maxBolus)) {
                                Text(overMax).foregroundStyle(.orange)
                            }
                        }
                    } else if abs(draft.carbs - originalCarbs) >= 1 {
                        Text("Les glucides passent de \(originalCarbs.fr()) g à \(draft.carbs.fr()) g. Loop garde la valeur qu'il a reçue : corrige-la aussi dans l'onglet Loop (Glucides actifs), sinon son calcul d'insuline sera faussé.")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Modifier ici ne refait aucun bolus et ne change pas ce que Loop a enregistré.")
                    }
                }
                }

                if !isNew && !draft.items.isEmpty {
                    Section {
                        Button {
                            reuseMissing = draft.items.filter { store.line(for: $0) == nil }.map(\.foodName)
                            if reuseMissing.isEmpty { reuse() }
                        } label: {
                            Label("Refaire ce repas maintenant", systemImage: "arrow.uturn.forward")
                        }
                        Button {
                            templateName = "\(draft.resolvedMoment.label) du \(draft.date.formatted(.dateTime.day().month(.wide)))"
                            namingTemplate = true
                        } label: {
                            Label("Garder comme favori", systemImage: "star")
                        }
                    } header: {
                        Text("Réutiliser")
                    } footer: {
                        Text("Refaire : les aliments et quantités partent dans l'écran Repas pour aujourd'hui ; tu peux y changer les quantités, ajouter ou retirer des aliments avant de valider. Favori : un repas qui revient souvent, rangé dans l'onglet Préparer pour le resservir.")
                    }
                }

                if !isNew {
                    Section {
                        Button("Supprimer ce repas", role: .destructive) {
                            confirmingDelete = true
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Repas oublié" : "Modifier le repas")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save)
                        .bold()
                        .disabled(draft.items.isEmpty && draft.bolus <= 0)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .sheet(isPresented: $showingPicker) {
                FoodPicker { food, quantity, mode in
                    draft.items.append(food.item(quantity: quantity, mode: mode))
                }
            }
            .alert("Aliments introuvables", isPresented: Binding(
                get: { !reuseMissing.isEmpty },
                set: { if !$0 { reuseMissing = [] } }
            )) {
                Button("Annuler", role: .cancel) {}
                Button("Continuer sans eux", action: reuse)
            } message: {
                Text("Pas retrouvés dans tes aliments (supprimés ou renommés) : \(reuseMissing.joined(separator: ", ")). Tu pourras les rajouter dans l'écran Repas.")
            }
            .alert(templateKind == .favorite ? "Repas favori" : "Repas type", isPresented: $namingTemplate) {
                TextField("Nom", text: $templateName)
                Button("Annuler", role: .cancel) {}
                Button("Enregistrer", action: saveTemplate)
            } message: {
                Text("Donne-lui un nom pour le retrouver.")
            }
            .alert(templateKind == .favorite ? "Repas favori enregistré" : "Repas type enregistré", isPresented: Binding(
                get: { templateMessage != nil },
                set: { if !$0 { templateMessage = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(templateMessage ?? "")
            }
            .confirmationDialog(savedBolus > 0 ? "Supprimer ce repas ? \(UnmatchedInsulin.injectionQuestion(for: savedMeal.map { [$0] } ?? []))"
                                               : "Supprimer ce repas ?",
                                isPresented: $confirmingDelete, titleVisibility: .visible) {
                if savedBolus > 0 {
                    Button("Supprimer, bolus injecté", role: .destructive) { delete(injected: true) }
                    Button("Supprimer, bolus pas injecté", role: .destructive) { delete(injected: false) }
                } else {
                    Button("Supprimer", role: .destructive) { delete(injected: true) }
                }
            } message: {
                Text(savedBolus > 0
                     ? UnmatchedInsulin.injectionHelp
                     : UnmatchedInsulin.deletionNotice(for: savedMeal ?? draft, follow: follow,
                                                       insulinDuration: store.settings.longestInsulinActiveDuration))
            }
        }
    }

    /// Le repas tel qu'enregistré (le brouillon a pu changer son bolus).
    private var savedMeal: Meal? { store.meals.first { $0.id == draft.id } }
    private var savedBolus: Double { savedMeal?.bolus ?? 0 }

    /// Marqué supprimé : ses glucides partent de Loop (`LoopMealSync`) ; son insuline aussi si `injected` est faux.
    private func delete(injected: Bool) {
        LoopMealLog.markDeleted(store.meals.filter { $0.id == draft.id },
                                remaining: store.meals.filter { $0.id != draft.id },
                                insulinDuration: store.settings.longestInsulinActiveDuration, injected: injected)
        store.meals.removeAll { $0.id == draft.id }
        dismiss()
    }

    /// Envoie les aliments du repas vers l'écran Repas, pour un repas d'aujourd'hui.
    private func reuse() {
        let lines = draft.items.compactMap(store.line(for:))
        navigation.sendToMeal(PendingMeal(moment: .suggested(for: .now), lines: lines))
        dismiss()
    }

    private func saveTemplate() {
        let name = templateName.trimmingCharacters(in: .whitespaces)
        let result = store.template(from: draft, name: name.isEmpty ? draft.resolvedMoment.label : name, kind: templateKind)
        store.templates.append(result.template)
        var message = "Retrouve « \(result.template.name) » dans l'onglet Préparer."
        if !result.missing.isEmpty {
            message += " Pas retrouvés dans tes aliments (supprimés ou renommés), donc pas repris : \(result.missing.joined(separator: ", "))."
        }
        templateMessage = message
    }

    private func save() {
        if isNew {
            store.meals.append(draft)
            store.meals.sort { $0.date < $1.date }
        } else if let index = store.meals.firstIndex(where: { $0.id == draft.id }) {
            store.meals[index] = draft
            store.meals.sort { $0.date < $1.date }
        }
        dismiss()
    }
}

/// Un aliment du repas avec sa quantité modifiable.
private struct ItemQuantityRow: View {
    @Binding var item: MealItem
    var focused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.foodName)
                Spacer()
                // Boisson au poids : saisie en cl, enregistrée en grammes (1 cl = 10 g).
                let centilitres = item.drink == true && item.unit == "g"
                TextField("0", value: Binding(
                    get: { centilitres ? item.quantity / 10 : item.quantity },
                    set: { item = item.scaled(to: centilitres ? $0 * 10 : $0) }
                ), format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .focused(focused)
                Text(centilitres ? "cl" : item.unit == "g" ? item.unit : item.unit.pluralized(for: item.quantity))
                    .foregroundStyle(.secondary)
            }
            Text("\(item.carbs.fr()) g glucides · \(item.protein.fr()) g protéines")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

extension MealItem {
    /// Même aliment avec une autre quantité : les valeurs nutritionnelles sont proportionnelles.
    func scaled(to newQuantity: Double) -> MealItem {
        // Une quantité nulle ferait perdre les valeurs pour 1 unité : on la refuse.
        guard quantity > 0, newQuantity > 0 else { return self }
        let factor = newQuantity / quantity
        var item = self
        item.quantity = newQuantity
        item.grams *= factor
        item.carbs *= factor
        item.protein *= factor
        item.salt *= factor
        item.kcal = item.kcal.map { $0 * factor }
        item.fat = item.fat.map { $0 * factor }
        item.satFat = item.satFat.map { $0 * factor }
        item.fiber = item.fiber.map { $0 * factor }
        item.alcohol = item.alcohol.map { $0 * factor }
        item.portions *= factor
        return item
    }
}
