import Foundation

/// Données partagées entre Gluciprote et Loop sur le même iPhone.
///
/// Les deux apps sont signées par la même équipe et ont accès au même App Group : elles lisent et
/// écrivent un seul fichier. Chacune le relit en revenant au premier plan et avant ses mises à jour
/// en arrière-plan (`reloadIfChanged`). À la première ouverture, les données propres à l'app sont
/// réunies avec celles du fichier partagé, sans doublons.
extension Store {
    /// App Group de Loop, aussi déclaré dans `glucoprot/xcode/Gluciprote.entitlements` ; suit l'équipe Apple (`AppGroup`).
    static let appGroup = AppGroup.identifier

    /// nil si l'app n'a pas accès à l'espace partagé (version Swift Playgrounds).
    static var sharedURL: URL? {
        // Sous Library : seul endroit de l'espace partagé que `devicectl` peut lire depuis le Mac.
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/Glucoprot", isDirectory: true)
            .appendingPathComponent("glucoprot.json")
    }

    /// Vrai dans l'app Gluciprote, faux dans Loop.
    static var isStandaloneApp: Bool { Bundle.main.bundleIdentifier == "fr.webup.glucoprot" }

    static var fileDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    /// Relit le fichier si l'autre app l'a modifié depuis notre dernier passage.
    func reloadIfChanged() {
        guard let date = Self.fileDate, date > lastSync ?? .distantPast,
              let data = try? Data(contentsOf: Self.fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return }
        apply(snapshot)
        lastSync = date
        purgeExpiredDrafts()
    }

    /// Remplace les données en mémoire, sans réécrire le fichier.
    func apply(_ snapshot: Snapshot) {
        isReloading = true
        defer { isReloading = false }
        foods = DefaultFoods.corrected(snapshot.foods)
        meals = snapshot.meals
        settings = snapshot.settings
        templates = snapshot.templates
        // Brouillons supprimés ou validés ici, encore dans le fichier : écartés (`DraftDeletions`).
        let deletedDrafts = DraftDeletions.ids
        drafts = snapshot.drafts.filter { !deletedDrafts.contains($0.id) }
        mealModels = snapshot.mealModels.filter { !deletedDrafts.contains($0.id) }
        glucoseReadings = snapshot.resolvedReadings
        basalOverrides = snapshot.basalOverrides
        lipidResults = snapshot.lipidResults
        penBasals = snapshot.penBasals
        // Pesées supprimées ici, encore dans un fichier écrit avant : écartées (`WeightDeletions`).
        let deleted = WeightDeletions.ids
        weights = snapshot.weights.filter { !deleted.contains($0.id) }
        // Prévisions supprimées ici, encore dans le fichier : écartées de même (`ForecastDeletions`).
        let deletedForecasts = ForecastDeletions.ids
        forecastJournal = snapshot.forecastJournal.filter { !deletedForecasts.contains($0.id) }
        sleepNights = snapshot.sleepNights
        // Le poids des réglages suit la dernière pesée, même si le fichier a des réglages en retard.
        if let latest = WeightTrend.latest(weights), latest.kg != settings.weightKg {
            settings.weightKg = latest.kg
        }
    }

    /// Une seule fois par app : réunit ses données propres avec le fichier partagé. Les réglages
    /// et les aliments de Gluciprote l'emportent, que l'app soit ouverte avant ou après Loop.
    /// Le fichier propre n'est plus utilisé mais reste en place : une version sans espace partagé
    /// (Swift Playgrounds) le retrouve tel qu'il était.
    static func prepareSharedFile() {
        let flag = "store.shared.merged.2"
        let manager = FileManager.default
        guard let shared = sharedURL, !UserDefaults.standard.bool(forKey: flag) else { return }
        try? manager.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { UserDefaults.standard.set(true, forKey: flag) }

        let local = localURL
        guard manager.fileExists(atPath: local.path) else { return }
        if !manager.fileExists(atPath: shared.path) {
            try? manager.copyItem(at: local, to: shared)
        } else {
            let decoder = JSONDecoder()
            guard let mine = (try? Data(contentsOf: local)).flatMap({ try? decoder.decode(Snapshot.self, from: $0) }) else { return }
            // Copie du fichier partagé avant la fusion, pour pouvoir revenir en arrière.
            let before = shared.deletingPathExtension().appendingPathExtension("avant-fusion.json")
            try? manager.removeItem(at: before)
            try? manager.copyItem(at: shared, to: before)
            let theirs = (try? Data(contentsOf: shared)).flatMap { try? decoder.decode(Snapshot.self, from: $0) }
            let deleted = LoopMealLog.deletedMeals
            let merged = theirs.map {
                isStandaloneApp ? Snapshot.merged(mine, $0, deletedMeals: deleted) : Snapshot.merged($0, mine, deletedMeals: deleted)
            } ?? mine
            guard let data = try? JSONEncoder().encode(merged) else { return }
            try? data.write(to: shared, options: .atomic)
        }
    }
}

extension Store.Snapshot {
    /// Réunit deux jeux de données sans doublons. `primary` l'emporte : réglages, aliments de même nom,
    /// et tout élément présent des deux côtés. `deletedMeals` (`LoopMealLog.deletedMeals`) : repas supprimés,
    /// jamais repris de `secondary`, sinon une suppression faite ici serait annulée par le fichier de l'autre app.
    /// `deletedWeights` (`WeightDeletions.ids`) : pesées supprimées, écartées des deux côtés (l'autre app peut
    /// encore l'avoir en mémoire). `settings.weightKg` reprend la dernière pesée réunie. `deletedForecasts`
    /// (`ForecastDeletions.ids`) : prévisions supprimées, écartées des deux côtés ; sinon la plus récente l'emporte.
    /// `deletedDrafts` (`DraftDeletions.ids`) : brouillons supprimés ou validés, écartés des deux côtés.
    static func merged(_ primary: Self, _ secondary: Self, deletedMeals: Set<UUID> = [], deletedWeights: Set<UUID> = [],
                       deletedForecasts: Set<UUID> = [], deletedDrafts: Set<UUID> = []) -> Self {
        // Les aliments d'origine ont un identifiant différent dans chaque app : on les reconnaît au nom.
        let primaryFoods = Dictionary(primary.foods.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        let addedFoods = secondary.foods.filter { primaryFoods[$0.name.lowercased()] == nil }
        let foodIDs = Dictionary(secondary.foods.map { ($0.id, primaryFoods[$0.name.lowercased()] ?? $0.id) }, uniquingKeysWith: { first, _ in first })

        // Même repas : même identifiant (restauré d'une même sauvegarde), ou saisi deux fois
        // (à 5 min près, mêmes glucides).
        let addedMeals = secondary.meals.filter { meal in
            !deletedMeals.contains(meal.id) && !primary.meals.contains {
                $0.id == meal.id || (abs($0.date.timeIntervalSince(meal.date)) < 5 * 60 && abs($0.carbs - meal.carbs) < 0.5)
            }
        }

        let addedTemplates = secondary.templates
            .filter { template in !primary.templates.contains { $0.id == template.id || ($0.name == template.name && $0.kind == template.kind) } }
            .map { template in
                var template = template
                template.entries = template.entries.compactMap { entry in
                    foodIDs[entry.foodID].map { MealTemplate.Entry(foodID: $0, quantity: entry.quantity, mode: entry.mode) }
                }
                return template
            }

        func remapped(_ entries: [MealTemplate.Entry]) -> [MealTemplate.Entry] {
            entries.compactMap { entry in
                foodIDs[entry.foodID].map { MealTemplate.Entry(foodID: $0, quantity: entry.quantity, mode: entry.mode) }
            }
        }
        let primaryDrafts = primary.drafts.filter { !deletedDrafts.contains($0.id) }
        let addedDrafts = secondary.drafts
            .filter { draft in !deletedDrafts.contains(draft.id) && !primaryDrafts.contains { $0.id == draft.id } }
            .map { draft in
                var draft = draft
                draft.entries = remapped(draft.entries)
                return draft
            }
        let addedModels = secondary.mealModels
            .filter { model in !deletedDrafts.contains(model.id) && !primary.mealModels.contains { $0.id == model.id } }
            .map { model in
                var model = model
                model.slots = model.slots.map { slot in
                    var slot = slot
                    slot.options = remapped(slot.options)
                    if let index = slot.defaultIndex, !slot.options.indices.contains(index) { slot.defaultIndex = nil }
                    return slot
                }
                model.extras = remapped(model.extras)
                return model
            }

        // Une mesure par minute et par type (capteur ou saisie).
        func key(_ reading: GlucoseReading) -> String {
            "\(reading.source.isSensor)-\(Int(reading.date.timeIntervalSince1970 / 60))"
        }
        let primaryReadings = primary.resolvedReadings
        let knownReadings = Set(primaryReadings.map(key))
        let addedReadings = secondary.resolvedReadings.filter { !knownReadings.contains(key($0)) }

        let addedOverrides = secondary.basalOverrides.filter { override in
            !primary.basalOverrides.contains { $0.id == override.id || ($0.start == override.start && $0.kind == override.kind) }
        }
        let addedPens = secondary.penBasals.filter { pen in
            !primary.penBasals.contains { $0.id == pen.id }
        }
        let addedLipids = secondary.lipidResults.filter { result in
            !primary.lipidResults.contains { $0.id == result.id || Calendar.current.isDate($0.date, inSameDayAs: result.date) }
        }
        // Une pesée par jour au plus.
        let primaryWeights = primary.weights.filter { !deletedWeights.contains($0.id) }
        let addedWeights = secondary.weights.filter { entry in
            !deletedWeights.contains(entry.id) && !primaryWeights.contains {
                $0.id == entry.id || Calendar.current.isDate($0.date, inSameDayAs: entry.date)
            }
        }

        return Self(
            foods: primary.foods + addedFoods,
            meals: (primary.meals + addedMeals).sorted { $0.date < $1.date },
            settings: primary.settings,
            templates: primary.templates + addedTemplates,
            glucoseReadings: (primaryReadings + addedReadings).sorted { $0.date < $1.date },
            basalOverrides: primary.basalOverrides + addedOverrides,
            lipidResults: primary.lipidResults + addedLipids,
            penBasals: (primary.penBasals + addedPens).sorted { $0.date < $1.date },
            weights: (primaryWeights + addedWeights).sorted { $0.date < $1.date },
            forecastJournal: ForecastJournal.merged(primary.forecastJournal, secondary.forecastJournal, deleted: deletedForecasts),
            drafts: (primaryDrafts + addedDrafts).sorted { $0.createdAt < $1.createdAt },
            mealModels: primary.mealModels.filter { !deletedDrafts.contains($0.id) } + addedModels,
            // Nuits myAir : réunies jour par jour, celles de `primary` l'emportent.
            sleepNights: SleepNights.merged(secondary.sleepNights, primary.sleepNights)
        ).syncingLatestWeight()
    }

    /// `settings.weightKg` = poids de la dernière pesée ; sans pesée, il ne change pas.
    func syncingLatestWeight() -> Self {
        var snapshot = self
        if let latest = WeightTrend.latest(weights) { snapshot.settings.weightKg = latest.kg }
        return snapshot
    }
}

/// Pesées supprimées par la personne (Suivi), gardées dans l'App Group comme les repas supprimés
/// (`LoopMealLog.deletedMealsByID`) : la fusion avec le fichier de l'autre app ne les fait pas revenir.
/// Retirées des pesées, elles ne sont plus dans les records : le registre les supprime aussi de Santé.
enum WeightDeletions {
    /// Bien plus long que les 5 min entre deux écritures de Loop : un fichier ou une app restée en arrière-plan.
    static let retention: TimeInterval = 90 * 86_400

    private static let key = "glucoprot.weights.deleted"
    private static let suiteName = Store.appGroup

    /// Identifiant → date de suppression.
    static var byID: [UUID: Date] {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key),
                  let deleted = try? JSONDecoder().decode([UUID: Date].self, from: data) else { return [:] }
            return deleted
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: key)
        }
    }

    static var ids: Set<UUID> { Set(byID.keys) }

    static func markDeleted(_ ids: Set<UUID>, now: Date = .now) {
        byID = marking(ids, in: byID, now: now)
    }

    /// Pesée restaurée d'une sauvegarde : elle n'est plus supprimée.
    static func unmark(_ ids: Set<UUID>) {
        let current = byID
        let kept = current.filter { !ids.contains($0.key) }
        if kept.count != current.count { byID = kept }
    }

    /// Ajoute les suppressions et oublie celles de plus de 90 jours.
    static func marking(_ ids: Set<UUID>, in current: [UUID: Date], now: Date, retention: TimeInterval = retention) -> [UUID: Date] {
        var marked = current.filter { now.timeIntervalSince($0.value) <= retention }
        for id in ids { marked[id] = now }
        return marked
    }
}
