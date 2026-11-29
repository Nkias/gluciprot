import Foundation

/// Comparaison des prévisions (Autre › Prévision › Comparaison) : Gluciprote, v2, Trio et Loop, à +30, +60
/// et +120 min, contre les mesures du capteur une fois connues.
///
/// - Gluciprote, v2 et Trio sont recalculés toutes les 5 min sur l'historique du capteur et des repas : mêmes
///   calculs que l'écran au même instant (un repas saisi après coup avec une heure passée compte toutefois dès
///   cette heure-là).
/// - Loop ne peut pas être recalculé : sa prévision réelle (celle de son widget, `StatusExtensionContext`, lue dans
///   l'App Group partagé) est notée à chaque vérification des alertes (`LoopForecastLog`). Elle n'existe que sur
///   l'iPhone d'André, où Loop tourne.
/// - Alertes : celles de chaque algorithme (Trio : la règle réglée sur le backtest, pour comparer seulement).
///   Vraie si le capteur passe sous 70 (hypo) ou au-dessus de 250 (hyper) dans les 3 h. Les alertes à moins de
///   30 min d'écart forment un seul épisode, comme dans le backtest.
enum ForecastComparison {
    enum Source: String, Codable, CaseIterable, Identifiable {
        case custom, v2, trio, loop
        var id: String { rawValue }
        var label: String {
            switch self {
            case .custom: "Gluciprote"
            case .v2: "v2"
            case .trio: "Trio"
            case .loop: "Loop"
            }
        }
    }

    /// Une prévision notée : valeurs à +30, +60 et +120 min (mg/dL), alertes.
    struct Sample: Codable, Hashable {
        var source: Source
        /// Dernière mesure du capteur (Loop : début de sa courbe).
        var date: Date
        var start: Double
        var predicted: [Int: Double]
        var hypo: Bool
        var hyper: Bool
    }

    /// Horizons notés (min). +4 h et +6 h depuis le 16/11/2026 : Trio s'arrête à 4 h, v2 à 3 h.
    static let horizons = [30, 60, 120, 240, 360]
    /// Horizons communs à tous les algorithmes : le verdict du plus juste ne compare que ceux-là.
    static let commonHorizons = [30, 60, 120]
    static let step: TimeInterval = 300
    static let alertWindow: TimeInterval = 3 * 3600
    static let episodeGap: TimeInterval = 30 * 60

    /// Gluciprote, v2 et Trio toutes les 5 min de `start` à `end`, à partir des mesures et des repas.
    static func samples(readings: [GlucoseReading], meals: [Meal], settings: Settings, from start: Date, to end: Date) -> [Sample] {
        let sensor = readings.filter(\.source.isSensor).sorted { $0.date < $1.date }
        let sortedMeals = meals.sorted { $0.date < $1.date }
        let mgdl = settings.glucoseUnit.fromMgdl
        var out: [Sample] = []
        var previousTrioLow = false, previousDate: Date?
        var t = start
        var low = 0, high = 0
        while t <= end {
            // Mesures des 14 dernières heures (oref regarde 6 h de glucides et l'insuline de la veille au soir).
            while low < sensor.count && sensor[low].date < t.addingTimeInterval(-14 * 3600) { low += 1 }
            while high < sensor.count && sensor[high].date <= t { high += 1 }
            let window = Array(sensor[low..<high])
            let mealWindow = sortedMeals.filter { $0.date <= t && $0.date >= t.addingTimeInterval(-24 * 3600) }
            if let last = window.last, t.timeIntervalSince(last.date) < 20 * 60 {
                let value = { (points: [GlucoseForecast.Point], h: Int) in points.first { Int(($0.date.timeIntervalSince(last.date) / 60).rounded()) == h }.map { $0.value / mgdl } }
                for algorithm in [ForecastAlgorithm.custom, .v2] {
                    if let f = GlucoseForecast.make(readings: window, meals: mealWindow, settings: settings, now: t, algorithm: algorithm) {
                        let kinds = f.alerts.map(\.kind)
                        var predicted = Dictionary(uniqueKeysWithValues: horizons.compactMap { h in value(f.points, h).map { (h, $0) } })
                        if algorithm == .custom {
                            // Gluciprote à +4 h et +6 h : sa courbe longue (la carte s'arrête à 3 h).
                            let t0 = last.date.timeIntervalSinceReferenceDate
                            let entries = CustomForecast.entries(mealWindow, start: t0, now: t.timeIntervalSinceReferenceDate)
                            let long = CustomForecast.predict(
                                start: t0, glucose: last.mgdl, meals: entries.meals, doses: entries.doses,
                                history: window.suffix(60).map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
                                curve: { settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: $0)) }, horizon: 360).points
                            for h in horizons where predicted[h] == nil && h / 5 < long.count { predicted[h] = long[h / 5] }
                        }
                        out.append(Sample(source: algorithm == .custom ? .custom : .v2, date: f.start, start: f.startValue / mgdl,
                                          predicted: predicted,
                                          hypo: kinds.contains(.hypo), hyper: kinds.contains(.hyper)))
                    }
                }
                // Trio : le calcul précédent (5 min avant) sert de second calcul pour le risque d'hypo.
                if let r = TrioForecast.run(sensor: window, meals: mealWindow, settings: settings, at: t) {
                    let lowNow = TrioForecast.isLowRisk(r)
                    let consecutive = previousDate.map { t.timeIntervalSince($0) <= 600 } ?? false
                    let curves = [r.iob, r.zt] + (r.showsCOB ? [r.cob] : []) + (r.showsUAM ? [r.uam] : [])
                    out.append(Sample(source: .trio, date: last.date, start: last.mgdl,
                                      predicted: Dictionary(uniqueKeysWithValues: horizons.filter { $0 / 5 < r.blend.count }.map { ($0, r.blend[$0 / 5]) }),
                                      hypo: lowNow && previousTrioLow && consecutive,
                                      hyper: curves.allSatisfy { $0[1...36].contains { $0 > GlucoseForecast.hyperMgdl } }))
                    previousTrioLow = lowNow
                    previousDate = t
                }
            }
            t = t.addingTimeInterval(step)
        }
        return out
    }

    struct Stats: Hashable {
        /// Erreur absolue moyenne (mg/dL) et nombre de prévisions mesurées, par horizon.
        var mae: [Int: Double] = [:]
        var count: [Int: Int] = [:]
        /// Épisodes d'alerte confirmés ou non par le capteur (en attente exclus).
        var hypoTrue = 0, hypoFalse = 0, hyperTrue = 0, hyperFalse = 0
        var samples = 0
    }

    /// Statistiques par algorithme pour les prévisions faites entre `start` et `end`.
    static func stats(_ samples: [Sample], readings: [GlucoseReading], from start: Date, to end: Date, now: Date) -> [Source: Stats] {
        let sensor = SensorReadings(readings)
        var result: [Source: Stats] = [:]
        for source in Source.allCases {
            let mine = samples.filter { $0.source == source && $0.date >= start && $0.date <= end }.sorted { $0.date < $1.date }
            guard !mine.isEmpty else { continue }
            var stats = Stats(samples: mine.count)
            for h in horizons {
                let errors = mine.compactMap { s -> Double? in
                    guard let p = s.predicted[h], let actual = sensor.nearest(to: s.date.addingTimeInterval(Double(h) * 60), within: 300) else { return nil }
                    return abs(actual.mgdl - p)
                }
                stats.count[h] = errors.count
                if !errors.isEmpty { stats.mae[h] = errors.reduce(0, +) / Double(errors.count) }
            }
            let hypo = episodes(mine.filter(\.hypo), sensor: sensor, now: now) { $0 < 70 }
            let hyper = episodes(mine.filter(\.hyper), sensor: sensor, now: now) { $0 > 250 }
            (stats.hypoTrue, stats.hypoFalse) = hypo
            (stats.hyperTrue, stats.hyperFalse) = hyper
            result[source] = stats
        }
        return result
    }

    /// Épisodes (alertes à moins de 30 min d'écart) vrais et faux ; un épisode encore indécis n'est pas compté.
    private static func episodes(_ alerts: [Sample], sensor: SensorReadings, now: Date, crosses: (Double) -> Bool) -> (Int, Int) {
        var groups: [[Sample]] = []
        for a in alerts {
            if let last = groups.last?.last, a.date.timeIntervalSince(last.date) <= episodeGap { groups[groups.count - 1].append(a) }
            else { groups.append([a]) }
        }
        var yes = 0, no = 0
        for group in groups {
            let confirmed = group.contains { s in
                sensor.between(s.date.addingTimeInterval(1), s.date.addingTimeInterval(alertWindow)).contains { crosses($0.mgdl) }
            }
            if confirmed { yes += 1 }
            else if let last = group.last, now.timeIntervalSince(last.date) >= alertWindow { no += 1 }
        }
        return (yes, no)
    }
}

/// Prévisions réelles de Loop, notées pour la comparaison. Loop écrit sa courbe dans l'App Group partagé
/// (`com.loopkit.Loop.StatusExtensionContext`, lu par son widget) ; Gluciprote la lit, sans rien écrire chez Loop.
enum LoopForecastLog {
    static let contextKey = "com.loopkit.Loop.StatusExtensionContext"
    static let logKey = "forecastComparison.loop"
    static let keptDays = 8.0

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }

    /// Courbe complète calculée par Loop lui-même (environ 4 h), en mg/dL ; nil si Loop ne tourne pas sur cet
    /// iPhone (ou n'a pas encore calculé).
    static func curve(from context: [String: Any]? = defaults?.dictionary(forKey: contextKey))
        -> (start: Date, interval: TimeInterval, mgdl: [Double])? {
        guard let predicted = context?["predictedGlucose"] as? [String: Any],
              let values = predicted["values"] as? [Double], !values.isEmpty,
              let startDate = predicted["startDate"] as? Date,
              let interval = predicted["interval"] as? TimeInterval, interval > 0 else { return nil }
        let unit = predicted["unit"] as? String ?? "mg/dL"
        let factor = unit.contains("mmol") ? 18.0156 : 1
        return (startDate, interval, values.map { $0 * factor })
    }

    /// Prévision actuelle de Loop, nil si Loop ne tourne pas sur cet iPhone (ou n'a pas encore calculé).
    static func current(from context: [String: Any]? = defaults?.dictionary(forKey: contextKey)) -> ForecastComparison.Sample? {
        guard let (startDate, interval, mgdl) = curve(from: context), let first = mgdl.first else { return nil }
        let value = { (minutes: Double) -> Double? in
            let x = minutes * 60 / interval
            let i = Int(x.rounded(.down))
            guard i + 1 < mgdl.count else { return i < mgdl.count && x == Double(i) ? mgdl[i] : nil }
            return mgdl[i] + (mgdl[i + 1] - mgdl[i]) * (x - Double(i))
        }
        let within = mgdl.prefix(Int(ForecastComparison.alertWindow / interval) + 1).dropFirst()
        return ForecastComparison.Sample(
            source: .loop, date: startDate, start: first,
            predicted: Dictionary(uniqueKeysWithValues: ForecastComparison.horizons.compactMap { h in value(Double(h)).map { (h, $0) } }),
            hypo: first >= 70 && within.contains { $0 < 70 },
            hyper: within.contains { $0 > 250 })
    }

    static var samples: [ForecastComparison.Sample] {
        guard let data = defaults?.data(forKey: logKey),
              let decoded = try? JSONDecoder().decode([ForecastComparison.Sample].self, from: data) else { return [] }
        return decoded
    }

    /// Note la prévision actuelle de Loop (une seule fois par courbe), et oublie celles de plus de 8 jours.
    @discardableResult
    static func record(now: Date = .now) -> Bool {
        guard let sample = current() else { return false }
        var all = samples
        guard !all.contains(where: { $0.date == sample.date }) else { return true }
        all.append(sample)
        all.removeAll { now.timeIntervalSince($0.date) > keptDays * 86400 }
        if let data = try? JSONEncoder().encode(all) { defaults?.set(data, forKey: logKey) }
        return true
    }

    /// Loop tourne sur cet iPhone (sa prévision est lisible).
    static var isAvailable: Bool { current() != nil }
}
