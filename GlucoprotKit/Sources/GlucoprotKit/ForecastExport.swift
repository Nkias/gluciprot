import Foundation

/// Export du journal des prévisions : JSON documenté (schéma en tête du fichier), CSV à plat pour un tableur,
/// et demande à Claude par l'analyse existante (`AnalysisActionsView`).
enum ForecastExport {
    /// Description des champs, recopiée en tête de chaque export JSON.
    static let schema: [String: String] = [
        "_": "Journal des prévisions de Gluciprote : ce que le modèle annonçait quand on a agi, puis ce qui a été mesuré. Glycémies en mg/dL quelle que soit l'unité affichée, doses en U, glucides, protéines et lipides en g, poids en kg, dates ISO 8601.",
        "id": "Identifiant de la prévision.",
        "kind": "glucose : courbe de glycémie sur 3 h à l'enregistrement d'un repas ; bolus : dose conseillée et faite, puis les 4 h qui suivent ; resugar : sucre conseillé et pris, glycémie attendue à 1 h, puis les 4 h qui suivent ; weight : poids prévu par le pointillé depuis la pesée précédente, comparé à la pesée.",
        "createdAt": "Origine de la prévision : dernière mesure du capteur (glucose), heure du repas (bolus, resugar), pesée (weight).",
        "updatedAt": "Dernière modification (complétion, repas corrigé).",
        "modelVersion": "Version du modèle (GlucoseModel, BolusCalculator ou WeightTrend) qui a fait la prévision.",
        "sourceID": "Repas ou pesée concerné.",
        "inputs": "Données de départ : glucose (mg/dL) et trend (mg/dL par min), carbs, protein, fat, insulinOnBoard, carbsOnBoard, carbRatio (g/U), sensitivity et target (mg/dL), moment, advisedBolus, doneBolus, advisedSugar (g) ; poids : startKg, startDate, dailyBalance (kcal par jour) ; étiquettes fatty (lipides ≥ 30 g ou protéines ≥ 40 g), alcohol (alcool dans le repas ou les 12 h avant), sportDay (séance dans Santé ce jour-là).",
        "predicted": "Valeurs annoncées : minutes après createdAt (poids : jours × 1 440) et valeur.",
        "curve": "Courbe de glycémie prévue toutes les 15 min (glucose).",
        "outcome": "Mesures : actual (capteur le plus proche de chaque horizon, à 5 min près), missing (horizons sans mesure), errors (mesuré − prévu : positif = plus haut que prévu), minimum, maximum, timeInRange (% du temps entre 70 et 180 mg/dL), hypo (< 70), hyper (> 180) et readings sur les 4 h (bolus, resugar), isFinal, completedAt.",
    ]

    private struct Document: Encodable {
        let schema: [String: String]
        let exportedAt: Date
        let filter: String
        let displayUnit: String
        let models: [String: Double]
        let biasByHorizonMgdl: [String: Double]
        let entries: [ForecastEntry]

        enum CodingKeys: String, CodingKey {
            case schema = "_schema", exportedAt, filter, displayUnit, models, biasByHorizonMgdl, entries
        }
    }

    /// Paramètres du modèle de prévision de Gluciprote (pas les réglages de Loop), avec leurs versions.
    static func models(_ settings: Settings) -> [String: Double] {
        [
            "glucoseModelVersion": Double(GlucoseModel.version),
            "bolusModelVersion": Double(BolusCalculator.version),
            "weightModelVersion": Double(WeightTrend.version),
            "carbAbsorptionMinutes": GlucoseModel.carbAbsorptionMinutes,
            "insulinPeakMinutes": settings.insulinCurve(at: .now).peak / 60,
            "momentumMinutes": GlucoseForecast.momentumMinutes,
            "insulinDurationHours": settings.insulinDurationHours,
            "kcalPerKg": EnergyNeeds.kcalPerKg,
        ]
    }

    static func json(_ entries: [ForecastEntry], settings: Settings, filter: String = "", now: Date = .now) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let bias = ForecastStats.glucoseBiasByHorizon(entries)
        return try encoder.encode(Document(
            schema: schema, exportedAt: now, filter: filter, displayUnit: settings.glucoseUnit.label, models: models(settings),
            biasByHorizonMgdl: Dictionary(uniqueKeysWithValues: bias.map { ("\($0.key)", ($0.value * 10).rounded() / 10) }),
            entries: entries))
    }

    /// Une ligne par prévision, séparateur virgule et point décimal.
    static func csv(_ entries: [ForecastEntry]) -> String {
        let horizons = ForecastJournal.glucoseHorizons + [ForecastJournal.outcomeMinutes]
        let header = ["id", "kind", "createdAt", "modelVersion", "moment", "carbs", "protein", "fat", "fatty", "alcohol", "sportDay",
                      "glucoseStart", "trend", "insulinOnBoard", "carbsOnBoard", "advisedBolus", "doneBolus", "advisedSugar"]
            + horizons.flatMap { ["predicted_\($0)", "actual_\($0)", "error_\($0)"] }
            + ["min_4h", "max_4h", "timeInRange_4h", "hypo", "hyper", "missing", "startKg", "days", "predictedKg", "actualKg", "errorKg", "isFinal"]
        let iso = ISO8601DateFormatter()
        func number(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "" }
        func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "" }
        let rows = entries.map { entry -> String in
            let i = entry.inputs, o = entry.outcome
            let value = { (list: [ForecastEntry.Value]?, minutes: Int) in list?.first { $0.minutes == minutes }?.value }
            let weight = entry.kind == .weight
            var fields = [entry.id.uuidString, entry.kind.rawValue, iso.string(from: entry.createdAt), "\(entry.modelVersion)",
                          i.moment?.rawValue ?? "", number(i.carbs), number(i.protein), number(i.fat), flag(i.fatty), flag(i.alcohol),
                          flag(i.sportDay), number(i.glucose), number(i.trend), number(i.insulinOnBoard), number(i.carbsOnBoard),
                          number(i.advisedBolus), number(i.doneBolus), number(i.advisedSugar)]
            for h in horizons {
                fields += weight ? ["", "", ""] : [number(value(entry.predicted, h)), number(value(o?.actual, h)), number(value(o?.errors, h))]
            }
            fields += [number(o?.minimum), number(o?.maximum), number(o?.timeInRange), flag(o?.hypo), flag(o?.hyper),
                       (o?.missing ?? []).map(String.init).joined(separator: " "), number(i.startKg),
                       weight ? entry.predicted.first.map { "\($0.minutes / 1440)" } ?? "" : "",
                       weight ? number(entry.predicted.first?.value) : "", weight ? number(o?.actual.first?.value) : "",
                       weight ? number(o?.errors.first?.value) : "", flag(o?.isFinal)]
            return fields.joined(separator: ",")
        }
        return ([header.joined(separator: ",")] + rows).joined(separator: "\n") + "\n"
    }

    /// Dossier des fichiers d'export, dans le dossier temporaire : des données de santé, vidé à chaque export
    /// et après le partage (`cleanUp`).
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Gluciprote-previsions", isDirectory: true)
    }

    /// JSON et CSV complets (courbes comprises), écrits au toucher du bouton d'export pour la feuille de partage.
    /// Les fichiers d'un export précédent sont supprimés.
    static func files(_ entries: [ForecastEntry], settings: Settings, filter: String, name: String) -> [URL] {
        cleanUp()
        let date = Date.now.formatted(.iso8601.year().month().day())
        let base = "Gluciprote-\(name)-\(date)"
        let jsonURL = directory.appendingPathComponent("\(base).json"), csvURL = directory.appendingPathComponent("\(base).csv")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try json(entries, settings: settings, filter: filter).write(to: jsonURL, options: .atomic)
            try csv(entries).write(to: csvURL, atomically: true, encoding: .utf8)
            return [jsonURL, csvURL]
        } catch {
            return []
        }
    }

    /// Fichiers d'export supprimés : partage terminé ou écran quitté.
    static func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Claude

    /// Demande à Claude : au plus 40 prévisions détaillées, sans leur courbe, et au plus 100 Ko de données
    /// (environ 30 000 jetons). Le reste du groupe filtré n'est envoyé que résumé (statistiques par type,
    /// par horizon et par contexte) ; le fichier exporté, lui, garde tout.
    static let claudeEntryLimit = 40
    static let claudeSizeLimit = 100_000

    /// Prévisions détaillées envoyées : la moitié les plus récentes, l'autre les plus grands écarts mesurés.
    static func claudeSample(_ entries: [ForecastEntry], limit: Int = claudeEntryLimit) -> [ForecastEntry] {
        guard entries.count > limit else { return entries }
        let recent = entries.sorted { $0.createdAt > $1.createdAt }.prefix(limit / 2)
        let ids = Set(recent.map(\.id))
        // Écart maximal de chaque entrée restante (-1 sans résultat), triées de la pire à la meilleure.
        var scored: [(entry: ForecastEntry, error: Double)] = []
        for entry in entries where !ids.contains(entry.id) {
            let errors: [Double] = entry.outcome?.errors.map { abs($0.value) } ?? []
            scored.append((entry, errors.max() ?? -1))
        }
        scored.sort { $0.error > $1.error }
        let worst: [ForecastEntry] = scored.prefix(limit - recent.count).map { $0.entry }
        let merged: [ForecastEntry] = Array(recent) + worst
        return merged.sorted { $0.createdAt < $1.createdAt }
    }

    private struct RoundedHorizon: Encodable {
        let minutes: Int, count: Int, meanAbsoluteError: Double, bias: Double

        init(_ h: HorizonStats) {
            minutes = h.minutes
            count = h.count
            meanAbsoluteError = (h.meanAbsoluteError * 10).rounded() / 10
            bias = (h.bias * 10).rounded() / 10
        }
    }

    private struct KindSummary: Encodable {
        let kind: String, count: Int, horizons: [RoundedHorizon]
        let outcomes: Int?, meanTimeInRange: Double?, hypos: Int?, hypers: Int?, doseGap: Double?
    }

    private struct ContextSummary: Encodable {
        let label: String, horizon: RoundedHorizon
    }

    private struct ClaudeDocument: Encodable {
        let schema: [String: String]
        let filter: String
        let displayUnit: String
        let models: [String: Double]
        let totalEntries: Int
        let stats: [KindSummary]
        let glucoseAt2hByContext: [ContextSummary]
        let entries: [ForecastEntry]

        enum CodingKeys: String, CodingKey {
            case schema = "_schema", filter, displayUnit, models, totalEntries, stats, glucoseAt2hByContext, entries
        }
    }

    private static func claudeData(_ entries: [ForecastEntry], sample: [ForecastEntry], filter: String, settings: Settings) -> [String: Any] {
        var schema = schema
        schema["curve"] = nil
        schema["stats"] = "Bilan de toutes les prévisions du groupe filtré, par type : count, horizons (minutes, count, meanAbsoluteError et bias en mg/dL, ou en kg pour le poids : minutes 0 = à la pesée), outcomes, meanTimeInRange (%), hypos, hypers et doseGap (dose faite − conseillée, U) sur les fenêtres de 4 h mesurées."
        schema["glucoseAt2hByContext"] = "Glycémie à 2 h selon le contexte (moment, repas gras, sport, alcool), sur tout le groupe filtré."
        schema["entries"] = "Échantillon de \(sample.count) prévisions sur \(entries.count) : les plus récentes et celles aux plus grands écarts, sans leur courbe. Les statistiques portent sur toutes."
        let stats = ForecastEntry.Kind.allCases.map { ForecastStats.stats($0, entries) }.filter { $0.count > 0 }.map { k in
            let dose = k.kind == .bolus || k.kind == .resugar
            return KindSummary(kind: k.kind.rawValue, count: k.count, horizons: k.horizons.map(RoundedHorizon.init),
                               outcomes: dose ? k.outcomes : nil, meanTimeInRange: k.meanTimeInRange.map { $0.rounded() },
                               hypos: dose ? k.hypos : nil, hypers: dose ? k.hypers : nil,
                               doseGap: k.doseGap.map { ($0 * 100).rounded() / 100 })
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let document = ClaudeDocument(
            schema: schema, filter: filter, displayUnit: settings.glucoseUnit.label, models: models(settings),
            totalEntries: entries.count, stats: stats,
            glucoseAt2hByContext: ForecastStats.contexts(entries).map { ContextSummary(label: $0.label, horizon: RoundedHorizon($0.stats)) },
            entries: sample.map { var entry = $0; entry.curve = nil; return entry })
        return (try? encoder.encode(document))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Demande à Claude (ou export pour une autre IA) sur le groupe filtré.
    static func request(_ entries: [ForecastEntry], filter: String, settings: Settings) -> AnalysisRequest {
        var sample = claudeSample(entries)
        var data = claudeData(entries, sample: sample, filter: filter, settings: settings)
        // Entrées exceptionnellement longues : l'échantillon est réduit jusqu'à tenir dans la limite.
        while !sample.isEmpty, AnalysisRequest(title: "", instructions: "", rules: "", data: data, contents: []).dataJSON.utf8.count > claudeSizeLimit {
            sample = claudeSample(sample, limit: sample.count / 2)
            data = claudeData(entries, sample: sample, filter: filter, settings: settings)
        }
        let size = AnalysisRequest(title: "", instructions: "", rules: "", data: data, contents: []).dataJSON.utf8.count
        let counts = ForecastEntry.Kind.allCases.compactMap { kind -> String? in
            let n = entries.filter { $0.kind == kind }.count
            return n > 0 ? "\(n) \(ForecastStats.title(kind).lowercased())" : nil
        }
        let instructions = """
            Voici le journal des prévisions de mon application (\(filter)) : pour chaque prévision, ce que le modèle \
            annonçait quand j'ai agi (repas, bolus, resucrage, pesée), puis ce que le capteur ou la balance a mesuré. \
            Les statistiques (stats, glucoseAt2hByContext) portent sur les \(entries.count) prévisions ; seul un \
            échantillon de \(sample.count) est détaillé (entries). Les glycémies du fichier sont en mg/dL ; réponds en \(settings.glucoseUnit.label).

            Organise ta réponse ainsi :
            1. En bref : la fiabilité de chaque type de prévision, avec l'écart moyen et le biais à chaque horizon.
            2. Les biais : quand le modèle se trompe le plus (moment de la journée, repas gras ou riches en protéines, \
            jour sportif, alcool, glycémie de départ, insuline active).
            3. Leurs causes probables.
            4. Des réglages du modèle de prévision de Gluciprote à proposer (durée d'absorption des glucides, part des \
            protéines et des lipides, pic de l'insuline, correctif selon l'activité), chacun chiffré d'après ces données : \
            « avec ce réglage, l'écart moyen à 2 h passerait de 22 à 14 mg/dL ». Je validerai moi-même chaque réglage.
            5. Ce qui serait à montrer à mon équipe médicale.

            Règles absolues : ne propose jamais de changer les réglages de thérapie de Loop (ratio, sensibilité, basale, \
            cibles) ; si un écart persistant les met en cause, signale-le seulement, « à voir avec ton équipe médicale », \
            chiffres à l'appui. Ne conseille jamais de changer de patch (cathéter de la pompe) avant de dormir.
            """
        return AnalysisRequest(
            title: "Fiabilité des prévisions",
            instructions: instructions,
            rules: AnalysisBuilder.rules(settings),
            data: data,
            contents: [
                "\(entries.count) prévisions" + (counts.isEmpty ? "" : " : " + counts.joined(separator: ", ")),
                "Leur bilan : écart moyen et biais par type, par horizon et par contexte",
                "\(sample.count) prévisions détaillées sur \(entries.count) (les plus récentes et les plus grands écarts), sans les courbes",
                "Les paramètres du modèle de prévision",
                "Environ \(max(size / 1000, 1)) Ko de données, au plus \(claudeSizeLimit / 1000) Ko ; l'export JSON garde tout",
            ]
        )
    }
}
