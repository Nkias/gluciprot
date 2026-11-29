import Foundation

/// Modèle de glycémie sans IA, calculé sur l'iPhone : l'insuline des bolus suit la courbe d'un
/// analogue rapide, les glucides s'absorbent en 3 h, surtout vers 1 h 30. La basale est supposée équilibrée.
/// Ce modèle sert à la prévision principale sur 3 h (v2, `GlucoseForecast`), à l'analyse des repas
/// et au délai avant de manger.
/// Tout est exprimé dans l'unité de glycémie choisie (la sensibilité et la cible le sont déjà).
enum GlucoseModel {
    /// Version du modèle, notée dans chaque prévision du journal (`ForecastJournal`) : à augmenter à chaque
    /// changement de réglage du modèle, pour comparer les prévisions d'avant et d'après.
    /// 4 : prévision principale au choix (`Settings.forecastAlgorithm`, v2 par défaut, sans bande ni scénario bas) ;
    ///     Trio (oref1) affiché à part, sans alerte.
    /// 3 : algorithme de Loop (`LoopForecast`), bande d'incertitude, hypo aussi sur la courbe de prudence v2.
    /// 2 : absorption des glucides observée sur le capteur, élan sur 15 min (1 : courbe fixe, élan sur 30 min).
    static let version = 4
    /// Durée d'absorption des glucides d'un repas.
    static let carbAbsorptionMinutes = 180.0
    /// Un repas qui s'absorbe plus lentement que prévu peut durer jusqu'à 1,5 fois plus longtemps, comme dans Loop.
    static let carbAbsorptionOverrun = 1.5
    /// Part d'une dose encore active `minutes` après l'injection (1 au moment de l'injection et pendant le délai,
    /// 0 à la fin), avec la courbe en vigueur à la date de la dose (`Settings.insulinCurve(at:)`), celle de Loop.
    static func insulinRemaining(_ minutes: Double, curve: LoopForecast.InsulinCurve) -> Double {
        curve.remaining(minutes * 60)
    }

    /// Part des glucides déjà absorbée `minutes` après le repas. Courbe « parabolique » de Loop :
    /// l'absorption accélère, culmine à mi-parcours puis ralentit. Avec une absorption régulière,
    /// le pic prévu arrivait vers 3 h 20 ; sur les repas d'André, il arrive en médiane vers 1 h 30.
    static func carbsAbsorbed(_ minutes: Double) -> Double {
        let x = min(max(minutes / carbAbsorptionMinutes, 0), 1)
        return x < 0.5 ? 2 * x * x : -1 + 4 * x * (1 - x / 2)
    }

    /// Insuline encore active à `date` (bolus déjà faits). `deletedMeals` : repas supprimés dans Gluciprote
    /// (`LoopMealLog`) ; leur bolus a été injecté et reste actif. Un repas encore dans le journal n'est compté qu'une fois.
    static func insulinOnBoard(meals: [Meal], deletedMeals: [UUID: DeletedMeal] = [:], at date: Date, settings: Settings) -> Double {
        let inJournal = Set(meals.map(\.id))
        let doses = meals.map { (date: $0.date, units: $0.bolus) }
            + deletedMeals.filter { !inJournal.contains($0.key) }.values.map { (date: $0.mealDate, units: $0.bolus) }
        return doses.filter { $0.date <= date }.reduce(0) { total, dose in
            total + dose.units * insulinRemaining(date.timeIntervalSince(dose.date) / 60, curve: settings.insulinCurve(at: dose.date))
        }
    }

    /// Glucides pas encore absorbés à `date` (repas déjà pris).
    static func carbsOnBoard(meals: [Meal], at date: Date) -> Double {
        meals.filter { $0.date <= date }.reduce(0) { total, meal in
            total + meal.carbs * (1 - carbsAbsorbed(date.timeIntervalSince(meal.date) / 60))
        }
    }

    /// Insuline qui couvre encore les glucides en cours d'absorption : chaque repas avec le ratio de son heure,
    /// comme Loop (un ratio nul ne couvre rien, la déduction reste du côté de la prudence).
    static func carbsOnBoardInsulin(meals: [Meal], at date: Date, settings: Settings) -> Double {
        meals.filter { $0.date <= date }.reduce(0) { total, meal in
            let ratio = settings.carbRatio(at: meal.date)
            guard ratio > 0 else { return total }
            return total + meal.carbs * (1 - carbsAbsorbed(date.timeIntervalSince(meal.date) / 60)) / ratio
        }
    }

    /// Variation attendue entre deux instants : glucides absorbés moins insuline agissante.
    static func effect(of meals: [Meal], from start: Date, to end: Date, settings: Settings) -> Double {
        guard settings.carbRatiosArePositive, settings.sensitivity > 0, end > start else { return 0 }
        return meals.reduce(0) { total, meal in
            let m0 = start.timeIntervalSince(meal.date) / 60, m1 = end.timeIntervalSince(meal.date) / 60
            let carbs = meal.carbs * (carbsAbsorbed(m1) - carbsAbsorbed(m0))
            let curve = settings.insulinCurve(at: meal.date)
            let insulin = meal.bolus * (insulinRemaining(m0, curve: curve) - insulinRemaining(m1, curve: curve))
            // Chaque repas avec le ratio de son heure (plages horaires, comme Loop).
            return total + carbs / settings.carbRatio(at: meal.date) * settings.sensitivity - insulin * settings.sensitivity
        }
    }

    /// Effet de l'insuline seule entre deux instants (négatif : fait baisser).
    static func insulinEffect(of meals: [Meal], from start: Date, to end: Date, settings: Settings) -> Double {
        guard settings.sensitivity > 0, end > start else { return 0 }
        return -meals.reduce(0) { total, meal in
            let m0 = start.timeIntervalSince(meal.date) / 60, m1 = end.timeIntervalSince(meal.date) / 60
            let curve = settings.insulinCurve(at: meal.date)
            return total + meal.bolus * (insulinRemaining(m0, curve: curve) - insulinRemaining(m1, curve: curve))
        } * settings.sensitivity
    }

    /// Glucides d'un repas qu'il reste à absorber, régulièrement, à partir de `start` et pendant `minutes`.
    struct CarbsLeft {
        let start: Date
        let grams: Double
        let minutes: Double
        /// Heure du repas, qui choisit son ratio (`start` peut être l'heure du calcul).
        let mealDate: Date

        /// Grammes absorbés entre `start` et `date`.
        func absorbed(by date: Date) -> Double {
            grams * min(max(date.timeIntervalSince(start) / 60 / minutes, 0), 1)
        }
    }

    /// Glucides déjà absorbés par chaque repas récent (indices de `meals`), d'après le capteur, comme dans Loop :
    /// la variation mesurée moins l'effet de l'insuline, convertie en grammes. Une hausse est partagée entre les
    /// repas en cours au prorata de leur absorption modélisée ; une baisse n'enlève rien. Jamais plus que les glucides saisis.
    static func observedCarbs(meals: [Meal], sensor: [GlucoseReading], at date: Date, settings: Settings) -> [Int: Double] {
        guard settings.carbRatiosArePositive, settings.sensitivity > 0 else { return [:] }
        let unit = settings.glucoseUnit
        let window = carbAbsorptionMinutes * carbAbsorptionOverrun * 60
        let active = meals.indices.filter { meals[$0].carbs > 0 && meals[$0].date <= date && date.timeIntervalSince(meals[$0].date) < window }
        guard let first = active.map({ meals[$0].date }).min() else { return [:] }
        var observed = Dictionary(uniqueKeysWithValues: active.map { ($0, 0.0) })

        // Mesures espacées d'au moins 4 min 30 depuis le premier repas, et toujours la dernière.
        var points: [GlucoseReading] = []
        for reading in sensor where reading.date >= first.addingTimeInterval(-10 * 60) && reading.date <= date {
            if let last = points.last, reading.date.timeIntervalSince(last.date) < 270 { continue }
            points.append(reading)
        }
        if let last = sensor.last(where: { $0.date <= date }), let kept = points.last, last.date > kept.date { points.append(last) }

        // Sans mesure au début du repas (historique incomplet), le début suit la courbe modélisée.
        for i in active where (points.first?.date ?? date) > meals[i].date.addingTimeInterval(10 * 60) {
            observed[i, default: 0] += meals[i].carbs * carbsAbsorbed((points.first?.date ?? date).timeIntervalSince(meals[i].date) / 60)
        }

        for (a, b) in zip(points, points.dropFirst()) {
            let counteraction = b.value(in: unit) - a.value(in: unit) - insulinEffect(of: meals, from: a.date, to: b.date, settings: settings)
            guard counteraction > 0 else { continue }
            let grams = counteraction * settings.carbRatio(at: b.date) / settings.sensitivity
            let current = active.filter { meals[$0].date < b.date && observed[$0, default: 0] < meals[$0].carbs }
            guard !current.isEmpty else { continue }
            var weights = current.map { i -> Double in
                let m0 = max(a.date.timeIntervalSince(meals[i].date), 0) / 60, m1 = b.date.timeIntervalSince(meals[i].date) / 60
                return meals[i].carbs * (carbsAbsorbed(m1) - carbsAbsorbed(m0))
            }
            if weights.reduce(0, +) <= 1e-9 { weights = current.map { meals[$0].carbs } }
            let total = weights.reduce(0, +)
            for (i, weight) in zip(current, weights) {
                observed[i] = min(meals[i].carbs, observed[i, default: 0] + grams * weight / total)
            }
        }
        return observed
    }

    /// Glucides qu'il reste à absorber après `date`, repas par repas. Absorbé = le plus grand de l'absorption
    /// observée et de la courbe modélisée : une hausse déjà vue n'est plus comptée à nouveau. Le reste
    /// s'absorbe régulièrement au rythme modélisé (glucides / 3 h), sans dépasser 1,5 × 3 h après le repas.
    static func remainingCarbs(meals: [Meal], sensor: [GlucoseReading], at date: Date, settings: Settings) -> [CarbsLeft] {
        guard settings.carbRatiosArePositive, settings.sensitivity > 0 else { return [] }
        let maxMinutes = carbAbsorptionMinutes * carbAbsorptionOverrun
        let observed = observedCarbs(meals: meals, sensor: sensor, at: date, settings: settings)
        return meals.indices.compactMap { i in
            let meal = meals[i]
            guard meal.carbs > 0 else { return nil }
            // Repas noté après la dernière mesure : rien n'est encore absorbé.
            if meal.date > date { return CarbsLeft(start: meal.date, grams: meal.carbs, minutes: carbAbsorptionMinutes, mealDate: meal.date) }
            let elapsed = date.timeIntervalSince(meal.date) / 60
            guard elapsed < maxMinutes else { return nil }
            let absorbed = max(observed[i] ?? 0, meal.carbs * carbsAbsorbed(elapsed))
            let left = meal.carbs - absorbed
            guard left > 0.01 else { return nil }
            let minutes = max(min(left / (meal.carbs / carbAbsorptionMinutes), maxMinutes - elapsed), 5)
            return CarbsLeft(start: date, grams: left, minutes: minutes, mealDate: meal.date)
        }
    }

    /// Pente des mesures du capteur (par minute) sur les 30 dernières minutes, nil si trop peu de mesures.
    /// 30 min : l'historique LibreLinkUp n'a qu'une mesure par quart d'heure, plus la mesure actuelle.
    static func trend(_ readings: [GlucoseReading], unit: GlucoseUnit) -> Double? {
        guard let last = readings.last else { return nil }
        let recent = readings.filter { last.date.timeIntervalSince($0.date) <= 30 * 60 }
        guard recent.count >= 2, let first = recent.first, last.date.timeIntervalSince(first.date) >= 10 * 60 else { return nil }
        // Régression linéaire : moins sensible au bruit d'une mesure isolée.
        let xs = recent.map { $0.date.timeIntervalSince(first.date) / 60 }
        let ys = recent.map { $0.value(in: unit) }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        let num = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        let den = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        return den > 0 ? num / den : nil
    }
}

/// Alerte de prévision : hypo ou hyper attendue, ou variation anormale.
struct ForecastAlert: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case hypoNow, hypo, hyper, fastFall, fastRise, aboveExpected, pumpFailure, restingHeartHigh, lowNightOxygen, heartEvent }

    let kind: Kind
    let title: String
    let message: String
    /// Causes possibles, calculées sans IA, de la plus probable à la moins probable.
    var causes: [String] = []
    /// Ce qu'il faut faire, dans l'ordre.
    var steps: [String] = []
    /// Repas concerné, pour l'analyse détaillée.
    var mealID: UUID? = nil
    /// Mesure citée par une alerte après repas (« 237 mg/dL à 22:12 ») : l'alerte n'est plus affichée
    /// quand elle est dépassée (`isStillRelevant`). Nil : alerte de prévision, recalculée à chaque mesure.
    var readingDate: Date? = nil
    var id: String { kind.rawValue }
    /// Alerte de santé (montre) : jamais une alerte de glycémie.
    var isHealth: Bool { kind == .restingHeartHigh || kind == .lowNightOxygen || kind == .heartEvent }
    var isLow: Bool { kind == .hypoNow || kind == .hypo || kind == .fastFall }
}

/// Prévision principale des 3 prochaines heures, à partir de la dernière mesure du capteur (carte Prévision de
/// l'écran Repas, alertes, journal). L'algorithme est le réglage interne `Settings.forecastAlgorithm` :
/// - `.custom` (par défaut) : modèle « sur mesure » ajusté aux données d'André (`CustomForecast`) ;
/// - `.v2` : modèle v2 de Gluciprote, glucides restants d'après ce que le capteur a déjà vu
///   (absorption observée, comme Loop), absorbés au rythme de la courbe de 3 h, élan d'une baisse inexpliquée ;
/// - `.loop` : portage de l'algorithme de Loop (`LoopForecast`), gardé pour la comparaison.
/// Alertes : hypo si la courbe passe sous 70 mg/dL, hyper si elle dépasse 250 mg/dL dans les 3 h.
/// La prévision de Trio (`TrioForecast`) s'affiche à part et ne déclenche aucune alerte.
struct GlucoseForecast {
    struct Point: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    let algorithm: ForecastAlgorithm
    let start: Date
    let startValue: Double
    /// Pente actuelle du capteur, par minute.
    let trend: Double?
    /// Part de la pente que les repas et l'insuline n'expliquent pas, par minute. v2 : pendant l'absorption d'un
    /// repas, une hausse lui est attribuée (seule une baisse reste inexpliquée). Loop : correction rétrospective.
    let unexplainedTrend: Double
    let points: [Point]
    /// Glucides encore à absorber selon l'algorithme, en grammes.
    let carbsOnBoard: Double
    let alerts: [ForecastAlert]
    /// Prévision sur mesure : réserve à afficher (« prévision incertaine », « en apprentissage »), nil sinon.
    var caveat: String? = nil

    var minimum: Point { points.min { $0.value < $1.value } ?? points[0] }
    var maximum: Point { points.max { $0.value < $1.value } ?? points[0] }

    static let horizonMinutes = 180.0
    /// La part inexpliquée de la pente s'éteint en un quart d'heure, comme l'élan de Loop.
    /// À 30 min, une hausse due au repas était prolongée en plus des glucides : comptée deux fois.
    static let momentumMinutes = 15.0
    static let hyperMgdl = 250.0

    /// Mesures du capteur jusqu'à `now`, triées ; nil sans mesure de moins de 20 min.
    static func sensor(_ readings: [GlucoseReading], now: Date) -> [GlucoseReading]? {
        let sensor = readings.filter { $0.source.isSensor && $0.date <= now }.sorted { $0.date < $1.date }
        guard let last = sensor.last, now.timeIntervalSince(last.date) < 20 * 60 else { return nil }
        return sensor
    }

    /// Nil sans mesure du capteur de moins de 20 min.
    static func make(readings: [GlucoseReading], meals: [Meal], settings: Settings, now: Date = .now,
                     algorithm: ForecastAlgorithm? = nil) -> GlucoseForecast? {
        guard let sensor = sensor(readings, now: now), let last = sensor.last else { return nil }
        let unit = settings.glucoseUnit, mgdl = unit.fromMgdl
        let start = last.date, g0 = last.value(in: unit)
        let trend = GlucoseModel.trend(sensor, unit: unit)
        let algorithm = algorithm ?? settings.forecastAlgorithm

        var points: [Point], unexplained: Double, carbsOnBoard: Double, caveat: String?
        let loop = algorithm == .loop ? LoopForecast.run(
            sensor: sensor.map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
            meals: meals, sensitivity: settings.sensitivity / mgdl, carbRatio: { settings.carbRatio(at: $0) },
            insulin: { settings.insulinCurve(at: $0) }, horizon: horizonMinutes * 60) : nil
        if algorithm == .custom {
            let t0 = start.timeIntervalSinceReferenceDate
            let entries = CustomForecast.entries(meals, start: t0, now: now.timeIntervalSinceReferenceDate)
            let result = CustomForecast.predict(
                start: t0, glucose: last.mgdl, meals: entries.meals, doses: entries.doses,
                history: sensor.suffix(60).map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
                curve: { settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: $0)) })
            // Carte et alertes sur 3 h (au-delà, la prévision ne fait pas mieux qu'une ligne plate).
            points = result.points.prefix(Int(horizonMinutes / 5) + 1)
                .enumerated().map { Point(date: start.addingTimeInterval(Double($0.offset) * 300), value: $0.element * mgdl) }
            caveat = !result.fitted
                ? "Nouvelle durée d'insuline : prévision en apprentissage, à réajuster sur les prochains jours."
                : result.guardState == .high ? "Prévision incertaine : la glycémie monte plus que prévu depuis 30 min (resucrage ou repas non saisi ?)."
                : result.guardState == .low ? "Prévision incertaine : la glycémie descend plus que prévu depuis 30 min."
                : nil
            // Le modèle sur mesure ne prolonge pas la tendance ; la part inexpliquée (alertes de variation,
            // délai avant de manger) reste celle de v2.
            unexplained = v2Unexplained(sensor: sensor, meals: meals, start: start, trend: trend, settings: settings)
            carbsOnBoard = CustomForecast.carbsOnBoard(entries.meals, at: t0)
        } else if let loop {
            caveat = nil
            points = stride(from: 0, through: Int(horizonMinutes / 5), by: 1).map { k in
                let date = start.addingTimeInterval(Double(k) * 300)
                return Point(date: date, value: k == 0 ? g0 : loop.value(at: date.timeIntervalSinceReferenceDate) * mgdl)
            }
            unexplained = loop.retrospectiveRate * mgdl
            carbsOnBoard = loop.carbsOnBoard
        } else {
            // v2 (et repli si les réglages ne permettent pas le calcul de Loop).
            let carbsLeft = GlucoseModel.remainingCarbs(meals: meals, sensor: sensor, at: start, settings: settings)
            // Pente non expliquée par l'insuline. Tant qu'un repas s'absorbe, une hausse vient de lui : elle est
            // déjà dans ses glucides restants, on ne la prolonge pas en plus. Une baisse, elle, est toujours gardée.
            let insulinRate = GlucoseModel.insulinEffect(of: meals, from: start.addingTimeInterval(-15 * 60), to: start, settings: settings) / 15
            unexplained = trend.map { carbsLeft.isEmpty ? $0 - insulinRate : min($0 - insulinRate, 0) } ?? 0
            let momentumRate = unexplained
            points = stride(from: 0.0, through: horizonMinutes, by: 5).map { minutes in
                let date = start.addingTimeInterval(minutes * 60)
                let momentum = momentumRate * momentumMinutes * (1 - exp(-minutes / momentumMinutes))
                // Chaque repas avec le ratio de son heure (`remainingCarbs` est vide si un ratio est nul).
                let carbs = carbsLeft.reduce(0) { $0 + $1.absorbed(by: date) * settings.sensitivity / settings.carbRatio(at: $1.mealDate) }
                return Point(date: date, value: g0 + carbs + GlucoseModel.insulinEffect(of: meals, from: start, to: date, settings: settings) + momentum)
            }
            carbsOnBoard = carbsLeft.reduce(0) { $0 + $1.grams }
            caveat = nil
        }

        return GlucoseForecast(
            algorithm: algorithm == .custom ? .custom : loop == nil ? .v2 : .loop,
            start: start,
            startValue: g0,
            trend: trend,
            unexplainedTrend: unexplained,
            points: points,
            carbsOnBoard: carbsOnBoard,
            alerts: alerts(points: points, trend: trend, unexplained: unexplained, settings: settings),
            caveat: caveat
        )
    }

    /// Part de la pente que l'insuline n'explique pas (v2) ; pendant l'absorption d'un repas, seule une baisse compte.
    static func v2Unexplained(sensor: [GlucoseReading], meals: [Meal], start: Date, trend: Double?, settings: Settings) -> Double {
        let carbsLeft = GlucoseModel.remainingCarbs(meals: meals, sensor: sensor, at: start, settings: settings)
        let insulinRate = GlucoseModel.insulinEffect(of: meals, from: start.addingTimeInterval(-15 * 60), to: start, settings: settings) / 15
        return trend.map { carbsLeft.isEmpty ? $0 - insulinRate : min($0 - insulinRate, 0) } ?? 0
    }

    private static func alerts(points: [Point], trend: Double?, unexplained: Double, settings: Settings) -> [ForecastAlert] {
        let unit = settings.glucoseUnit
        let hypo = unit.hypoThreshold
        let hyper = hyperMgdl * unit.fromMgdl
        let perHour = { (rate: Double) in "\((rate * 60).fr(unit.fractionDigits)) \(unit.label) par heure" }
        var alerts: [ForecastAlert] = []

        if points[0].value < hypo {
            alerts.append(ForecastAlert(kind: .hypoNow, title: "Hypoglycémie",
                                        message: "Glycémie à \(settings.formatGlucose(points[0].value)). Resucre-toi avec 15 g de sucre rapide : 3 morceaux de sucre ou un petit verre (15 cl) de jus.",
                                        steps: ForecastAlert.resugarSteps(settings)))
        } else if let low = points.first(where: { $0.value < hypo }) {
            alerts.append(ForecastAlert(kind: .hypo, title: "Risque d'hypo vers \(low.date.formatted(date: .omitted, time: .shortened))",
                                        message: "La prévision passe sous \(settings.formatGlucose(hypo)). Contrôle ta glycémie et garde du sucre à portée de main (morceaux de sucre, petite brique de jus).",
                                        steps: ForecastAlert.riskOfLowSteps))
        }
        if let high = points.first(where: { $0.value > hyper }) {
            alerts.append(ForecastAlert(kind: .hyper, title: high.date == points[0].date
                                            ? "Hyperglycémie"
                                            : "Risque d'hyper vers \(high.date.formatted(date: .omitted, time: .shortened))",
                                        message: "La prévision dépasse \(settings.formatGlucose(hyper)). Vérifie qu'aucun bolus n'a été oublié.",
                                        steps: ForecastAlert.highSteps))
        }

        // Variation anormale : rapide, et que les repas et l'insuline enregistrés n'expliquent pas.
        if let trend {
            let mgdl = unit.fromMgdl
            if trend <= -1 * mgdl && unexplained <= -1.5 * mgdl || trend <= -3 * mgdl {
                alerts.append(ForecastAlert(kind: .fastFall, title: "Baisse anormalement rapide",
                                            message: "\(perHour(trend)), plus que ce qu'expliquent tes repas et tes bolus. Contrôle ta glycémie.",
                                            steps: ForecastAlert.riskOfLowSteps))
            } else if trend >= 1 * mgdl && unexplained >= 2 * mgdl || trend >= 4 * mgdl {
                alerts.append(ForecastAlert(kind: .fastRise, title: "Hausse anormalement rapide",
                                            message: "+\(perHour(trend)), plus que ce qu'expliquent tes repas et tes bolus.",
                                            steps: ForecastAlert.highSteps))
            }
        }
        return alerts
    }
}

/// Prévision de Trio (oref1, `OrefForecast`), affichée dans Autre › Prévision pour comparer : jamais
/// d'alerte ni de notification. Courbes IOB (insuline seule), COB (glucides saisis), UAM (hausse vue, sans
/// compter sur les glucides saisis) et ZT (basale coupée) ; la courbe principale mélange COB et UAM selon la
/// part de glucides restants, comme avgPredBG d'oref.
struct TrioForecast {
    typealias Point = GlucoseForecast.Point

    enum CurveKind: String, CaseIterable, Identifiable {
        case iob, cob, uam, zt
        var id: String { rawValue }
        var label: String {
            switch self {
            case .iob: "Insuline"
            case .cob: "Glucides"
            case .uam: "Hausse vue"
            case .zt: "Basale coupée"
            }
        }
    }

    struct Curve: Identifiable {
        let kind: CurveKind
        let points: [Point]
        var id: CurveKind { kind }
    }

    let start: Date
    let startValue: Double
    /// Courbe principale, toutes les 5 min sur 3 h.
    let points: [Point]
    /// Courbes publiées par oref (COB et UAM seulement quand oref les publie), sur 3 h.
    let curves: [Curve]
    /// Plus bas des courbes d'oref sur 4 h (minGuardBG, courbe ZT) et glycémie finale (eventualBG), dans l'unité.
    let minGuard: Double
    let minZeroTempGuard: Double
    let eventual: Double
    /// Glucides encore à absorber selon oref (mealCOB), en grammes.
    let carbsOnBoard: Double
    /// Hypo selon la règle réglée sur le backtest (minGuardBG < 70 et courbe ZT < 70 ou courbe principale < 70
    /// dans les 30 min, deux calculs de suite) ; hyper si toutes les courbes publiées dépassent 250 en 3 h.
    /// Pour la comparaison seulement : jamais d'alerte.
    let lowRisk: Bool
    let highRisk: Bool

    var minimum: Point { points.min { $0.value < $1.value } ?? points[0] }
    var maximum: Point { points.max { $0.value < $1.value } ?? points[0] }

    /// Calcul d'oref sur les mesures et repas connus à `date` (l'horloge).
    static func run(sensor: [GlucoseReading], meals: [Meal], settings: Settings, at date: Date) -> OrefForecast.Result? {
        let mgdl = settings.glucoseUnit.fromMgdl
        let readings = sensor.filter { $0.date <= date }.map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) }
        let entries = meals.filter { $0.date <= date }
            .map { (date: $0.date.timeIntervalSinceReferenceDate, carbs: $0.carbs, bolus: $0.bolus) }
        // Comme oref : le ratio de l'instant du calcul.
        return OrefForecast.run(sensor: readings, meals: entries, isf: settings.sensitivity / mgdl, carbRatio: settings.carbRatio(at: date),
                                basal: BasalSchedule.programmedRate(at: date, profile: settings.basalProfile),
                                diaHours: settings.insulinDurationHours, target: settings.targetGlucose / mgdl,
                                insulinModel: settings.insulinModel, clock: date.timeIntervalSinceReferenceDate)
    }

    /// Risque d'hypo d'un calcul d'oref (voir `lowRisk`).
    static func isLowRisk(_ r: OrefForecast.Result) -> Bool {
        r.iob[0] >= 70 && r.minGuardBG < 70 && (r.minZTGuardBG < 70 || r.blend[1...6].contains { $0 < 70 })
    }

    /// Nil sans mesure du capteur de moins de 20 min.
    static func make(readings: [GlucoseReading], meals: [Meal], settings: Settings, now: Date = .now) -> TrioForecast? {
        guard let sensor = GlucoseForecast.sensor(readings, now: now), let last = sensor.last,
              let oref = run(sensor: sensor, meals: meals, settings: settings, at: now) else { return nil }
        let start = last.date, mgdl = settings.glucoseUnit.fromMgdl
        let count = Int(GlucoseForecast.horizonMinutes / 5) + 1
        let toPoints = { (values: [Double]) in
            values.prefix(count).enumerated().map { Point(date: start.addingTimeInterval(Double($0.offset) * 300), value: $0.element * mgdl) }
        }
        var curves = [Curve(kind: .iob, points: toPoints(oref.iob))]
        if oref.showsCOB { curves.append(Curve(kind: .cob, points: toPoints(oref.cob))) }
        if oref.showsUAM { curves.append(Curve(kind: .uam, points: toPoints(oref.uam))) }
        curves.append(Curve(kind: .zt, points: toPoints(oref.zt)))
        // Calcul précédent (mesures d'au moins 4 min plus tôt) : le risque d'hypo demande deux calculs de suite.
        let previous = run(sensor: sensor, meals: meals, settings: settings, at: start.addingTimeInterval(-240))
        let high = GlucoseForecast.hyperMgdl * mgdl
        return TrioForecast(
            start: start, startValue: last.value(in: settings.glucoseUnit), points: toPoints(oref.blend), curves: curves,
            minGuard: oref.minGuardBG * mgdl, minZeroTempGuard: oref.minZTGuardBG * mgdl, eventual: oref.eventualBG * mgdl,
            carbsOnBoard: oref.mealCOB,
            lowRisk: isLowRisk(oref) && (previous.map(isLowRisk) ?? false),
            highRisk: curves.allSatisfy { $0.points.dropFirst().contains { $0.value > high } })
    }
}

/// Analyse détaillée d'un repas : courbe attendue contre courbe réelle, doses et causes probables.
struct MealAnalysis {
    struct Row: Identifiable {
        let meal: Meal
        let glucose: Double?
        /// Bolus conseillé avec le ratio, la correction et l'insuline active nette.
        let advised: Double
        /// Bolus que proposait l'app avant la 3.1 : insuline active déduite en entier.
        let advisedBefore: Double
        var id: Meal.ID { meal.id }
    }

    struct Cause: Identifiable {
        let symbol: String
        /// Ce qui s'est passé, en quelques mots.
        let title: String
        /// L'explication, en phrases simples.
        let text: String
        /// Effet estimé en unité de glycémie (positif : fait monter) ; .infinity pour « Bonne courbe ».
        let impact: Double
        var id: String { text }
    }

    let start: Date
    let end: Date
    let startValue: Double
    let real: [GlucoseForecast.Point]
    let expected: [GlucoseForecast.Point]
    let rows: [Row]
    let causes: [Cause]

    var peak: GlucoseForecast.Point? { real.max { $0.value < $1.value } }
    var low: GlucoseForecast.Point? { real.min { $0.value < $1.value } }
    var last: GlucoseForecast.Point? { real.last }

    /// Nil sans glycémie au moment du repas (capteur à 20 min près, ou glycémie saisie).
    static func make(for meal: Meal, meals allMeals: [Meal], readings: [GlucoseReading], settings: Settings, now: Date = .now) -> MealAnalysis? {
        let unit = settings.glucoseUnit
        let digits = settings.glucoseUnit.fractionDigits
        guard settings.carbRatiosArePositive, settings.sensitivity > 0 else { return nil }
        let sorted = allMeals.sorted { $0.date < $1.date }
        // Repas proches : ceux des 3 h avant et de l'heure après, qui pèsent sur la même courbe.
        let cluster = sorted.filter { $0.date >= meal.date.addingTimeInterval(-3 * 3600) && $0.date <= meal.date.addingTimeInterval(3600) }
        guard let first = cluster.first else { return nil }
        let start = first.date
        let end = min(now, (cluster.last?.date ?? meal.date).addingTimeInterval(5 * 3600))

        let sensor = readings.filter(\.source.isSensor).sorted { $0.date < $1.date }
        func glucose(at date: Date) -> Double? {
            sensor.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                .flatMap { abs($0.date.timeIntervalSince(date)) <= 20 * 60 ? $0.value(in: unit) : nil }
        }
        guard let g0 = glucose(at: start) ?? first.glucose else { return nil }

        let real = sensor
            .filter { $0.date >= start.addingTimeInterval(-30 * 60) && $0.date <= end }
            .map { GlucoseForecast.Point(date: $0.date, value: $0.value(in: unit)) }
        let expected = stride(from: start, through: end, by: 10 * 60).map {
            GlucoseForecast.Point(date: $0, value: g0 + GlucoseModel.effect(of: sorted, from: start, to: $0, settings: settings))
        }

        let rows = cluster.map { m -> Row in
            let g = glucose(at: m.date) ?? m.glucose
            let iob = GlucoseModel.insulinOnBoard(meals: sorted.filter { $0.date < m.date }, at: m.date, settings: settings)
            let cob = GlucoseModel.carbsOnBoard(meals: sorted.filter { $0.date < m.date }, at: m.date)
            let covered = GlucoseModel.carbsOnBoardInsulin(meals: sorted.filter { $0.date < m.date }, at: m.date, settings: settings)
            let result = BolusCalculator.compute(carbs: m.carbs, glucose: g, settings: settings, at: m.date, insulinOnBoard: iob,
                                                 carbsOnBoard: cob, carbsOnBoardInsulin: covered)
            let before = BolusCalculator.compute(carbs: m.carbs, glucose: g, settings: settings, at: m.date, insulinOnBoard: iob)
            return Row(meal: m, glucose: g, advised: result.total, advisedBefore: before.total)
        }

        var causes: [Cause] = []
        let isf = settings.sensitivity
        let hour = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let amount = { (v: Double) in "\(abs(v).fr(0)) \(unit.label)" }
        /// « Kiwi », « Jambon blanc et Pain »… : ce qui a été mangé, sans les précisions entre parenthèses.
        let names = { (m: Meal) -> String in
            let list = m.items.prefix(2).map { $0.foodName.components(separatedBy: CharacterSet(charactersIn: "(–,")).first?.trimmingCharacters(in: .whitespaces) ?? "" }
            return "« " + list.joined(separator: " et ") + (m.items.count > 2 ? "…" : "") + " »"
        }

        // 1. Dose totale par rapport au calcul, sur l'ensemble des repas proches : leurs glucides,
        // la correction de départ et l'insuline encore active avant le premier.
        // Les en-cas sans bolus sont signalés à part (point 3) : ils ne comptent pas ici.
        let dosed = cluster.filter { $0.bolus > 0 }
        let before = sorted.filter { $0.date < start }
        let done = dosed.reduce(0) { $0 + $1.bolus }
        let carbs = dosed.reduce(0) { $0 + $1.carbs }
        let advised = BolusCalculator.compute(
            carbs: carbs, glucose: g0, settings: settings, at: start,
            insulinOnBoard: GlucoseModel.insulinOnBoard(meals: before, at: start, settings: settings),
            carbsOnBoard: GlucoseModel.carbsOnBoard(meals: before, at: start),
            carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: before, at: start, settings: settings)
        ).total
        let gap = advised - done
        let mealsText = dosed.count > 1 ? "ces \(dosed.count) repas (\(carbs.fr()) g de glucides en tout)" : "ce repas (\(carbs.fr()) g de glucides)"
        if dosed.isEmpty {
            // Rien à comparer : aucun bolus dans ces repas.
        } else if gap >= 1 {
            causes.append(Cause(
                symbol: "syringe",
                title: "Pas assez d'insuline",
                text: "Pour \(mealsText), le calcul donnait \(advised.fr(1)) U. \(done.fr(1)) U ont été faites, soit \(gap.fr(1)) U de moins. Chaque unité qui manque laisse monter d'environ \(isf.fr(digits)) \(unit.label) : ici, environ \(amount(gap * isf)) de trop.",
                impact: gap * isf))
        } else if gap <= -1 {
            causes.append(Cause(
                symbol: "syringe",
                title: "Plus d'insuline que le calcul",
                text: "Pour \(mealsText), le calcul donnait \(advised.fr(1)) U. \(done.fr(1)) U ont été faites, soit \((-gap).fr(1)) U de plus. Cela peut faire baisser d'environ \(amount(gap * isf)) en fin de digestion : surveille le risque d'hypo.",
                impact: gap * isf))
        }

        // 2. Insuline active déduite alors que le repas précédent s'absorbait encore.
        for row in rows {
            let before = sorted.filter { $0.date < row.meal.date }
            let iob = GlucoseModel.insulinOnBoard(meals: before, at: row.meal.date, settings: settings)
            let cob = GlucoseModel.carbsOnBoard(meals: before, at: row.meal.date)
            let busy = min(iob, GlucoseModel.carbsOnBoardInsulin(meals: before, at: row.meal.date, settings: settings))
            if busy >= 1, row.meal.bolus > 0, row.meal.bolus < row.advised - 0.9 {
                causes.append(Cause(
                    symbol: "arrow.triangle.2.circlepath",
                    title: "Dose de \(hour(row.meal.date)) réduite à tort",
                    text: "Il restait \(iob.fr(1)) U d'insuline du repas d'avant, et l'ancien calcul les a retirées de la dose. Mais cette insuline servait encore à couvrir les \(cob.fr(0)) g de ce repas pas encore digérés. Le repas de \(hour(row.meal.date)) s'est donc retrouvé sous-dosé. Le calcul actuel corrige ce point.",
                    impact: busy * isf))
            }
        }

        // 3. Glucides sans bolus.
        for row in rows where row.meal.carbs >= 5 && row.meal.bolus == 0 && (row.glucose ?? 100 * unit.fromMgdl) >= unit.hypoThreshold {
            let rise = row.meal.carbs / settings.carbRatio(at: row.meal.date) * isf
            causes.append(Cause(
                symbol: "fork.knife",
                title: "Un en-cas sans insuline",
                text: "À \(hour(row.meal.date)), \(names(row.meal)) (\(row.meal.carbs.fr()) g de glucides) a été pris sans bolus. Cela fait monter d'environ \(amount(rise)).",
                impact: rise))
        }

        // 4. Écart entre la courbe réelle et la courbe attendue.
        if let lastReal = real.last, let lastExpected = expected.min(by: { abs($0.date.timeIntervalSince(lastReal.date)) < abs($1.date.timeIntervalSince(lastReal.date)) }) {
            let deviation = lastReal.value - lastExpected.value
            let threshold = 40 * unit.fromMgdl
            let lateRise = (real.max { $0.value < $1.value }?.date).map { $0.timeIntervalSince(cluster.last?.date ?? start) > 3 * 3600 } ?? false
            let measured = "À \(hour(lastReal.date)), le calcul prévoyait \(lastExpected.value.fr(digits)) \(unit.label) ; le capteur mesure \(lastReal.value.fr(digits))."
            if deviation < -threshold {
                causes.append(Cause(
                    symbol: "questionmark.circle",
                    title: "Plus bas que prévu",
                    text: "\(measured) Quelque chose a fait baisser la glycémie sans être noté dans l'app : une correction faite à la pompe, du sport ou de la marche, ou une basale un peu forte à cette heure-là.",
                    impact: deviation))
            } else if deviation > threshold {
                causes.append(Cause(
                    symbol: lateRise ? "clock.arrow.circlepath" : "questionmark.circle",
                    title: lateRise ? "Remontée tardive" : "Plus haut que prévu",
                    text: lateRise
                        ? "\(measured) La glycémie remonte plus de 3 h après le repas : le gras et les protéines (fromage, crème, viande…) sont digérés lentement et font monter tard."
                        : "\(measured) Causes possibles : glucides sous-estimés, repas gras, stress ou maladie, ou cathéter de la pompe à vérifier.",
                    impact: deviation))
            }
        }

        // Courbe restée dans la plage : c'est le message principal, les écarts sont secondaires.
        let lows = real.map(\.value)
        if let top = lows.max(), let bottom = lows.min(), top <= settings.rangeHigh, bottom >= settings.rangeLow {
            causes.insert(Cause(
                symbol: "checkmark.circle.fill",
                title: "Bonne courbe",
                text: "La glycémie est restée entre \(bottom.fr(digits)) et \(top.fr(digits)) \(unit.label), dans ta plage : le repas était bien couvert."
                    + (causes.isEmpty ? "" : " Les points suivants sont de petits écarts, sans conséquence cette fois."),
                impact: .infinity), at: 0)
        }

        return MealAnalysis(
            start: start,
            end: end,
            startValue: g0,
            real: real,
            expected: expected,
            rows: rows,
            causes: causes
        )
    }
}
