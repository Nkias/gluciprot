import Foundation

#if targetEnvironment(simulator)
/// Simulateur seulement : données de Gluciprote représentatives pour vérifier l'aller-retour
/// export → import dans un vrai Loop.
/// Jamais compilé pour un iPhone.
public enum FullBackupSimulator {
    /// Écrit dans l'App Group des repas, aliments, recettes, repas types, pesées, cholestérol, réglages
    /// (Mes îlots, heures des repas), une réponse de Claude avec sa photo, et les identifiants LibreLinkUp.
    public static func seedGluciprote() {
        guard let url = Store.sharedURL else { return }
        let t0 = Date().addingTimeInterval(-6 * 3600)
        var settings = Settings()
        settings.islandLayouts = [IslandLayout(.glucose, .pulse), IslandLayout(.burned, .eaten), IslandLayout(.insulin, .nextMeal)]
        settings.islandLayoutIndex = 2
        settings.mealTimes = ["breakfast": 450, "lunch": 750, "dinner": 1170]
        let lentils = Food(name: "Lentilles corail (simulation)", carbs: 12, protein: 9)
        let bread = Food(name: "Pain de seigle (simulation)", carbs: 45, protein: 8)
        let snapshot = Store.Snapshot(
            foods: [lentils, bread],
            meals: [Meal(date: t0, items: [], glucose: nil, bolus: 3), Meal(date: t0.addingTimeInterval(4 * 3600), items: [], glucose: nil, bolus: 1.5)],
            settings: settings,
            templates: [MealTemplate(name: "Midi lentilles", moment: .lunch, entries: [.init(foodID: lentils.id, quantity: 150, mode: .grams)], kind: .repeatable),
                        MealTemplate(name: "Petit déjeuner", moment: .breakfast, entries: [.init(foodID: bread.id, quantity: 60, mode: .grams)], kind: .favorite)],
            glucoseReadings: [GlucoseReading(date: t0, mgdl: 132, source: .libre)],
            basalOverrides: [],
            lipidResults: [LipidResult(date: t0, total: 1.9, ldl: 1.1, hdl: 0.6, triglycerides: 1.0)],
            weights: [WeightEntry(date: t0, kg: 71.2), WeightEntry(date: t0.addingTimeInterval(86_400), kg: 70.9)])
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(snapshot).write(to: url, options: .atomic)

        let history = url.deletingLastPathComponent().appendingPathComponent("claude-history", isDirectory: true)
        try? FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        var entry = ClaudeEntry(kind: .plate, title: "Assiette de lentilles (simulation)", model: "Sonnet",
                                parts: [ClaudeEntry.Part(title: "Glucides", lines: ["≈ 35 g"])])
        entry.hasImage = true
        try? JSONEncoder().encode([entry]).write(to: history.appendingPathComponent("history.json"), options: .atomic)
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0] + (0..<4096).map { UInt8($0 % 251) } + [0xFF, 0xD9])
        try? photo.write(to: history.appendingPathComponent("\(entry.id.uuidString).jpg"))

        Keychain.set("simulation@example.com", for: LibreService.emailKey)
        Keychain.set("mot-de-passe-simulation", for: LibreService.passwordKey)
    }

    /// Résumé lisible des données de Gluciprote, comparé avant et après l'import.
    public static func summary() -> [String: Any] {
        var result: [String: Any] = [:]
        if let url = Store.sharedURL, let data = try? Data(contentsOf: url),
           let snapshot = try? JSONDecoder().decode(Store.Snapshot.self, from: data) {
            result["aliments"] = snapshot.foods.map(\.name).sorted()
            result["repas"] = snapshot.meals.map { "\(Int($0.date.timeIntervalSince1970)) bolus \($0.bolus)" }.sorted()
            result["repasTypes"] = snapshot.templates.map { "\($0.name) \($0.kind.rawValue)" }.sorted()
            result["pesees"] = snapshot.weights.map(\.kg).sorted()
            result["cholesterol"] = snapshot.lipidResults.compactMap(\.ldl)
            result["mesIlots"] = snapshot.settings.islandLayouts.map { "\($0.left.rawValue)|\($0.right.rawValue)" }
            result["ilotChoisi"] = snapshot.settings.islandLayoutIndex ?? -1
            result["heuresRepas"] = snapshot.settings.mealTimes
            result["fichierSHA256"] = FullBackup.sha256(data)
        }
        if let history = Store.sharedURL?.deletingLastPathComponent().appendingPathComponent("claude-history"),
           let entries = try? JSONDecoder().decode([ClaudeEntry].self, from: Data(contentsOf: history.appendingPathComponent("history.json"))) {
            result["claude"] = entries.map(\.title)
            result["claudePhotos"] = entries.filter(\.hasImage).compactMap { entry in
                (try? Data(contentsOf: history.appendingPathComponent("\(entry.id.uuidString).jpg"))).map { FullBackup.sha256($0) }
            }
        }
        result["libreEmail"] = Keychain.get(LibreService.emailKey) ?? ""
        result["librePasswordPresent"] = !(Keychain.get(LibreService.passwordKey) ?? "").isEmpty
        result["appGroup"] = AppGroup.identifier
        return result
    }
}
#endif
