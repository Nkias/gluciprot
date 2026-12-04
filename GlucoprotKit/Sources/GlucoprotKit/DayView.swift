import Charts
import SwiftUI

/// Journal du jour : protéines, repères de la diététicienne et repas enregistrés.
struct DayView: View {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @State private var editingMeal: Meal?
    @State private var analyzingMeal: Meal?
    /// Jours précédents ouverts ; vidé pour revenir à aujourd'hui quand l'écran Repas le demande.
    @State private var path: [Date] = []
    @State private var addingForgotten = false
    /// Instant de référence d'« aujourd'hui », relu au changement de jour et au retour au premier plan :
    /// dans Loop, l'écran n'est jamais recréé et ne se redessine pas tant qu'aucun repas ne change.
    @State private var now = Date.now

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                List {
                    UnmatchedInsulinBanner()
                    AlcoholBanner()
                    PenBasalBanner()
                    DaySummary(day: now, editingMeal: $editingMeal, analyzingMeal: $analyzingMeal)

                    Section {
                        Button {
                            addingForgotten = true
                        } label: {
                            Label("Ajouter un repas oublié", systemImage: "plus.circle")
                        }
                    } footer: {
                        Text("Un repas ou une collation pas enregistré hier ou un autre jour : choisis le jour et l'heure, puis ajoute les aliments.")
                    }

                    // Les 6 derniers jours seulement : les plus anciens sont archivés dans le menu ☰ › Historique des repas.
                    let recentDays = store.recentPastDays(now: now)
                    Section {
                        if recentDays.isEmpty {
                            Text("Aucun repas enregistré ces \(Store.recentDayCount) derniers jours.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(recentDays, id: \.self) { day in
                            NavigationLink(value: day) {
                                PastDayRow(day: day, totals: DayTotals(meals: store.meals(on: day)), goal: store.settings.proteinGoal)
                            }
                        }
                    } header: {
                        Text("\(Store.recentDayCount) derniers jours")
                    } footer: {
                        if !store.archivedDays.isEmpty {
                            Text("Les repas plus anciens sont gardés dans le menu ☰ › Historique des repas, d'où tu peux tout exporter.")
                        }
                    }
                }
                .themedList()
                // Minuit passé, heure du téléphone changée ou retour dans l'app : « aujourd'hui » est recalculé
                // (repas du jour et liste des jours précédents).
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in now = .now }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = .now }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in now = .now }
                .navigationTitle("Aujourd'hui")
                .menuButton()
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            addingForgotten = true
                        } label: {
                            Label("Ajouter un repas oublié", systemImage: "plus.circle")
                        }
                    }
                }
                .sheet(isPresented: $addingForgotten) {
                    // Le plus souvent, l'oubli date de la veille : même heure, hier.
                    MealEditor(forgottenAt: Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now)
                }
                .navigationDestination(for: Date.self) { PastDayView(day: $0) }
                .sheet(item: $editingMeal) { meal in
                    MealEditor(meal: meal)
                }
                .sheet(item: $analyzingMeal) { meal in
                    MealAnalysisView(meal: meal)
                }
                // Lancé aussi à l'apparition : le premier passage sur Journée peut venir de l'écran Repas.
                .task(id: navigation.focusedMeal) {
                    guard let id = navigation.focusedMeal else { return }
                    path = []
                    // Laisse la liste se mettre en place avant de défiler.
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation { proxy.scrollTo(id, anchor: .top) }
                    navigation.focusedMeal = nil
                }
            }
        }
    }
}

/// Détail d'un jour précédent, avec ses repas modifiables. Aussi ouvert depuis l'archive (`MealHistoryView`).
struct PastDayView: View {
    let day: Date
    @State private var editingMeal: Meal?
    @State private var analyzingMeal: Meal?
    @State private var addingForgotten = false

    var body: some View {
        List {
            DaySummary(day: day, editingMeal: $editingMeal, analyzingMeal: $analyzingMeal)
            Section {
                Button {
                    addingForgotten = true
                } label: {
                    Label("Ajouter un repas oublié ce jour-là", systemImage: "plus.circle")
                }
            }
        }
            .themedList()
            .sheet(isPresented: $addingForgotten) {
                // Ce jour-là, à midi : l'heure et le moment se changent dans l'éditeur.
                MealEditor(forgottenAt: Calendar.current.date(bySettingHour: 12, minute: 30, second: 0, of: day) ?? day)
            }
            .navigationTitle(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editingMeal) { meal in
                MealEditor(meal: meal)
            }
            .sheet(item: $analyzingMeal) { meal in
                MealAnalysisView(meal: meal)
            }
    }
}

/// Niveau d'un repère quotidien.
private enum Level {
    case low, ok, over

    var color: Color {
        switch self {
        case .low: Theme.neutral
        case .ok: Theme.good
        case .over: Theme.warning
        }
    }

    var background: Color {
        switch self {
        case .low: Theme.neutralSoft
        case .ok: Theme.goodSoft
        case .over: Theme.warningSoft
        }
    }

    var symbol: String {
        switch self {
        case .low: "circle.dashed"
        case .ok: "checkmark.circle.fill"
        case .over: "exclamationmark.triangle.fill"
        }
    }

    /// Repère maximal : au-delà de `max` (avec 10 % de marge), c'est trop.
    static func ceiling(_ value: Double, max: Double) -> Level {
        if value > max * 1.1 { return .over }
        return value > 0 ? .ok : .low
    }

    /// Repère avec un minimum et un maximum.
    static func range(_ value: Double, min: Double, max: Double) -> Level {
        if value > max * 1.1 { return .over }
        return value >= min * 0.9 ? .ok : .low
    }
}

/// Totaux, repères et repas d'une journée.
private struct DaySummary: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let day: Date
    /// Repas ouvert dans l'éditeur. La feuille est portée par la liste parente : posée ici,
    /// sur le ForEach des moments, elle serait dupliquée par section et ne s'ouvrirait plus.
    @Binding var editingMeal: Meal?
    @Binding var analyzingMeal: Meal?
    @State private var showingCholesterol = false
    /// Suppression d'un repas avec bolus : ce qui reste de son insuline est dit après coup.
    @State private var deletionNotice: String?
    /// Repas avec bolus en attente de suppression : on demande d'abord si le bolus a été injecté.
    @State private var pendingDeletion: [Meal] = []
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var dayHealth = DayHealth()
    /// Bolus faits dans Loop ce jour-là sans repas de Gluciprote (`CorrectionBoluses`).
    @State private var loopOnlyBoluses: [InsulinDelivery] = []
    /// Bolus faits à part, rattachés à un repas enregistré à 0 U (35 min), par repas.
    @State private var attachedBoluses: [UUID: [InsulinDelivery]] = [:]
    /// Bolus de correction faits dans Loop : ajoutés à l'insuline du jour (les repas n'en comptent que leur bolus).
    private var correctionUnits: Double { CorrectionBoluses.totalUnits(loopOnlyBoluses) }

    var body: some View {
        let meals = store.meals(on: day)
        let totals = DayTotals(meals: meals)
        let settings = store.settings
        let status = ProteinStatus(protein: totals.protein, goal: settings.proteinGoal)

        Section {
            HStack(alignment: .top, spacing: 10) {
                GoalCard(
                    title: "Protéines",
                    value: "\(totals.protein.fr(0)) g",
                    goal: settings.proteinGoal > 0 ? "sur \(settings.proteinGoal.fr(0)) g" : nil,
                    progress: settings.proteinGoal > 0 ? totals.protein / settings.proteinGoal : nil,
                    message: status.message,
                    foreground: Theme.protein,
                    background: Theme.proteinSoft,
                    over: status.isAboveGoal
                )
                CaloriesCard(totals: totals, needs: settings.energyNeeds)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            if totals.hasUnknownKcal {
                Text("Certains aliments n'ont pas de calories connues : ajoute-les dans l'onglet Aliments, le total sera recalculé.")
            }
        }
        // Activité relue ici, sur la première section, toujours affichée : posée sur une section vide,
        // la tâche ne partirait jamais (une ligne sans contenu n'a pas de cycle de vie dans une liste).
        // Relus au changement de jour, d'option, au retour dans l'app et quand l'autorisation vient d'être demandée.
        .task(id: DayHealth.Key(day: Calendar.current.startOfDay(for: day), enabled: settings.readEnabled,
                                active: scenePhase == .active, requests: health?.accessRequests ?? 0)) {
            // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
            guard UIApplication.shared.applicationState != .background else { return }
            await dayHealth.load(day: day, enabled: store.settings.readEnabled)
        }
        // Bolus de Loop du jour, relus quand un repas change et au retour dans l'app (même section, même raison).
        .task(id: LoopBolusKey(day: Calendar.current.startOfDay(for: day), meals: meals.map { [$0.date, $0.bolus] as [AnyHashable] },
                               active: scenePhase == .active)) {
            guard let loop, settings.tracksGlucose else {
                loopOnlyBoluses = []
                attachedBoluses = [:]
                return
            }
            // Première fois que Gluciprote pilote la vraie pompe : date notée pour le rapport (avant / après).
            if let since = Settings.pumpSince(current: store.settings.gluciprotePumpSince, pilotsRealPump: loop.pilotsRealPump, now: .now) {
                store.settings.gluciprotePumpSince = since
            }
            let start = Calendar.current.startOfDay(for: day)
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
            let deliveries = await loop.insulinDeliveries(start: start, end: end)
            let links = LoopMealLog.links.byMeal
            let attached = CorrectionBoluses.attached(deliveries: deliveries, meals: store.meals, links: links)
            let attachedIDs = Set(attached.values.flatMap { $0 }.map(\.id))
            attachedBoluses = attached
            loopOnlyBoluses = CorrectionBoluses.unmatched(deliveries: deliveries, meals: store.meals, links: links)
                .filter { $0.start >= start && $0.start < end && !attachedIDs.contains($0.id) }
        }

        if settings.tracksCholesterol {
            Section {
                Button {
                    showingCholesterol = true
                } label: {
                    CholesterolCard(totals: totals, settings: settings)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .sheet(isPresented: $showingCholesterol) {
                NavigationStack {
                    List { CholesterolPage() }
                        .themedList()
                        .navigationTitle("Cholestérol")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("OK") { showingCholesterol = false }
                            }
                        }
                }
                }
            }
        }

        let guides: [Guide] = [
            Guide(
                title: "Viande, poisson, œufs",
                value: "\(totals.meatGrams.fr(0)) / \(settings.meatGoal.fr(0)) g",
                level: .ceiling(totals.meatGrams, max: settings.meatGoal)
            ),
            Guide(
                title: "Produits laitiers",
                value: "\(totals.dairyPortions.fr()) / \(settings.dairyMin.fr(0))–\(settings.dairyMax.fr(0))",
                level: .range(totals.dairyPortions, min: settings.dairyMin, max: settings.dairyMax)
            ),
            Guide(
                title: "dont fromage",
                value: "\(totals.cheesePortions.fr()) / \(settings.cheeseMax.fr(0)) max",
                level: .ceiling(totals.cheesePortions, max: settings.cheeseMax)
            ),
            Guide(
                title: "Fruits",
                value: "\(totals.fruitPortions.fr()) / \(settings.fruitMax.fr(0))",
                level: .ceiling(totals.fruitPortions, max: settings.fruitMax)
            ),
            Guide(
                title: "Légumes ou pommes de terre",
                value: "\(totals.vegetablePortions.fr()) / \(settings.vegetableMax.fr(0))",
                level: .ceiling(totals.vegetablePortions, max: settings.vegetableMax)
            ),
            Guide(
                title: "Sel des aliments",
                value: "\(totals.salt.fr(1)) / \(settings.saltMax.fr(0)) g",
                level: totals.salt > settings.saltMax ? .over : (totals.salt > 0 ? .ok : .low)
            ),
        ]
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(guides) { GuideTile(guide: $0) }
            }
            .padding(.vertical, 8)
            HStack(alignment: .top) {
                Image(systemName: totals.potassiumFoods.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(totals.potassiumFoods.isEmpty ? Theme.good : Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aliments très riches en potassium")
                        .font(.subheadline.bold())
                    Text(totals.potassiumFoods.isEmpty ? "Aucun aujourd'hui" : totals.potassiumFoods.joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Repères de la diététicienne")
        } footer: {
            Text("Portions comptées d'après les fiches (1 fruit = 20 g de glucides, 1 laitage, 30 g de fromage…). Le sel ne compte pas celui ajouté en cuisine ou à table : ajoute l'aliment « Sel (sachet individuel) » si besoin.")
        }

        if !settings.tracksGlucose {
            Section("Totaux") {
                LabeledContent("Glucides", value: "\(totals.carbs.fr()) g")
                LabeledContent("Repas", value: "\(meals.count)")
            }
        } else {
        Section {
            Group {
                let penUnits = store.penBasalUnits(on: day)
                if !settings.basalProfile.isEmpty || penUnits > 0, let interval = Calendar.current.dateInterval(of: .day, for: day) {
                    // Basale estimée du profil, plus celle injectée au stylo.
                    let basal = (settings.basalProfile.isEmpty ? 0 : store.basalDeliveries(in: interval).reduce(0) { $0 + $1.units }) + penUnits
                    let bolus = totals.insulin + correctionUnits
                    VStack(alignment: .leading, spacing: 2) {
                        OverlineText("Insuline totale")
                        Text("\((bolus + basal).fr(1)) U")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                    }
                    .padding(.vertical, 4)
                    LabeledContent("Bolus", value: "\(bolus.fr(settings.bolusDigits)) U")
                    LabeledContent("Basale", value: "\(basal.fr(1)) U")
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        OverlineText("Insuline des bolus")
                        Text("\((totals.insulin + correctionUnits).fr(settings.bolusDigits)) U")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                    }
                    .padding(.vertical, 4)
                }
                LabeledContent("Glucides", value: "\(totals.carbs.fr()) g")
                LabeledContent("Repas", value: "\(meals.count)")
            }
            .heroRows()
        } header: {
            Text("Totaux")
        } footer: {
            if !settings.basalProfile.isEmpty {
                Text(Calendar.current.isDateInToday(day)
                     ? "Basale estimée jusqu'à maintenant, d'après ton profil et tes saisies."
                     : "Basale estimée d'après ton profil et tes saisies.")
            }
        }
        // Posée sur une seule section : sur le ForEach des moments, elle serait dupliquée.
        .alert("Repas supprimé", isPresented: Binding(get: { deletionNotice != nil }, set: { if !$0 { deletionNotice = nil } })) {
            Button("OK") {}
        } message: {
            Text(deletionNotice ?? "")
        }
        .confirmationDialog(UnmatchedInsulin.injectionQuestion(for: pendingDeletion),
                            isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } }),
                            titleVisibility: .visible) {
            Button("Oui, injecté") { delete(pendingDeletion, injected: true) }
            Button("Non, pas injecté", role: .destructive) { delete(pendingDeletion, injected: false) }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(UnmatchedInsulin.injectionHelp)
        }

        // Avec pompe, Loop lit la basale délivrée : on n'y saisit plus rien, on l'envoie.
        if loop?.isPumpConfigured == true {
            if Calendar.current.isDateInToday(day) { PumpTempBasalSection() }
        } else {
            BasalDaySection(day: day)
        }
        PenBasalDaySection(day: day)
        }

        ActivityDaySection(activity: dayHealth.activity)

        if meals.isEmpty && loopOnlyBoluses.isEmpty {
            Section("Repas") {
                Text("Aucun repas enregistré.")
                    .foregroundStyle(.secondary)
            }
        }

        // Mesures du jour, filtrées une fois : chaque repas y lit sa glycémie avant et 2 h après.
        let dayReadings = MealGlucose.readings(around: day, in: store.glucoseReadings)
        ForEach(MealMoment.allCases) { moment in
            let momentMeals = meals.filter { $0.resolvedMoment == moment }
            if !momentMeals.isEmpty {
                let momentTotals = DayTotals(meals: momentMeals)
                Section {
                    ForEach(momentMeals) { meal in
                        // Deux boutons sans bordure : chacun réagit seul dans la ligne.
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                editingMeal = meal
                            } label: {
                                MealRow(meal: meal, readings: dayReadings, attached: attachedBoluses[meal.id] ?? [])
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.primary)
                            if settings.tracksGlucose {
                                Button {
                                    analyzingMeal = meal
                                } label: {
                                    Label("Analyser", systemImage: "waveform.path.ecg")
                                        .font(.subheadline.bold())
                                        .padding(.horizontal, 14)
                                        .frame(minHeight: 36)
                                        .background(Theme.accentSoft, in: Capsule())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { momentMeals[$0].id })
                        let deleted = momentMeals.filter { ids.contains($0.id) }
                        // Avec bolus : on demande d'abord s'il a été injecté.
                        if deleted.contains(where: { $0.bolus > 0 }) {
                            pendingDeletion = deleted
                        } else {
                            delete(deleted, injected: true)
                        }
                    }
                } header: {
                    HStack {
                        Text(moment.title)
                        Spacer()
                        Text("\(momentTotals.carbs.fr()) g gluc. · \(momentTotals.protein.fr(0)) g prot.")
                            .textCase(nil)
                    }
                }
            }
        }

        if !loopOnlyBoluses.isEmpty {
            Section {
                ForEach(loopOnlyBoluses) { dose in
                    LoopBolusRow(dose: dose)
                }
            } header: {
                Text("Bolus de correction")
            } footer: {
                Text("Faits dans Loop, sans repas. Ils comptent dans l'insuline du jour ; pour les modifier, passe par Loop.")
            }
        }

    }

    /// Marqués supprimés : leurs glucides partent de Loop (`LoopMealSync`) ; leur insuline aussi si `injected` est faux.
    private func delete(_ deleted: [Meal], injected: Bool) {
        let ids = Set(deleted.map(\.id))
        let links = LoopMealLog.links.byMeal
        let duration = store.settings.longestInsulinActiveDuration
        // Dit après coup : insuline restée ou retirée, glucides restés dans Loop.
        deletionNotice = deleted.lazy.compactMap { meal -> String? in
            let follow = LoopMealSync.follow(mealID: meal.id, links: links, now: .now)
            let carbsStay = follow.linked && !follow.carbs && meal.carbs >= LoopMealSync.carbsTolerance
            guard meal.bolus > 0 || carbsStay else { return nil }
            return UnmatchedInsulin.deletionNotice(for: meal, follow: follow, insulinDuration: duration, injected: injected)
        }.first
        LoopMealLog.markDeleted(deleted, remaining: store.meals.filter { !ids.contains($0.id) }, insulinDuration: duration,
                                injected: injected)
        store.meals.removeAll { ids.contains($0.id) }
        pendingDeletion = []
    }
}

private struct Guide: Identifiable {
    let title: String
    let value: String
    let level: Level
    var id: String { title }
}

/// Tuile d'un repère : verte s'il est atteint, grise s'il ne l'est pas encore, ambre s'il est dépassé.
private struct GuideTile: View {
    let guide: Guide

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: guide.level.symbol)
                    .font(.caption)
                Text(guide.title)
                    .font(.caption.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            Text(guide.value)
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(guide.level.color)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(10)
        .background(guide.level.background, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Clé de relecture des bolus de Loop : jour, repas (heure et bolus), retour au premier plan.
private struct LoopBolusKey: Hashable {
    let day: Date
    let meals: [[AnyHashable]]
    let active: Bool
}

/// Bolus fait dans Loop sans repas : en lecture seule, au style de la ligne d'un bolus de correction.
private struct LoopBolusRow: View {
    @Environment(Store.self) private var store
    let dose: InsulinDelivery

    var body: some View {
        HStack {
            Text(dose.start.formatted(date: .omitted, time: .shortened))
                .font(.headline)
            Text("Bolus de correction")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Label("\(dose.units.fr(store.settings.bolusDigits)) U", systemImage: "syringe")
                .font(.subheadline.bold())
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.accentSoft, in: Capsule())
        }
        .padding(.vertical, 2)
    }
}

private struct MealRow: View {
    @Environment(Store.self) private var store
    let meal: Meal
    /// Mesures autour du jour du repas (`MealGlucose.readings(around:in:)`).
    let readings: [GlucoseReading]
    /// Bolus faits à part dans Loop, rattachés à ce repas enregistré à 0 U.
    var attached: [InsulinDelivery] = []

    /// Le repas avec ses bolus rattachés, pour la ligne glycémie / glucides / bolus.
    private var shownMeal: Meal {
        var copy = meal
        if meal.bolus <= 0 { copy.bolus = CorrectionBoluses.totalUnits(attached) }
        return copy
    }

    var body: some View {
        let settings = store.settings
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(meal.date.formatted(date: .omitted, time: .shortened))
                        .font(.headline)
                    if meal.items.isEmpty {
                        Text("Bolus de correction")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                // Glycémie, glucides et bolus côte à côte, puis la glycémie 2 h après (demande du 18/11/2026).
                if settings.tracksGlucose {
                    MealCorrelationLine(meal: shownMeal, readings: readings, settings: settings)
                    if meal.bolus <= 0, !attached.isEmpty {
                        Text("Bolus fait à part dans Loop, rattaché : " + attached.map {
                            "\($0.units.fr(2)) U à \($0.start.formatted(date: .omitted, time: .shortened))"
                        }.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // Ce qui a été mangé, avec les quantités.
                ForEach(meal.items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text("• \(item.foodName)")
                        Spacer()
                        Text(item.quantityText)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                if !meal.items.isEmpty {
                    MacroPills(carbs: meal.carbs, protein: meal.protein, kcal: meal.kcal)
                        .padding(.top, 2)
                }
            }
            Image(systemName: "chevron.right")
                .font(.footnote.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// Carte d'un objectif du jour : grand chiffre, barre et message.
private struct GoalCard: View {
    let title: String
    let value: String
    let goal: String?
    let progress: Double?
    let message: String
    let foreground: Color
    let background: Color
    var over = false
    /// Pouls, calories brûlées ou mangées : icône devant l'intitulé.
    var icon: MetricIcon.Kind?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            IconTitle(title: title, icon: icon)
                .font(.caption.bold())
                .foregroundStyle(foreground)
            Text(value)
                .font(.title.bold())
                .foregroundStyle(over ? Theme.warning : Color.primary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let goal {
                Text(goal)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            if let progress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(background)
                        Capsule()
                            .fill(over ? Theme.warning : foreground)
                            .frame(width: geometry.size.width * min(max(progress, 0), 1))
                    }
                }
                .frame(height: 8)
            }
            Text(message)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}

/// Calories du jour, comparées à l'objectif du profil. Touchée, elle ouvre la taille et le poids.
private struct CaloriesCard: View {
    let totals: DayTotals
    let needs: EnergyNeeds?
    @State private var showingProfile = false

    var body: some View {
        Button {
            showingProfile = true
        } label: {
            card
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingProfile) {
            NavigationStack {
                WeightSettingsPage()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Fermer") { showingProfile = false }
                        }
                    }
            }
        }
    }

    private var card: some View {
        GoalCard(
            title: "Calories",
            value: "\(totals.hasUnknownKcal ? "≥ " : "")\(totals.kcal.fr(0))",
            goal: needs.map { "sur \($0.goal.fr(0)) kcal" } ?? "kcal",
            progress: needs.map { totals.kcal / $0.goal },
            message: needs.map(message) ?? "Touche ici pour renseigner ta taille, ton poids, ton année de naissance et ton sexe, et avoir un objectif.",
            foreground: Theme.kcal,
            background: Theme.kcalSoft,
            over: needs.map { totals.kcal > $0.goal * 1.05 } ?? false,
            icon: .eaten
        )
    }

    private func message(_ needs: EnergyNeeds) -> String {
        let left = needs.goal - totals.kcal
        if left >= 0 {
            return "Encore \(left.fr(0)) kcal avant ton objectif."
        }
        return "\((-left).fr(0)) kcal au-dessus de ton objectif."
    }
}

struct PastDayRow: View {
    let day: Date
    let totals: DayTotals
    let goal: Double

    var body: some View {
        let status = ProteinStatus(protein: totals.protein, goal: goal)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(day.formatted(.dateTime.weekday(.wide).day().month()))
                    .font(.headline)
                Image(systemName: status.symbol)
                    .foregroundStyle(status.color)
            }
            MacroPills(carbs: totals.carbs, protein: totals.protein, kcal: totals.kcal)
        }
    }
}

extension ProteinStatus {
    var color: Color {
        switch self {
        case .below: Theme.protein
        case .onTarget: Theme.good
        case .above: Theme.warning
        }
    }

    var symbol: String {
        switch self {
        case .below: "circle.dashed"
        case .onTarget: "checkmark.circle.fill"
        case .above: "exclamationmark.triangle.fill"
        }
    }

    var isAboveGoal: Bool {
        if case .above = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .below(let remaining): "Encore environ \(remaining.fr(0)) g sur la journée"
        case .onTarget: "Apport conseillé atteint"
        case .above(let excess): "Au-dessus de l'apport conseillé de \(excess.fr(0)) g"
        }
    }
}

/// Activité du jour lue dans Santé : pas, énergie active, séances. Rien tant que « Lire l'activité » est coupé
/// ou que Santé n'a rien à donner (accès refusé compris).
private struct ActivityDaySection: View {
    @Environment(Store.self) private var store
    let activity: DayActivity?

    var body: some View {
        Group {
            if store.settings.readEnabled, let activity, !activity.isEmpty {
                Section("Activité") {
                    LabeledContent("Pas", value: activity.steps.fr(0))
                    LabeledContent {
                        Text("\(activity.activeKcal.fr(0)) kcal")
                    } label: {
                        IconTitle(title: "Énergie active", icon: .burned)
                    }
                    ForEach(activity.workouts) { workout in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(workout.name)
                            detail(workout)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// Horaires de la séance, puis ses calories brûlées derrière une flamme orange.
    private func detail(_ workout: Workout) -> Text {
        let range = "\(workout.start.formatted(date: .omitted, time: .shortened)) – \(workout.end.formatted(date: .omitted, time: .shortened))"
        guard let kcal = workout.kcal else { return Text(range) }
        let flame = Text(Image(systemName: "flame.fill")).foregroundStyle(Theme.flame)
        return Text("\(range) · \(flame) \(kcal.fr(0)) kcal")
    }
}

/// Activité du jour lue dans Santé, pour la section Activité de Journée.
@MainActor @Observable
final class DayHealth {
    private(set) var activity: DayActivity?
    @ObservationIgnored private let reader = HealthActivity()

    struct Key: Equatable {
        var day: Date
        var enabled: Bool
        var active: Bool
        var requests: Int
    }

    /// Lecture complète puis une seule affectation : une lecture périmée (jour changé, tâche annulée)
    /// n'écrase jamais le jour affiché. Rien n'est lu si l'option est coupée.
    func load(day: Date, enabled: Bool) async {
        guard enabled else {
            activity = nil
            return
        }
        let newActivity = await reader.day(day)
        guard !Task.isCancelled else { return }
        activity = newActivity
    }
}
