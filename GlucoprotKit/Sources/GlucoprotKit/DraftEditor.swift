import SwiftUI

/// Insuline active et heure du calcul, relues chaque minute, à chaque nouvelle mesure et au retour dans l'app :
/// le bolus prévisionnel d'un brouillon suit la glycémie du moment.
private struct LiveBolusInputs: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @Environment(\.scenePhase) private var scenePhase
    @Binding var insulinOnBoard: Double?
    @Binding var now: Date

    func body(content: Content) -> some View {
        content
            .task {
                while !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .onChange(of: store.glucoseReadings.last?.date) { Task { await refresh() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await refresh() } }
            }
    }

    private func refresh() async {
        insulinOnBoard = await ActiveInsulin.current(store: store, loop: loop)
        now = .now
    }
}

extension View {
    func liveBolusInputs(insulinOnBoard: Binding<Double?>, now: Binding<Date>) -> some View {
        modifier(LiveBolusInputs(insulinOnBoard: insulinOnBoard, now: now))
    }
}

extension Date {
    /// « 11 h 12 ».
    var hourMinuteText: String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: self)
        return String(format: "%d h %02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

extension BolusPreview {
    /// Résumé d'une ligne : « ≈ 6,5 U · glycémie de 11 h 12 », ou la raison de l'absence de chiffre.
    func summary(settings: Settings) -> String {
        switch self {
        case .noRecentGlucose:
            return "Pas de glycémie récente : bolus non calculé"
        case let .result(result, glucose, date):
            if result.isLowGlucose { return "Glycémie basse (\(settings.formatGlucose(glucose))) : pas de bolus" }
            if result.isWithheld { return "Sous ton seuil de sécurité : pas de bolus" }
            return "≈ \(result.total.fr(settings.bolusDigits)) U · glycémie de \(date.hourMinuteText)"
        }
    }
}

/// Bolus prévisionnel d'un brouillon : même calcul que l'écran Repas, avec la glycémie actuelle.
struct DraftBolusSection: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    let carbs: Double
    let insulinOnBoard: Double
    let now: Date

    var body: some View {
        let settings = store.settings
        let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading, now: now)
        let preview = BolusPreview.make(carbs: carbs, reading: reading, settings: settings,
                                        insulinOnBoard: insulinOnBoard, meals: store.insulinMeals, now: now)
        Section {
            switch preview {
            case .noRecentGlucose:
                Label("Pas de glycémie récente : bolus non calculé. Il le sera dès la prochaine mesure du capteur.", systemImage: "drop.triangle")
                    .foregroundStyle(.secondary)
            case let .result(result, glucose, date):
                VStack(alignment: .leading, spacing: 4) {
                    OverlineText("Bolus prévu")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(result.isWithheld ? "0" : "≈ \(result.total.fr(settings.bolusDigits))")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .foregroundStyle(result.isWithheld ? Theme.danger : Color.primary)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text("U")
                            .font(.title3.bold())
                            .foregroundStyle(Theme.muted)
                    }
                    Text("Glycémie de \(date.hourMinuteText) : \(settings.formatGlucose(glucose))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                if result.isLowGlucose {
                    Label("Glycémie basse : pas de bolus. Resucre-toi d'abord.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                } else if result.isBelowSuspendThreshold {
                    Label("Glycémie sous ton seuil de sécurité : pas de bolus pour l'instant.", systemImage: "hand.raised.fill")
                        .foregroundStyle(Theme.danger)
                } else {
                    LabeledContent("Bolus repas (\(carbs.fr()) g ÷ \(settings.carbRatioText(at: now)))", value: "\(result.mealBolus.fr(2)) U")
                    LabeledContent("Correction", value: "\(result.correction >= 0 ? "+" : "")\(result.correction.fr(2)) U")
                    LabeledContent("Insuline active", value: "−\(result.deductedInsulin.fr(2)) U")
                    if let timing = timing(glucose: glucose, bolus: result.total) {
                        BolusTimingView(timing: timing, settings: settings, hero: false)
                    }
                }
            }
        } header: {
            Text("Bolus")
        } footer: {
            Text("Prévision : le bolus sera recalculé à la validation.")
        }
    }

    private func timing(glucose: Double, bolus: Double) -> BolusTiming? {
        let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: store.settings)
        return BolusTiming.make(glucose: glucose, trend: forecast?.trend, unexplained: forecast?.unexplainedTrend ?? 0,
                                meals: store.insulinMeals, carbs: carbs, bolus: bolus, settings: store.settings)
    }
}

/// Liste d'aliments modifiable (brouillon, case d'un modèle) : quantité, unité, suppression.
struct EntryRows: View {
    @Environment(Store.self) private var store
    @Binding var entries: [MealTemplate.Entry]

    var body: some View {
        // Par position : l'identité ne change pas pendant la saisie d'une quantité (le clavier reste ouvert).
        ForEach(entries.indices, id: \.self) { index in
            let entry = entries[index]
            if let food = store.foods.first(where: { $0.id == entry.foodID }) {
                let item = food.item(quantity: entry.quantity, mode: entry.mode)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(food.name)
                            .font(.headline)
                        if food.plausibilityIssue != nil {
                            DoubtfulBadge()
                        }
                        Spacer()
                        TextField("0", value: quantity(at: index).displayed(for: food, mode: entry.mode), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                        ModeMenu(food: food, quantity: quantity(at: index), mode: mode(at: index))
                    }
                    MacroPills(carbs: item.carbs, protein: item.protein, kcal: item.kcal, note: nil)
                }
                .padding(.vertical, 2)
            }
        }
        .onDelete { entries.remove(atOffsets: $0) }
    }

    /// Gardés contre une ligne supprimée pendant que la vue se redessine.
    private func quantity(at index: Int) -> Binding<Double> {
        Binding(get: { entries.indices.contains(index) ? entries[index].quantity : 0 },
                set: { if entries.indices.contains(index) { entries[index].quantity = $0 } })
    }

    private func mode(at index: Int) -> Binding<QuantityMode> {
        Binding(get: { entries.indices.contains(index) ? entries[index].mode : .grams },
                set: { if entries.indices.contains(index) { entries[index].mode = $0 } })
    }
}

/// Éditeur d'un brouillon de l'onglet Préparer. Les modifications sont gardées en quittant l'écran
/// (ou l'app) : pas d'écriture du fichier à chaque chiffre tapé.
struct DraftEditor: View {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let draftID: UUID
    @State private var draft: MealDraft?
    @State private var insulinOnBoard: Double?
    @State private var now = Date.now
    @State private var showingPicker = false
    @State private var namingFavorite = false
    @State private var favoriteName = ""
    @State private var favoriteSaved = false
    /// Brouillon effacé, validé ou expiré : l'écran se ferme sans plus rien enregistrer. `draft` n'est jamais remis
    /// à nil : les champs du formulaire, liés à `Binding($draft)`, feraient planter l'app.
    @State private var closed = false

    var body: some View {
        Group {
            if let binding = Binding($draft) {
                form(binding)
            } else {
                ContentUnavailableView("Brouillon introuvable", systemImage: "list.bullet.clipboard",
                                       description: Text("Il a été validé ou effacé."))
            }
        }
        .navigationTitle(draft?.title ?? "Brouillon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if draft == nil { draft = store.drafts.first { $0.id == draftID } } }
        .onDisappear(perform: persist)
        .onChange(of: scenePhase) { _, phase in if phase != .active { persist() } }
        // Validé et enregistré, effacé ou expiré (ici ou dans l'autre app) : l'écran se ferme,
        // pour ne jamais pouvoir valider deux fois le même repas.
        .onChange(of: store.drafts) {
            if draft != nil && !closed && !store.isLiveDraft(draftID) {
                closed = true
                dismiss()
            }
        }
    }

    private func form(_ draft: Binding<MealDraft>) -> some View {
        let carbs = store.carbs(of: draft.wrappedValue.entries)
        return Form {
            Section {
                Picker("Pour", selection: Binding(
                    get: { draft.wrappedValue.isFor(.now) ? 0 : 1 },
                    set: { offset in
                        let today = MealDraft.today(now: .now)
                        draft.wrappedValue.day = Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
                    })) {
                    Text("Aujourd'hui").tag(0)
                    Text("Demain").tag(1)
                }
                .pickerStyle(.segmented)
                Picker("Moment", selection: draft.moment) {
                    ForEach(MealMoment.allCases) { Text($0.title).tag($0) }
                }
                TextField("Nom (facultatif)", text: Binding(get: { draft.wrappedValue.name ?? "" },
                                                            set: { draft.wrappedValue.name = $0.isEmpty ? nil : $0 }))
            }

            Section {
                EntryRows(entries: draft.entries)
                Button {
                    showingPicker = true
                } label: {
                    Label("Ajouter un aliment", systemImage: "plus")
                }
                .buttonStyle(SoftButtonStyle())
                .padding(.vertical, 4)
            } header: {
                Text("Aliments")
            } footer: {
                if !draft.wrappedValue.entries.isEmpty {
                    let items = store.resolve(draft.wrappedValue.entries).map { $0.food.item(quantity: $0.entry.quantity, mode: $0.entry.mode) }
                    Text("Total : \(carbs.fr()) g glucides · \(items.reduce(0) { $0 + $1.protein }.fr()) g protéines · \(items.reduce(0) { $0 + ($1.kcal ?? 0) }.fr(0)) kcal")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                }
            }

            if store.settings.tracksGlucose && !draft.wrappedValue.entries.isEmpty {
                if let insulinOnBoard {
                    DraftBolusSection(carbs: carbs, insulinOnBoard: insulinOnBoard, now: now)
                } else {
                    Section("Bolus") {
                        Label("Lecture de l'insuline active…", systemImage: "hourglass")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button {
                    validate(draft.wrappedValue)
                } label: {
                    Label("Valider maintenant", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                .disabled(draft.wrappedValue.entries.isEmpty)
                Button {
                    favoriteName = draft.wrappedValue.title
                    namingFavorite = true
                } label: {
                    Label("Garder comme repas favori", systemImage: "star")
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(draft.wrappedValue.entries.isEmpty)
                Button("Supprimer le brouillon", role: .destructive) {
                    closed = true
                    store.deleteDraft(draftID)
                    dismiss()
                }
                .frame(maxWidth: .infinity)
            } footer: {
                Text("« Valider » ouvre l'écran Repas avec ces aliments : la glycémie et le bolus y sont recalculés, puis tu fais le bolus comme d'habitude.")
            }
            .listRowBackground(Color.clear)
        }
        .themedList()
        .liveBolusInputs(insulinOnBoard: $insulinOnBoard, now: $now)
        .sheet(isPresented: $showingPicker) {
            FoodPicker { food, quantity, mode in
                draft.wrappedValue.entries.append(MealTemplate.Entry(foodID: food.id, quantity: quantity, mode: mode))
            }
        }
        .alert("Repas favori", isPresented: $namingFavorite) {
            TextField("Nom", text: $favoriteName)
            Button("Annuler", role: .cancel) {}
            Button("Enregistrer") {
                let name = favoriteName.trimmingCharacters(in: .whitespaces)
                store.templates.append(MealTemplate(name: name.isEmpty ? draft.wrappedValue.title : name,
                                                    moment: draft.wrappedValue.moment, entries: draft.wrappedValue.entries))
                favoriteSaved = true
            }
        } message: {
            Text("Il restera dans l'onglet Préparer, prêt à resservir.")
        }
        .alert("Repas favori enregistré", isPresented: $favoriteSaved) {
            Button("OK") {}
        }
    }

    /// Enregistre le brouillon modifié, s'il existe encore (pas validé ni effacé entre-temps).
    private func persist() {
        guard !closed, let draft, let index = store.drafts.firstIndex(where: { $0.id == draft.id }),
              store.drafts[index] != draft else { return }
        store.drafts[index] = draft
    }

    private func validate(_ draft: MealDraft) {
        persist()
        navigation.sendToMeal(store.pendingMeal(for: draft))
        dismiss()
    }
}

extension Store {
    /// Repas à finir dans l'écran Repas, à partir d'un brouillon (aliments supprimés sautés).
    func pendingMeal(for draft: MealDraft) -> PendingMeal {
        PendingMeal(moment: draft.moment,
                    lines: resolve(draft.entries).map { PendingMeal.Line(food: $0.food, quantity: $0.entry.quantity, mode: $0.entry.mode) },
                    draftID: draft.id)
    }
}
