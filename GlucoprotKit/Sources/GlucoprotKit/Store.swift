import Foundation
import Observation

struct FoodGroup: Identifiable {
    var category: FoodCategory
    var foods: [Food]

    var id: FoodCategory { category }
}

/// Ligne d'un repas favori, reliée à son aliment.
struct TemplateLine: Identifiable {
    /// Position dans `MealTemplate.entries`.
    let index: Int
    let food: Food
    let entry: MealTemplate.Entry

    var id: Int { index }
    var item: MealItem { food.item(quantity: entry.quantity, mode: entry.mode) }
}

/// Données de l'app, enregistrées en JSON. Sur un iPhone où Loop est installé, le fichier est
/// dans l'espace partagé avec Loop : les deux apps travaillent sur les mêmes données (`SharedStore.swift`).
@Observable
final class Store {
    var foods: [Food] { didSet { save() } }
    var meals: [Meal] {
        didSet {
            save()
            // Repas corrigé ou supprimé : ses prévisions du journal suivent.
            if !isReloading { syncForecasts(oldMeals: oldValue) }
            // Un repas enregistré (ici ou relu de l'autre app) couvre l'insuline d'un repas supprimé.
            UnmatchedInsulin.cancelCovered(meals: meals)
            // Rappel alcool du soir : programmé, déplacé ou retiré selon les repas.
            AlcoholReminder.reschedule(meals: meals)
        }
    }
    var settings: Settings {
        didSet {
            save()
            // Le débrief de Loop (LoopV4Kit) lit le prénom ici : aucun prénom n'est écrit dans le code.
            if settings.firstName != oldValue.firstName {
                UserDefaults(suiteName: Store.appGroup)?.set(settings.firstName, forKey: "gluciprote.firstName")
            }
        }
    }
    var templates: [MealTemplate] { didSet { save() } }
    /// Repas préparés à l'avance (onglet Préparer), jamais comptés tant qu'ils ne sont pas validés.
    var drafts: [MealDraft] { didSet { save() } }
    /// Modèles féculent · viande · légume de l'onglet Préparer.
    var mealModels: [MealModel] { didSet { save() } }
    var glucoseReadings: [GlucoseReading] { didSet { save() } }
    /// Basales temporaires et suspensions saisies à la main.
    var basalOverrides: [BasalOverride] { didSet { save() } }
    /// Basales injectées au stylo quand la pompe est en panne (jamais envoyées à Loop).
    var penBasals: [PenBasalInjection] { didSet { save() } }
    /// Prises de sang pour le suivi du cholestérol.
    var lipidResults: [LipidResult] { didSet { save() } }
    /// Pesées, triées par date (`settings.weightKg` garde la dernière).
    var weights: [WeightEntry] {
        didSet {
            save()
            // Rappel de pesée : repoussé à 7 jours après la dernière.
            WeightReminder.reschedule(entries: weights)
        }
    }
    /// Journal des prévisions (`ForecastJournal`) : seulement celles sur lesquelles on a agi.
    var forecastJournal: [ForecastEntry] { didSet { save() } }
    /// Nuits myAir (`SleepNights`), gardées ici pour l'historique : jamais retirées par une nouvelle lecture.
    var sleepNights: [MyAirNight] { didSet { save() } }

    /// Doses de Loop à compter (04/12/2026), relues à chaque boucle : pompe pilotée, tout ce qui a été délivré ; mode
    /// PDM, seulement les bolus faits à part ou déclarés (`CorrectionBoluses.countedLoopDoses`). Jamais enregistrées
    /// dans le fichier : la source reste Loop. Vide dans Gluciprote seule.
    @ObservationIgnored var loopBoluses: [InsulinDelivery] = []

    /// Repas pour TOUS les calculs d'insuline (prévisions, alertes, insuline active, analyses) : les repas saisis plus
    /// les bolus faits à part dans Loop (`CorrectionBoluses.mealsWithLoopBoluses`). Vision complète, jamais
    /// partielle : un pré-bolus de 15,5 U déclaré dans Loop le 04/12 était invisible pour Gluciprote.
    /// `meals` reste ce qui a été saisi (historique, synchro, export).
    var insulinMeals: [Meal] {
        loopBoluses.isEmpty ? meals
            : CorrectionBoluses.mealsWithLoopBoluses(meals: meals, deliveries: loopBoluses, links: LoopMealLog.links.byMeal)
    }

    /// Ce repas avec ses bolus faits à part dans Loop.
    func insulinMeal(_ meal: Meal) -> Meal { insulinMeals.first { $0.id == meal.id } ?? meal }

    /// Date du fichier à notre dernière lecture ou écriture : plus récente, l'autre app l'a modifié.
    @ObservationIgnored var lastSync: Date?
    /// Vrai pendant une relecture du fichier : les affectations ne doivent pas le réécrire.
    @ObservationIgnored var isReloading = false
    /// Dernier échec d'enregistrement du fichier (encodage ou écriture), nil après un enregistrement réussi.
    /// Affiché dans Configuration › Apnée du sommeil › Historique : un échec ne passe plus inaperçu.
    private(set) var saveError: String?
    /// Brouillons en cours d'enregistrement (`claimDraft`).
    @ObservationIgnored var claimedDrafts: Set<UUID> = []

    struct Snapshot: Codable {
        var foods: [Food]
        var meals: [Meal]
        var settings: Settings
        var templates: [MealTemplate]
        /// Absent des fichiers antérieurs : reconstruit à partir des glycémies des repas.
        var glucoseReadings: [GlucoseReading]?
        var basalOverrides: [BasalOverride]
        var lipidResults: [LipidResult]
        var penBasals: [PenBasalInjection]
        var weights: [WeightEntry]
        var forecastJournal: [ForecastEntry]
        var drafts: [MealDraft]
        var mealModels: [MealModel]
        var sleepNights: [MyAirNight]

        init(foods: [Food], meals: [Meal], settings: Settings, templates: [MealTemplate], glucoseReadings: [GlucoseReading], basalOverrides: [BasalOverride], lipidResults: [LipidResult], penBasals: [PenBasalInjection] = [], weights: [WeightEntry] = [], forecastJournal: [ForecastEntry] = [], drafts: [MealDraft] = [], mealModels: [MealModel] = [], sleepNights: [MyAirNight] = []) {
            self.foods = foods
            self.meals = meals
            self.settings = settings
            self.templates = templates
            self.glucoseReadings = glucoseReadings
            self.basalOverrides = basalOverrides
            self.lipidResults = lipidResults
            self.penBasals = penBasals
            self.weights = weights
            self.forecastJournal = forecastJournal
            self.drafts = drafts
            self.mealModels = mealModels
            self.sleepNights = sleepNights
        }

        /// Glycémies du fichier, ou celles des repas pour un fichier d'une version précédente
        /// (elles étaient saisies dans l'unité des réglages).
        var resolvedReadings: [GlucoseReading] {
            glucoseReadings ?? meals.compactMap { meal in
                meal.glucose.map {
                    GlucoseReading(date: meal.date, mgdl: $0 / settings.glucoseUnit.fromMgdl, source: .manual)
                }
            }
        }

        /// Les repas favoris sont absents des fichiers des versions précédentes.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            foods = try container.decode([Food].self, forKey: .foods)
            meals = try container.decode([Meal].self, forKey: .meals)
            settings = try container.decode(Settings.self, forKey: .settings)
            templates = try container.decodeIfPresent([MealTemplate].self, forKey: .templates) ?? []
            glucoseReadings = try container.decodeIfPresent([GlucoseReading].self, forKey: .glucoseReadings)
            basalOverrides = try container.decodeIfPresent([BasalOverride].self, forKey: .basalOverrides) ?? []
            lipidResults = try container.decodeIfPresent([LipidResult].self, forKey: .lipidResults) ?? []
            penBasals = try container.decodeIfPresent([PenBasalInjection].self, forKey: .penBasals) ?? []
            // Pesée par pesée : une entrée illisible est sautée, sans faire perdre le reste du fichier.
            weights = ((try? container.decodeIfPresent([Lenient<WeightEntry>].self, forKey: .weights)) ?? [])
                .compactMap(\.value)
                .filter { $0.kg.isFinite && $0.kg > 0 }
            // Absent avant la 3.16 ; prévision par prévision, comme les pesées.
            forecastJournal = ((try? container.decodeIfPresent([Lenient<ForecastEntry>].self, forKey: .forecastJournal)) ?? [])
                .compactMap(\.value)
            // Absents avant l'onglet Préparer (3.17) ; un brouillon illisible est sauté.
            drafts = ((try? container.decodeIfPresent([Lenient<MealDraft>].self, forKey: .drafts)) ?? []).compactMap(\.value)
            mealModels = ((try? container.decodeIfPresent([Lenient<MealModel>].self, forKey: .mealModels)) ?? []).compactMap(\.value)
            // Absentes avant la 5.1 ; nuit par nuit, comme les pesées.
            sleepNights = ((try? container.decodeIfPresent([Lenient<MyAirNight>].self, forKey: .sleepNights)) ?? []).compactMap(\.value)
        }

        /// Toujours décodé (l'élément est consommé), nil si illisible.
        private struct Lenient<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }
    }

    /// Fichier propre à l'app, utilisé quand l'espace partagé n'est pas disponible (Swift Playgrounds).
    static var localURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("glucoprot.json")
    }

    static var fileURL: URL { sharedURL ?? localURL }

    init() {
        Self.prepareSharedFile()
        if let data = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            // Comme une relecture : pesées supprimées écartées, poids des réglages sur la dernière pesée.
            let deleted = WeightDeletions.ids
            var snapshot = decoded
            snapshot.weights.removeAll { deleted.contains($0.id) }
            let deletedForecasts = ForecastDeletions.ids
            snapshot.forecastJournal.removeAll { deletedForecasts.contains($0.id) }
            snapshot = snapshot.syncingLatestWeight()
            foods = DefaultFoods.corrected(snapshot.foods)
            meals = snapshot.meals
            settings = snapshot.settings
            templates = snapshot.templates
            let deletedDrafts = DraftDeletions.ids
            drafts = snapshot.drafts.filter { !deletedDrafts.contains($0.id) }
            mealModels = snapshot.mealModels.filter { !deletedDrafts.contains($0.id) }
            glucoseReadings = snapshot.resolvedReadings
            basalOverrides = snapshot.basalOverrides
            lipidResults = snapshot.lipidResults
            penBasals = snapshot.penBasals
            weights = snapshot.weights
            forecastJournal = snapshot.forecastJournal
            sleepNights = snapshot.sleepNights
        } else {
            // Fichier illisible (format d'une autre version) : on le garde de côté
            // plutôt que de l'écraser au premier enregistrement.
            if FileManager.default.fileExists(atPath: Self.fileURL.path) {
                let backup = Self.fileURL.deletingPathExtension().appendingPathExtension("backup.json")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: Self.fileURL, to: backup)
            }
            foods = DefaultFoods.all
            meals = []
            settings = Settings()
            templates = []
            drafts = []
            mealModels = []
            glucoseReadings = []
            basalOverrides = []
            lipidResults = []
            penBasals = []
            weights = []
            forecastJournal = []
            sleepNights = []
        }
        migrateFoodsTo32()
        addNewDefaultFoods()
        fillMissingCalories()
        fillMissingLipids()
        fillMissingFat()
        repairTracking()
        seedWeights()
        purgeExpiredDrafts()
        lastSync = Self.fileDate
    }

    /// Une seule fois, en 3.15 : le poids saisi à l'installation devient la première pesée, datée du
    /// premier repas enregistré (`WeightTrend.seed`).
    private func seedWeights() {
        let flag = "weights.seeded.3.15"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        if let seed = WeightTrend.seed(entries: weights, weightKg: settings.weightKg, meals: meals, now: .now) {
            weights = [seed]
        }
    }

    /// Pesée saisie dans Suivi ou dans Configuration : remplace celle du même jour, et `settings.weightKg`
    /// reprend le dernier poids.
    /// `activeKcal` : énergie active de Santé par jour, pour noter le même pointillé que celui affiché dans Suivi.
    func recordWeight(_ kg: Double, on date: Date = .now, activeKcal: [Date: Double] = [:]) {
        guard kg > 0 else { return }
        weights = WeightTrend.recording(kg, on: date, in: weights)
        updateLatestWeight()
        // Le pointillé parti de la pesée précédente, comparé à celle-ci (journal des prévisions).
        if let weighIn = weights.first(where: { Calendar.current.isDate($0.date, inSameDayAs: date) }) {
            let recorded = ForecastJournal.recordingWeighIn(weighIn, weights: weights, meals: meals, settings: settings,
                                                            activeKcal: activeKcal, in: forecastJournal, now: .now)
            forecastJournal = ForecastJournal.completing(recorded, readings: glucoseReadings, weights: weights, now: .now)
        }
    }

    /// Retenues dans `WeightDeletions` avant l'enregistrement, pour que la fusion ne les reprenne pas.
    func deleteWeights(_ ids: Set<UUID>) {
        WeightDeletions.markDeleted(ids)
        weights.removeAll { ids.contains($0.id) }
        updateLatestWeight()
        deleteForecasts(Set(forecastJournal.filter { $0.kind == .weight && ids.contains($0.sourceID) }.map(\.id)))
    }

    /// Sans pesée restante, le poids des réglages ne change pas.
    private func updateLatestWeight() {
        if let latest = WeightTrend.latest(weights), latest.kg != settings.weightKg {
            settings.weightKg = latest.kg
        }
    }

    /// Une seule fois : « Riz » devient « Riz cuit »…, et les produits aux valeurs crues sont retirés.
    /// Les repas déjà enregistrés gardent leurs noms et leurs valeurs.
    private func migrateFoodsTo32() {
        let flag = "foods.migration.3.2"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        let renames = Dictionary(DefaultFoods.renamedIn32.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        foods = foods
            .filter { !DefaultFoods.removedBarcodesIn32.contains($0.barcode ?? "") }
            .map { food in
                var food = food
                if let name = renames[food.name.lowercased()] { food.name = name }
                return food
            }
        UserDefaults.standard.set(true, forKey: flag)
    }

    /// Aliments ajoutés sur cet iPhone (scannés, saisis, photo), absents de la liste d'origine.
    var addedFoods: [Food] {
        foods.filter { !DefaultFoods.names.contains($0.name.lowercased()) }
    }

    /// Les aliments ajoutés, en JSON, pour les intégrer à la liste d'origine de l'app.
    func exportAddedFoods() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(addedFoods)
    }

    /// Ajoute une seule fois les aliments arrivés avec une version (plats maison, produits scannés),
    /// sans remettre ceux qu'on aurait supprimés ensuite.
    private func addNewDefaultFoods() {
        for (flag, names) in [("defaultFoods.added.3.1", DefaultFoods.addedIn31), ("defaultFoods.added.3.10", DefaultFoods.addedIn310),
                              ("defaultFoods.added.3.14", DefaultFoods.addedIn314), ("defaultFoods.added.3.16", DefaultFoods.addedIn316),
                              ("defaultFoods.added.3.17", DefaultFoods.addedIn317),
                              ("defaultFoods.added.5.1", DefaultFoods.addedIn51)] {
            guard !UserDefaults.standard.bool(forKey: flag) else { continue }
            let existing = Set(foods.map { $0.name.lowercased() })
            let new = DefaultFoods.all.filter { names.contains($0.name) && !existing.contains($0.name.lowercased()) }
            if !new.isEmpty { foods += new }
            UserDefaults.standard.set(true, forKey: flag)
        }
    }

    var snapshot: Snapshot {
        Snapshot(foods: foods, meals: meals, settings: settings, templates: templates, glucoseReadings: glucoseReadings, basalOverrides: basalOverrides, lipidResults: lipidResults, penBasals: penBasals, weights: weights, forecastJournal: forecastJournal, drafts: drafts, mealModels: mealModels,
                 sleepNights: sleepNights)
    }

    private func save() {
        guard !isReloading else { return }
        var snapshot = snapshot
        // L'autre app a écrit entre-temps : on réunit plutôt que d'écraser ses ajouts.
        if let date = Self.fileDate, date > lastSync ?? .distantPast,
           let data = try? Data(contentsOf: Self.fileURL),
           let theirs = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = Snapshot.merged(snapshot, theirs, deletedMeals: LoopMealLog.deletedMeals, deletedWeights: WeightDeletions.ids,
                                           deletedForecasts: ForecastDeletions.ids, deletedDrafts: DraftDeletions.ids)
            apply(snapshot)
        }
        snapshot.foods = DefaultFoods.corrected(snapshot.foods)
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: Self.fileURL, options: .atomic)
            if saveError != nil { saveError = nil }
        } catch {
            let message = "\(error)"
            if saveError != message { saveError = message }
            print("[Store] enregistrement impossible (\(Self.fileURL.path)) : \(message)")
        }
        lastSync = Self.fileDate
    }

    /// Toutes les données, au même format que `glucoprot.json`, pour une sauvegarde.
    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }

    /// Remplace toutes les données par celles d'une sauvegarde. Le fichier actuel est
    /// d'abord copié dans `glucoprot.before-import.json`, au cas où.
    func importData(_ data: Data) throws {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data).syncingLatestWeight()
        // Pesées de la sauvegarde supprimées depuis : elles reviennent, c'est ce qui est demandé.
        WeightDeletions.unmark(Set(snapshot.weights.map(\.id)))
        ForecastDeletions.unmark(Set(snapshot.forecastJournal.map(\.id)))
        let previous = Self.fileURL.deletingPathExtension().appendingPathExtension("before-import.json")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.copyItem(at: Self.fileURL, to: previous)
        // Le journal d'abord : les repas remplacés ensuite ne doivent pas retirer ses prévisions.
        forecastJournal = snapshot.forecastJournal
        foods = snapshot.foods
        meals = snapshot.meals
        settings = snapshot.settings
        templates = snapshot.templates
        drafts = snapshot.drafts
        mealModels = snapshot.mealModels
        glucoseReadings = snapshot.resolvedReadings
        basalOverrides = snapshot.basalOverrides
        lipidResults = snapshot.lipidResults
        penBasals = snapshot.penBasals
        weights = snapshot.weights
        // Une sauvegarde plus ancienne n'enlève pas les nuits lues depuis.
        sleepNights = SleepNights.merged(sleepNights, snapshot.sleepNights)

        fillMissingCalories()
        fillMissingLipids()
        fillMissingFat()
    }

    /// Nuits myAir lues : ajoutées à l'historique (`SleepNights.merged`), le fichier n'est réécrit que si elles changent.
    func mergeSleepNights(_ nights: [MyAirNight]) {
        let merged = SleepNights.merged(sleepNights, nights)
        if merged != sleepNights { sleepNights = merged }
    }

    /// Ajoute les mesures du capteur qui ne sont pas encore enregistrées (même heure à la minute près).
    func mergeSensorReadings(_ readings: [GlucoseReading]) {
        let known = Set(glucoseReadings.filter { $0.source.isSensor }.map { Int($0.date.timeIntervalSince1970 / 60) })
        let new = readings.filter { !known.contains(Int($0.date.timeIntervalSince1970 / 60)) }
        guard !new.isEmpty else { return }
        glucoseReadings = (glucoseReadings + new).sorted { $0.date < $1.date }
    }

    func addManualReading(_ value: Double, unit: GlucoseUnit, at date: Date = .now) {
        var readings = glucoseReadings
        readings.append(GlucoseReading(date: date, mgdl: value / unit.fromMgdl, source: .manual))
        glucoseReadings = readings.sorted { $0.date < $1.date }
    }

    var sortedFoods: [Food] {
        foods.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Aliments correspondant à la recherche, regroupés par catégorie dans l'ordre des catégories.
    func foodsByCategory(matching search: String) -> [FoodGroup] {
        Self.foodsByCategory(foods, matching: search)
    }

    static func foodsByCategory(_ foods: [Food], matching search: String) -> [FoodGroup] {
        let sortedFoods = foods.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let matching = search.isEmpty
            ? sortedFoods
            : sortedFoods.filter { $0.name.localizedStandardContains(search) }
        return FoodCategory.allCases.compactMap { category in
            let foods = matching.filter { $0.category == category }
            return foods.isEmpty ? nil : FoodGroup(category: category, foods: foods)
        }
    }

    /// Aliments frais du catalogue Ciqual correspondant à la recherche, listés avant les produits
    /// scannés ou saisis. Un aliment frais déjà enregistré dans les aliments (favori, dernière
    /// quantité, fiche modifiée) remplace celui du catalogue.
    func freshFoods(matching search: String) -> [Food] {
        Self.freshFoods(foods, matching: search)
    }

    static func freshFoods(_ foods: [Food], matching search: String) -> [Food] {
        let saved = Dictionary(foods.compactMap { food in food.ciqualCode.map { ($0, food) } },
                               uniquingKeysWith: { first, _ in first })
        return FreshFoods.matching(search).map { saved[$0.code] ?? $0.food }
    }

    /// Recherche : aliments frais d'abord, puis les autres aliments par catégorie
    /// (sans les aliments frais enregistrés, déjà dans la première liste).
    func searchResults(_ search: String) -> (fresh: [Food], groups: [FoodGroup]) {
        Self.searchResults(search, foods: foods)
    }

    static func searchResults(_ search: String, foods: [Food]) -> (fresh: [Food], groups: [FoodGroup]) {
        let fresh = freshFoods(foods, matching: search)
        let freshIDs = Set(fresh.map(\.id))
        let groups = foodsByCategory(foods, matching: search).compactMap { group -> FoodGroup? in
            let foods = group.foods.filter { !freshIDs.contains($0.id) }
            return foods.isEmpty ? nil : FoodGroup(category: group.category, foods: foods)
        }
        return (fresh, groups)
    }

    /// Aliment frais choisi dans le catalogue : ajouté aux aliments la première fois, pour pouvoir
    /// le mettre en favori et retrouver sa dernière quantité.
    func keepFreshFood(_ food: Food) {
        let kept = Self.keepingFresh(food, in: foods)
        if kept != foods { foods = kept }
    }

    static func keepingFresh(_ food: Food, in foods: [Food]) -> [Food] {
        guard food.ciqualCode != nil, !foods.contains(where: { $0.id == food.id }) else { return foods }
        return foods + [food]
    }

    func meals(on day: Date) -> [Meal] {
        meals
            .filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.date < $1.date }
    }

    /// Jours précédents ayant au moins un repas, du plus récent au plus ancien.
    var pastDays: [Date] {
        let calendar = Calendar.current
        let days = Set(meals.map { calendar.startOfDay(for: $0.date) })
        return days
            .filter { !calendar.isDateInToday($0) }
            .sorted(by: >)
    }

    /// Jours précédents gardés dans Journée ; les plus anciens passent dans le menu ☰ › Historique des repas.
    static let recentDayCount = 6

    /// Premier jour encore affiché dans Journée (il y a `recentDayCount` jours).
    private static func recentLimit(now: Date) -> Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: -recentDayCount, to: calendar.startOfDay(for: now)) ?? now
    }

    /// Les 6 derniers jours ayant un repas (aujourd'hui exclu), affichés dans Journée.
    func recentPastDays(now: Date = .now) -> [Date] {
        let limit = Self.recentLimit(now: now)
        return pastDays.filter { $0 >= limit }
    }

    /// Jours plus anciens, du plus récent au plus ancien : l'archive (rien n'est supprimé).
    var archivedDays: [Date] {
        let limit = Self.recentLimit(now: .now)
        return pastDays.filter { $0 < limit }
    }

    func upsert(_ food: Food) {
        // Repère, portion ou catégorie changés : les repas déjà enregistrés de cet aliment sont recomptés.
        let updated = DietGuide.upserting(food, foods: foods, meals: meals)
        foods = updated.foods
        if updated.meals != meals { meals = updated.meals }
        // Des calories ajoutées à l'aliment complètent les repas où il manquait.
        fillMissingCalories()
    }

    /// Aliment déjà enregistré avec ce code-barres.
    func food(withBarcode barcode: String) -> Food? {
        foods.first { $0.barcode == barcode }
    }

    /// Aliments favoris, par ordre alphabétique.
    var favorites: [Food] { sortedFoods.filter(\.isFavorite) }

    func isFavorite(_ food: Food) -> Bool {
        foods.first { $0.id == food.id }?.isFavorite ?? false
    }

    func toggleFavorite(_ food: Food) {
        guard let index = foods.firstIndex(where: { $0.id == food.id }) else {
            // Aliment frais du catalogue pas encore enregistré : il rejoint les aliments, en favori.
            if food.ciqualCode != nil {
                var food = food
                food.isFavorite = true
                foods.append(food)
            }
            return
        }
        foods[index].isFavorite.toggle()
    }

    /// Retient la quantité de chaque aliment d'un repas enregistré pour la proposer la fois suivante.
    func rememberQuantities(_ entries: [(foodID: UUID, quantity: Double, mode: QuantityMode)]) {
        var updated = foods
        for entry in entries where entry.quantity > 0 {
            guard let index = updated.firstIndex(where: { $0.id == entry.foodID }) else { continue }
            updated[index].lastQuantity = entry.quantity
            updated[index].lastMode = entry.mode
        }
        foods = updated
    }

    /// Aliments d'un repas favori avec leur quantité (les aliments supprimés depuis sont ignorés).
    func resolve(_ template: MealTemplate) -> [TemplateLine] {
        template.entries.enumerated().compactMap { index, entry in
            foods.first { $0.id == entry.foodID }.map { TemplateLine(index: index, food: $0, entry: entry) }
        }
    }

    func items(of template: MealTemplate) -> [MealItem] {
        resolve(template).map(\.item)
    }

    /// Repas favoris, ceux du moment donné en premier.
    func templates(firstFor moment: MealMoment, kind: MealTemplate.Kind) -> [MealTemplate] {
        let sorted = templates.filter { $0.kind == kind }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return sorted.filter { $0.moment == moment } + sorted.filter { $0.moment != moment }
    }

    /// Aliment d'un repas enregistré, retrouvé par son nom (le repas ne garde pas l'identifiant),
    /// avec sa quantité dans le mode de saisie de la fiche. nil si l'aliment a été supprimé ou renommé.
    func line(for item: MealItem) -> PendingMeal.Line? {
        guard let food = foods.first(where: { $0.name.localizedCaseInsensitiveCompare(item.foodName) == .orderedSame }) else {
            return nil
        }
        if item.unit != "g" && food.canCount {
            return PendingMeal.Line(food: food, quantity: item.quantity, mode: .units)
        }
        return PendingMeal.Line(food: food, quantity: item.grams.rounded(), mode: .grams)
    }

    /// Repas favori tiré d'un repas du journal ; `missing` liste les aliments introuvables.
    func template(from meal: Meal, name: String, kind: MealTemplate.Kind) -> (template: MealTemplate, missing: [String]) {
        var entries: [MealTemplate.Entry] = []
        var missing: [String] = []
        for item in meal.items {
            if let line = line(for: item) {
                entries.append(MealTemplate.Entry(foodID: line.food.id, quantity: line.quantity, mode: line.mode))
            } else {
                missing.append(item.foodName)
            }
        }
        return (MealTemplate(name: name, moment: meal.resolvedMoment, entries: entries, kind: kind), missing)
    }

    func restoreDefaultFoods() {
        let existing = Set(foods.map { $0.name.lowercased() })
        foods += DefaultFoods.all.filter { !existing.contains($0.name.lowercased()) }
    }
}
