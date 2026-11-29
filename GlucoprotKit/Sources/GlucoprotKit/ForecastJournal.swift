import Foundation

/// Une prévision du journal : ce que le modèle annonçait quand on a agi, puis ce qui s'est passé.
/// Glycémies en mg/dL (comme `GlucoseReading`, quelle que soit l'unité affichée), doses en U, poids en kg.
/// Gardée dans `glucoprot.json` (clé `forecastJournal`), lisible depuis le Mac comme les sauvegardes.
struct ForecastEntry: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        /// Courbe de glycémie sur 3 h (`GlucoseForecast`), à l'enregistrement d'un repas.
        case glucose
        /// Bolus conseillé et fait, puis les 4 h qui suivent.
        case bolus
        /// Sucre rapide conseillé et pris, glycémie attendue à 1 h, puis les 4 h qui suivent.
        case resugar
        /// Pointillé du poids (`WeightTrend`), comparé à la pesée.
        case weight

        var id: String { rawValue }
    }

    /// Valeur à un horizon : minutes après `createdAt` (pour le poids, jours × 1 440).
    struct Value: Codable, Hashable {
        var minutes: Int
        var value: Double
    }

    /// Données de départ ; absentes quand elles ne concernent pas ce type de prévision.
    struct Inputs: Codable, Hashable {
        /// Glycémie au départ et pente du capteur (mg/dL, mg/dL par min).
        var glucose: Double?
        var trend: Double?
        var carbs: Double?
        var protein: Double?
        var fat: Double?
        var insulinOnBoard: Double?
        var carbsOnBoard: Double?
        /// Réglages au moment de la prévision : ratio (g/U), sensibilité et cible (mg/dL).
        var carbRatio: Double?
        var sensitivity: Double?
        var target: Double?
        var moment: MealMoment?
        var advisedBolus: Double?
        var doneBolus: Double?
        /// Sucre rapide conseillé, en g (resucrage).
        var advisedSugar: Double?
        /// Poids : pesée de départ du pointillé et bilan moyen des jours entre les deux pesées (kcal par jour).
        var startKg: Double?
        var startDate: Date?
        var dailyBalance: Double?
        /// Étiquettes : repas gras ou riche en protéines, alcool dans ce repas ou les 12 h avant,
        /// séance de sport ce jour-là (Santé, rempli le lendemain ; nil sans lecture de l'activité).
        var fatty: Bool?
        var alcohol: Bool?
        var sportDay: Bool?

        init() {}

        /// Champ par champ : une valeur illisible (moment ajouté dans une version future, type changé) n'efface qu'elle.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func field<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
            glucose = field(.glucose)
            trend = field(.trend)
            carbs = field(.carbs)
            protein = field(.protein)
            fat = field(.fat)
            insulinOnBoard = field(.insulinOnBoard)
            carbsOnBoard = field(.carbsOnBoard)
            carbRatio = field(.carbRatio)
            sensitivity = field(.sensitivity)
            target = field(.target)
            moment = field(.moment)
            advisedBolus = field(.advisedBolus)
            doneBolus = field(.doneBolus)
            advisedSugar = field(.advisedSugar)
            startKg = field(.startKg)
            startDate = field(.startDate)
            dailyBalance = field(.dailyBalance)
            fatty = field(.fatty)
            alcohol = field(.alcohol)
            sportDay = field(.sportDay)
        }
    }

    /// Ce qui s'est passé, rempli automatiquement quand les mesures arrivent (`ForecastJournal.completing`).
    struct Outcome: Codable, Hashable {
        /// Mesure du capteur la plus proche de chaque horizon, à 5 min près.
        var actual: [Value]
        /// Horizons passés sans mesure à 5 min près.
        var missing: [Int]
        /// Mesuré − prévu, par horizon : positif, la glycémie (ou le poids) est plus haute que prévu.
        var errors: [Value]
        /// Bolus et resucrage : sur les 4 h qui suivent, en mg/dL, temps dans la cible 70–180 en %.
        var minimum: Double?
        var maximum: Double?
        var timeInRange: Double?
        var hypo: Bool?
        var hyper: Bool?
        var readings: Int?
        /// Vrai quand plus rien ne doit changer.
        var isFinal: Bool
        var completedAt: Date
    }

    var id: UUID
    var kind: Kind
    /// Origine de la prévision : dernière mesure du capteur (glycémie), heure du repas (bolus, resucrage), pesée (poids).
    var createdAt: Date
    /// Dernière modification : à la fusion avec le fichier de l'autre app, la plus récente l'emporte.
    var updatedAt: Date
    var modelVersion: Int
    /// Repas (glycémie, bolus, resucrage) ou pesée (poids) concerné.
    var sourceID: UUID
    var inputs: Inputs
    /// Valeurs annoncées aux horizons comparés.
    var predicted: [Value]
    /// Courbe prévue complète (glycémie, toutes les 15 min), pour le détail.
    var curve: [Value]?
    var outcome: Outcome?

    init(id: UUID = UUID(), kind: Kind, createdAt: Date, updatedAt: Date, modelVersion: Int, sourceID: UUID,
         inputs: Inputs, predicted: [Value], curve: [Value]? = nil, outcome: Outcome? = nil) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.modelVersion = modelVersion
        self.sourceID = sourceID
        self.inputs = inputs
        self.predicted = predicted
        self.curve = curve
        self.outcome = outcome
    }

    /// Lecture tolérante : seuls l'identifiant, le type, la date et la source sont indispensables.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        modelVersion = try container.decodeIfPresent(Int.self, forKey: .modelVersion) ?? 1
        sourceID = try container.decode(UUID.self, forKey: .sourceID)
        inputs = (try? container.decodeIfPresent(Inputs.self, forKey: .inputs)) ?? Inputs()
        predicted = (try? container.decodeIfPresent([Value].self, forKey: .predicted)) ?? []
        curve = try? container.decodeIfPresent([Value].self, forKey: .curve)
        outcome = try? container.decodeIfPresent(Outcome.self, forKey: .outcome)
    }

    /// Écart à un horizon, nil s'il n'est pas (encore) mesuré.
    func error(at minutes: Int) -> Double? {
        outcome?.errors.first { $0.minutes == minutes }?.value
    }
}

/// Mesures du capteur triées une seule fois, cherchées par dichotomie : la complétion et les recalculs groupés
/// restent rapides avec des mois de capteur et un arriéré d'entrées ouvertes.
struct SensorReadings {
    /// Mesures du capteur seulement (pas celles au doigt), par date croissante.
    let readings: [GlucoseReading]

    init(_ readings: [GlucoseReading]) {
        self.readings = readings.filter(\.source.isSensor).sorted { $0.date < $1.date }
    }

    /// Position de la première mesure à `date` ou après.
    private func index(from date: Date) -> Int {
        var low = 0, high = readings.count
        while low < high {
            let mid = (low + high) / 2
            if readings[mid].date < date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Mesures de `start` à `end`, bornes comprises.
    func between(_ start: Date, _ end: Date) -> ArraySlice<GlucoseReading> {
        let first = index(from: start)
        var last = first
        while last < readings.count && readings[last].date <= end { last += 1 }
        return readings[first..<last]
    }

    /// Mesure la plus proche de `date`, à `tolerance` près.
    func nearest(to date: Date, within tolerance: TimeInterval) -> GlucoseReading? {
        between(date.addingTimeInterval(-tolerance), date.addingTimeInterval(tolerance))
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// Enregistrement, complétion et fusion du journal des prévisions. Fonctions pures : le `Store` les applique.
enum ForecastJournal {
    /// Horizons comparés pour la courbe de glycémie, en minutes.
    static let glucoseHorizons = [30, 60, 120, 180]
    /// Bolus et resucrage : la suite est regardée sur 4 h.
    static let outcomeMinutes = 240
    /// Resucrage : glycémie attendue « dans 30 à 60 min », comparée à 1 h.
    static let resugarMinutes = 60
    /// Une mesure compte pour un horizon à 5 min près.
    static let readingTolerance: TimeInterval = 5 * 60
    /// Délai après le dernier horizon avant de clore une entrée : le capteur peut arriver en retard.
    static let settleMinutes = 30.0
    /// Cible du temps dans la plage et seuils d'hypo et d'hyper, en mg/dL.
    static let rangeLow = 70.0
    static let rangeHigh = 180.0
    /// Repas gras ou riche en protéines : ils font monter tard.
    static let fattyFatGrams = 30.0
    static let fattyProteinGrams = 40.0
    /// Alcool pris dans les 12 h avant : il fait baisser la glycémie, surtout la nuit.
    static let alcoholHours = 12.0
    /// Pas de la courbe prévue gardée dans le journal.
    static let curveStepMinutes = 15

    /// Ce que l'écran Repas savait au moment d'agir.
    struct MealContext: Hashable {
        var insulinOnBoard: Double?
        var carbsOnBoard: Double
        /// Bolus conseillé affiché (0 si retenu).
        var advisedBolus: Double
        /// Démarche de resucrage affichée (hypo, ou « Resucrage » coché).
        var resugar: Bool
    }

    // MARK: Enregistrement

    /// Journal après l'enregistrement d'un repas : sa courbe sur 3 h, et son bolus ou son resucrage.
    /// Les entrées déjà là pour ce repas sont mises à jour (mêmes identifiants). `context` nil (repas modifié
    /// après coup) : on reprend celui de l'entrée bolus ou resucrage existante ; sans entrée, rien n'est ajouté.
    static func recording(meal: Meal, context: MealContext?, meals: [Meal], readings: [GlucoseReading],
                          settings: Settings, in entries: [ForecastEntry], now: Date) -> [ForecastEntry] {
        // Seule la dernière heure du capteur sert : inutile de trier des mois de mesures pour un repas.
        let start = meal.date.addingTimeInterval(-forecastReadingsWindow)
        let sensor = SensorReadings(readings.filter { $0.date >= start && $0.date <= meal.date })
        return recording(meal: meal, context: context, meals: meals, sensor: sensor, settings: settings,
                         in: entries, now: now).sorted { $0.createdAt < $1.createdAt }
    }

    /// Mesures et repas qui comptent pour la prévision d'un repas : la dernière heure du capteur (une mesure de
    /// moins de 20 min et la pente sur les 30 min qui la précèdent), et les repas encore actifs (glucides sur 3 h,
    /// insuline sur sa durée d'action : 24 h couvrent tout) ou pris dans les 12 h (alcool).
    private static let forecastReadingsWindow: TimeInterval = 3600
    private static let forecastMealsWindow: TimeInterval = 24 * 3600

    /// `keepsCurve` : seuls les lipides, les protéines, l'alcool, la glycémie saisie ou le moment ont changé.
    /// La courbe, qui n'en dépend pas, est gardée telle qu'elle était au moment du repas, sans être recalculée.
    /// Journal rendu sans être retrié : `recording` public le trie, `syncing` une fois à la fin.
    private static func recording(meal: Meal, context: MealContext?, meals: [Meal], sensor: SensorReadings,
                                  settings: Settings, in entries: [ForecastEntry], now: Date,
                                  keepsCurve: Bool = false) -> [ForecastEntry] {
        guard settings.tracksGlucose else { return entries }
        let existing = entries.filter { $0.sourceID == meal.id && $0.kind != .weight }
        let bolusEntry = existing.first { $0.kind == .bolus }, resugarEntry = existing.first { $0.kind == .resugar }
        let dose = bolusEntry ?? resugarEntry
        // Repas modifié : le bolus conseillé reste celui affiché au moment d'agir, même si le repas est corrigé.
        let inferred = context == nil
        guard !(inferred && existing.isEmpty) else { return entries }
        let context = context ?? MealContext(insulinOnBoard: dose?.inputs.insulinOnBoard, carbsOnBoard: dose?.inputs.carbsOnBoard ?? 0,
                                             advisedBolus: bolusEntry?.inputs.advisedBolus ?? 0, resugar: resugarEntry != nil)

        let unit = settings.glucoseUnit
        let toMgdl = { (value: Double) in value / unit.fromMgdl }
        // La prévision telle qu'elle était au moment du repas : mesures et repas d'avant, ce repas compris.
        let mealsStart = meal.date.addingTimeInterval(-forecastMealsWindow)
        let before = meals.filter { $0.id != meal.id && $0.date <= meal.date && $0.date >= mealsStart } + [meal]
        let keptCurve = keepsCurve ? existing.first { $0.kind == .glucose } : nil
        let forecast = keptCurve != nil ? nil : GlucoseForecast.make(
            readings: Array(sensor.between(meal.date.addingTimeInterval(-forecastReadingsWindow), meal.date)),
            meals: before, settings: settings, now: meal.date)

        var inputs = ForecastEntry.Inputs()
        inputs.glucose = meal.glucose.map(toMgdl) ?? forecast.map { toMgdl($0.startValue) }
        inputs.trend = keptCurve.map(\.inputs.trend) ?? forecast?.trend.map(toMgdl)
        inputs.carbs = meal.carbs
        inputs.protein = meal.protein
        inputs.fat = meal.fat
        inputs.insulinOnBoard = context.insulinOnBoard
        inputs.carbsOnBoard = context.carbsOnBoard
        inputs.carbRatio = settings.carbRatio(at: meal.date)
        inputs.sensitivity = toMgdl(settings.sensitivity)
        inputs.target = toMgdl(settings.targetGlucose)
        inputs.moment = meal.resolvedMoment
        inputs.fatty = (meal.fat ?? 0) >= fattyFatGrams || meal.protein >= fattyProteinGrams
        inputs.alcohol = before.contains {
            $0.alcohol > 0 && $0.date <= meal.date && meal.date.timeIntervalSince($0.date) <= alcoholHours * 3600
        } || meal.alcohol > 0
        inputs.sportDay = existing.first?.inputs.sportDay

        var recorded: [ForecastEntry] = []
        func entry(_ kind: ForecastEntry.Kind, createdAt: Date, version: Int, inputs: ForecastEntry.Inputs,
                   predicted: [ForecastEntry.Value], curve: [ForecastEntry.Value]? = nil) -> ForecastEntry {
            ForecastEntry(id: existing.first { $0.kind == kind }?.id ?? UUID(), kind: kind, createdAt: createdAt, updatedAt: now,
                          modelVersion: version, sourceID: meal.id, inputs: inputs, predicted: predicted, curve: curve)
        }

        if let keptCurve {
            var glucoseInputs = inputs
            glucoseInputs.glucose = keptCurve.inputs.glucose
            recorded.append(entry(.glucose, createdAt: keptCurve.createdAt, version: keptCurve.modelVersion,
                                  inputs: glucoseInputs, predicted: keptCurve.predicted, curve: keptCurve.curve))
        } else if let forecast {
            let points = Dictionary(forecast.points.map { (Int(($0.date.timeIntervalSince(forecast.start) / 60).rounded()), $0.value) },
                                    uniquingKeysWith: { first, _ in first })
            let predicted = glucoseHorizons.compactMap { h in points[h].map { ForecastEntry.Value(minutes: h, value: toMgdl($0)) } }
            let curve = stride(from: 0, through: Int(GlucoseForecast.horizonMinutes), by: curveStepMinutes)
                .compactMap { m in points[m].map { ForecastEntry.Value(minutes: m, value: toMgdl($0)) } }
            var glucoseInputs = inputs
            glucoseInputs.glucose = toMgdl(forecast.startValue)
            recorded.append(entry(.glucose, createdAt: forecast.start, version: GlucoseModel.version,
                                  inputs: glucoseInputs, predicted: predicted, curve: curve))
        }

        if let glucose = meal.glucose {
            let iob = context.insulinOnBoard ?? 0
            var doseInputs = inputs
            if context.resugar {
                var sugarInputs = doseInputs
                sugarInputs.advisedSugar = ResugarPrediction.advice(glucose: glucose, insulinOnBoard: iob, settings: settings, at: meal.date).suggested
                // Bolus fait malgré l'hypo (vrai repas) : il compte dans la glycémie attendue à 1 h.
                let expected = BolusCalculator.predictedGlucose(from: glucose, carbs: meal.carbs, bolus: meal.bolus, insulinOnBoard: iob, settings: settings,
                                                                at: meal.date)
                if meal.carbs > 0 {
                    recorded.append(entry(.resugar, createdAt: meal.date, version: BolusCalculator.version, inputs: sugarInputs,
                                          predicted: expected.map { [.init(minutes: resugarMinutes, value: toMgdl($0))] } ?? []))
                }
            }
            // Un bolus fait est noté, même pris en hypo avec le resucrage.
            if !context.resugar || meal.bolus > 0 {
                doseInputs.advisedBolus = context.advisedBolus
                doseInputs.doneBolus = meal.bolus
                let expected = BolusCalculator.predictedGlucose(from: glucose, carbs: meal.carbs, bolus: meal.bolus, insulinOnBoard: iob, settings: settings,
                                                                at: meal.date)
                recorded.append(entry(.bolus, createdAt: meal.date, version: BolusCalculator.version, inputs: doseInputs,
                                      predicted: expected.map { [.init(minutes: outcomeMinutes, value: toMgdl($0))] } ?? []))
            }
        }

        // Après coup, seules les prévisions déjà notées sont refaites : une entrée supprimée à la main ne revient pas.
        if inferred {
            let kinds = Set(existing.map(\.kind))
            recorded.removeAll { !kinds.contains($0.kind) }
        }
        let kept = entries.filter { !($0.sourceID == meal.id && $0.kind != .weight) }
        return kept + recorded
    }

    /// Repas modifiés ou supprimés (didSet de `Store.meals`) : entrées refaites, ou retirées. `removed` : les
    /// identifiants retirés, à marquer supprimés (`ForecastDeletions`) pour que la fusion ne les reprenne pas.
    static func syncing(_ entries: [ForecastEntry], oldMeals: [Meal], newMeals: [Meal], readings: [GlucoseReading],
                        settings: Settings, now: Date) -> (entries: [ForecastEntry], removed: Set<UUID>) {
        let recordedMeals = Set(entries.filter { $0.kind != .weight }.map(\.sourceID))
        guard !recordedMeals.isEmpty else { return (entries, []) }
        let old = Dictionary(oldMeals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = Set(newMeals.map(\.id))
        var result = entries
        let gone = Set(old.keys).subtracting(current).intersection(recordedMeals)
        var removed = Set(result.filter { gone.contains($0.sourceID) && $0.kind != .weight }.map(\.id))
        result.removeAll { removed.contains($0.id) }
        let changed = newMeals.filter { meal in
            guard recordedMeals.contains(meal.id), let previous = old[meal.id] else { return false }
            return forecastChanged(previous, meal)
        }
        guard !changed.isEmpty || !removed.isEmpty else { return (entries, []) }
        // Capteur trié une fois pour tous les repas modifiés (migration au démarrage, import d'une sauvegarde).
        let sensor = SensorReadings(changed.isEmpty ? [] : readings)
        for meal in changed {
            let previous = old[meal.id]!
            let before = result.filter { $0.sourceID == meal.id }.map(\.id)
            result = recording(meal: meal, context: nil, meals: newMeals, sensor: sensor, settings: settings, in: result,
                               now: now, keepsCurve: !curveChanged(previous, meal))
            // Repas déplacé loin du capteur : sa courbe n'existe plus, elle est retirée comme supprimée.
            let after = Set(result.lazy.filter { $0.sourceID == meal.id }.map(\.id))
            removed.formUnion(before.filter { !after.contains($0) })
        }
        return (result.sorted { $0.createdAt < $1.createdAt }, removed)
    }

    /// Ce qui entre dans les prévisions d'un repas.
    private static func forecastChanged(_ a: Meal, _ b: Meal) -> Bool {
        curveChanged(a, b) || a.protein != b.protein || a.fat != b.fat || a.alcohol != b.alcohol
            || a.glucose != b.glucose || a.resolvedMoment != b.resolvedMoment
    }

    /// Ce qui entre dans la courbe sur 3 h (`GlucoseForecast`) : l'heure, les glucides et le bolus du repas.
    private static func curveChanged(_ a: Meal, _ b: Meal) -> Bool {
        a.date != b.date || a.carbs != b.carbs || a.bolus != b.bolus
    }

    /// Journal après une pesée : le pointillé parti de la pesée précédente, à la date de celle-ci. Une pesée du même
    /// jour corrigée garde son entrée. Rien sans pesée précédente ni profil complet.
    static func recordingWeighIn(_ weighIn: WeightEntry, weights: [WeightEntry], meals: [Meal], settings: Settings,
                                 activeKcal: [Date: Double], in entries: [ForecastEntry], now: Date,
                                 calendar: Calendar = .current) -> [ForecastEntry] {
        let day = calendar.startOfDay(for: weighIn.date)
        let previous = weights.filter { calendar.startOfDay(for: $0.date) < day }.sorted { $0.date < $1.date }
        guard let start = previous.last,
              let predicted = WeightTrend.forecast(entries: previous, meals: meals, settings: settings, activeKcal: activeKcal,
                                                   goal: settings.energyNeeds?.goal ?? 0, now: weighIn.date, calendar: calendar)
                .last(where: { !$0.isProjection })?.points.last
        else { return entries }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start.date), to: day).day ?? 0
        guard days > 0 else { return entries }

        var inputs = ForecastEntry.Inputs()
        inputs.startKg = start.kg
        inputs.startDate = start.date
        inputs.dailyBalance = (predicted.kg - start.kg) * EnergyNeeds.kcalPerKg / Double(days)
        let existing = entries.first { $0.kind == .weight && $0.sourceID == weighIn.id }
        let entry = ForecastEntry(id: existing?.id ?? UUID(), kind: .weight, createdAt: weighIn.date, updatedAt: now,
                                  modelVersion: WeightTrend.version, sourceID: weighIn.id, inputs: inputs,
                                  predicted: [.init(minutes: days * 1440, value: predicted.kg)])
        return (entries.filter { $0.id != existing?.id } + [entry]).sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: Complétion

    /// Remplit les résultats à partir du capteur et des pesées. Les entrées closes ne changent plus ;
    /// `updatedAt` ne bouge que si le résultat change.
    static func completing(_ entries: [ForecastEntry], readings: [GlucoseReading], weights: [WeightEntry], now: Date) -> [ForecastEntry] {
        guard entries.contains(where: { $0.outcome?.isFinal != true }) else { return entries }
        let sensor = SensorReadings(readings)
        return entries.map { entry in
            guard entry.outcome?.isFinal != true else { return entry }
            let outcome = entry.kind == .weight
                ? weightOutcome(entry, weights: weights, now: now)
                : glucoseOutcome(entry, sensor: sensor, now: now)
            guard !sameResult(outcome, entry.outcome) else { return entry }
            var entry = entry
            entry.outcome = outcome
            entry.updatedAt = now
            return entry
        }
    }

    /// Même résultat, à la date de complétion près.
    private static func sameResult(_ a: ForecastEntry.Outcome?, _ b: ForecastEntry.Outcome?) -> Bool {
        guard var a, let b else { return a == nil && b == nil }
        a.completedAt = b.completedAt
        return a == b
    }

    private static func glucoseOutcome(_ entry: ForecastEntry, sensor: SensorReadings, now: Date) -> ForecastEntry.Outcome? {
        let window = entry.kind == .glucose ? nil : outcomeMinutes
        let last = max(entry.predicted.map(\.minutes).max() ?? 0, window ?? 0)
        let end = entry.createdAt.addingTimeInterval(Double(last) * 60)
        // Bolus et resucrage : rien avant la fin des 4 h, une partie de la fenêtre ne dit rien.
        if window != nil && now < end.addingTimeInterval(readingTolerance) { return nil }

        var actual: [ForecastEntry.Value] = [], missing: [Int] = [], errors: [ForecastEntry.Value] = []
        for point in entry.predicted {
            let target = entry.createdAt.addingTimeInterval(Double(point.minutes) * 60)
            guard now >= target.addingTimeInterval(readingTolerance) else { continue }
            if let reading = sensor.nearest(to: target, within: readingTolerance) {
                actual.append(.init(minutes: point.minutes, value: reading.mgdl))
                errors.append(.init(minutes: point.minutes, value: reading.mgdl - point.value))
            } else {
                missing.append(point.minutes)
            }
        }
        var outcome = ForecastEntry.Outcome(actual: actual, missing: missing, errors: errors,
                                            isFinal: now >= end.addingTimeInterval(settleMinutes * 60), completedAt: now)
        if let window {
            let values = sensor.between(entry.createdAt, entry.createdAt.addingTimeInterval(Double(window) * 60)).map(\.mgdl)
            outcome.readings = values.count
            if let low = values.min(), let high = values.max() {
                outcome.minimum = low
                outcome.maximum = high
                outcome.timeInRange = Double(values.filter { $0 >= rangeLow && $0 <= rangeHigh }.count) / Double(values.count) * 100
                outcome.hypo = low < rangeLow
                outcome.hyper = high > rangeHigh
            }
        }
        return actual.isEmpty && missing.isEmpty && window == nil ? nil : outcome
    }

    private static func weightOutcome(_ entry: ForecastEntry, weights: [WeightEntry], now: Date) -> ForecastEntry.Outcome? {
        guard let weighIn = weights.first(where: { $0.id == entry.sourceID }), let predicted = entry.predicted.first else { return nil }
        return ForecastEntry.Outcome(actual: [.init(minutes: predicted.minutes, value: weighIn.kg)], missing: [],
                                     errors: [.init(minutes: predicted.minutes, value: weighIn.kg - predicted.value)],
                                     isFinal: true, completedAt: now)
    }

    /// Séance ce jour-là, d'après l'activité lue dans Santé. Nil (inconnu) quand le jour n'a ni pas, ni énergie
    /// active, ni séance : Santé ne dit pas si la lecture est refusée, elle revient vide, et un jour porté
    /// avec l'iPhone a toujours des pas.
    static func sportTag(_ day: DayActivity) -> Bool? {
        day.isEmpty ? nil : !day.workouts.isEmpty
    }

    /// Étiquette « jour sportif » des entrées de repas, d'après Santé (`sportDays` : début de journée → séance ou non).
    static func taggingSport(_ entries: [ForecastEntry], sportDays: [Date: Bool], calendar: Calendar = .current) -> [ForecastEntry] {
        entries.map { entry in
            guard entry.kind != .weight, entry.inputs.sportDay == nil,
                  let sport = sportDays[calendar.startOfDay(for: entry.createdAt)] else { return entry }
            var entry = entry
            entry.inputs.sportDay = sport
            return entry
        }
    }

    // MARK: Fusion

    /// Réunit le journal de l'app qui écrit (`primary`) et celui du fichier de l'autre app. Une prévision par type et
    /// par repas ou pesée : la version la plus récente (`updatedAt`) l'emporte, `primary` à égalité. `deleted`
    /// (`ForecastDeletions.ids`) : écartées des deux côtés.
    static func merged(_ primary: [ForecastEntry], _ secondary: [ForecastEntry], deleted: Set<UUID>) -> [ForecastEntry] {
        var byKey: [String: ForecastEntry] = [:]
        for entry in primary + secondary where !deleted.contains(entry.id) {
            let key = "\(entry.kind.rawValue)-\(entry.sourceID)"
            if let kept = byKey[key], kept.updatedAt >= entry.updatedAt { continue }
            byKey[key] = entry
        }
        return byKey.values.sorted { $0.createdAt < $1.createdAt }
    }
}

/// Prévisions supprimées (à la main, ou avec leur repas ou leur pesée), gardées dans l'App Group comme les pesées
/// supprimées (`WeightDeletions`) : la fusion avec le fichier de l'autre app ne les fait pas revenir.
enum ForecastDeletions {
    private static let key = "glucoprot.forecasts.deleted"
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

    /// Oubliées après 90 jours, comme les pesées.
    static func markDeleted(_ ids: Set<UUID>, now: Date = .now) {
        guard !ids.isEmpty else { return }
        byID = WeightDeletions.marking(ids, in: byID, now: now)
    }

    /// Prévision restaurée d'une sauvegarde : elle n'est plus supprimée.
    static func unmark(_ ids: Set<UUID>) {
        let current = byID
        let kept = current.filter { !ids.contains($0.key) }
        if kept.count != current.count { byID = kept }
    }
}

// MARK: - Journal dans les données de l'app

extension Store {
    /// Repas enregistré dans l'écran Repas : sa prévision sur 3 h et son bolus ou son resucrage.
    func recordForecasts(for meal: Meal, context: ForecastJournal.MealContext, now: Date = .now) {
        let recorded = ForecastJournal.recording(meal: meal, context: context, meals: meals, readings: glucoseReadings,
                                                 settings: settings, in: forecastJournal, now: now)
        if recorded != forecastJournal { forecastJournal = recorded }
    }

    /// Repas corrigé ou supprimé (didSet de `meals`) : prévisions refaites, ou retirées et marquées supprimées.
    func syncForecasts(oldMeals: [Meal]) {
        let synced = ForecastJournal.syncing(forecastJournal, oldMeals: oldMeals, newMeals: meals, readings: glucoseReadings,
                                             settings: settings, now: .now)
        ForecastDeletions.markDeleted(synced.removed)
        if synced.entries != forecastJournal { forecastJournal = synced.entries }
    }

    /// Au retour dans l'app et au rafraîchissement périodique : résultats remplis avec les nouvelles mesures.
    func completeForecasts(now: Date = .now) {
        let completed = ForecastJournal.completing(forecastJournal, readings: glucoseReadings, weights: weights, now: now)
        if completed != forecastJournal { forecastJournal = completed }
    }

    /// Retirées du journal et retenues dans `ForecastDeletions`, pour que la fusion ne les reprenne pas.
    func deleteForecasts(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        ForecastDeletions.markDeleted(ids)
        forecastJournal.removeAll { ids.contains($0.id) }
    }

    /// Étiquette « jour sportif » d'après les séances de Santé, pour les jours terminés (lecture de l'activité activée).
    /// Seulement les 30 derniers jours : un jour resté inconnu (lecture refusée) n'est pas redemandé indéfiniment.
    func tagSportDays(_ activity: HealthActivity, now: Date = .now) async {
        guard settings.readEnabled else { return }
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: -30, to: today) ?? today
        let days = Set(forecastJournal.filter { $0.kind != .weight && $0.inputs.sportDay == nil && $0.createdAt >= oldest }
            .map { calendar.startOfDay(for: $0.createdAt) })
            .filter { $0 < today }
        guard !days.isEmpty else { return }
        var sport: [Date: Bool] = [:]
        // Jour sans aucune donnée (lecture refusée) : laissé inconnu, redemandé au prochain passage.
        for day in days { sport[day] = ForecastJournal.sportTag(await activity.day(day)) }
        let tagged = ForecastJournal.taggingSport(forecastJournal, sportDays: sport, calendar: calendar)
        if tagged != forecastJournal { forecastJournal = tagged }
    }
}
