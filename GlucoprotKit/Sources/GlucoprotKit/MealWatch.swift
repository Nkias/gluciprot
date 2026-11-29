import Foundation

/// Avant le repas : délai idéal entre le bolus et le repas, effet attendu et durée couverte.
/// Calculé sur l'iPhone, sans IA, avec le même modèle que la prévision.
struct BolusTiming {
    /// Minutes à attendre après le bolus avant de manger.
    let delayMinutes: Int
    let eatAt: Date
    /// Glycémie prévue au moment de manger.
    let atMeal: Double
    let peak: GlucoseForecast.Point
    /// Fin de l'action utile du bolus : glucides absorbés et insuline presque épuisée.
    let coverageEnd: Date
    let atEnd: Double
    /// Contrôle automatique après le repas (Z).
    let checkAt: Date
    /// Pourquoi il ne faut pas attendre, sinon nil.
    let note: String?

    static func make(glucose g0: Double, trend: Double?, unexplained: Double, meals: [Meal],
                     carbs: Double, bolus: Double, settings: Settings, now: Date = .now) -> BolusTiming? {
        guard carbs >= 5, bolus > 0, settings.carbRatio(at: now) > 0, settings.sensitivity > 0 else { return nil }
        let ratio = settings.carbRatio(at: now)
        let mgdl = settings.glucoseUnit.fromMgdl
        let past = meals.filter { $0.date <= now }

        // Attente plus longue quand la glycémie est haute, jamais quand elle est basse ou baisse.
        var maxDelay = g0 > 180 * mgdl ? 30.0 : g0 >= 120 * mgdl ? 20.0 : 15.0
        var note: String?
        if g0 < 90 * mgdl {
            maxDelay = 0
            note = "Glycémie sous \(settings.formatGlucose(90 * mgdl)) : mange dès le bolus fait."
        } else if let trend, trend <= -1 * mgdl {
            maxDelay = 0
            note = "Glycémie en baisse : mange dès le bolus fait."
        }

        func value(_ t: Double, delay: Double) -> Double {
            let momentum = unexplained * GlucoseForecast.momentumMinutes * (1 - exp(-t / GlucoseForecast.momentumMinutes))
            return g0 + GlucoseModel.effect(of: past, from: now, to: now.addingTimeInterval(t * 60), settings: settings)
                + momentum + mealEffect(t, carbs: carbs, bolus: bolus, delay: delay, ratio: ratio, settings: settings)
        }
        let times = Array(stride(from: 0.0, through: 360, by: 5))

        struct Option { let delay: Double; let peak: Double; let peakAt: Double }
        var options: [Option] = []
        for delay in stride(from: 0.0, through: maxDelay, by: 5) {
            let values = times.map { value($0, delay: delay) }
            // Pas d'attente qui ferait descendre sous 80 avant de manger.
            let beforeMeal = zip(times, values).filter { $0.0 <= delay }.map(\.1)
            if delay > 0, (beforeMeal.min() ?? g0) < 80 * mgdl { break }
            // Pic après le début du repas.
            let after = zip(times, values).filter { $0.0 >= delay }
            guard let top = after.max(by: { $0.1 < $1.1 }) else { continue }
            options.append(Option(delay: delay, peak: top.1, peakAt: top.0))
        }
        guard let best = options.map(\.peak).min(),
              // Le délai le plus court à 3 mg/dL du meilleur pic : attendre plus ne gagne presque rien.
              let chosen = options.first(where: { $0.peak <= best + 3 * mgdl }) else { return nil }

        let delay = chosen.delay
        let insulinEnd = times.first { GlucoseModel.insulinRemaining($0, curve: settings.insulinCurve(at: now)) <= 0.15 } ?? 300
        let end = max(delay + GlucoseModel.carbAbsorptionMinutes, insulinEnd)
        let check = checkMinutes(carbs: carbs, bolus: bolus, delay: delay, settings: settings, at: now)
        return BolusTiming(
            delayMinutes: Int(delay),
            eatAt: now.addingTimeInterval(delay * 60),
            atMeal: value(delay, delay: delay),
            peak: GlucoseForecast.Point(date: now.addingTimeInterval(chosen.peakAt * 60), value: chosen.peak),
            coverageEnd: now.addingTimeInterval(end * 60),
            atEnd: value(end, delay: delay),
            checkAt: now.addingTimeInterval(check * 60),
            note: note
        )
    }

    /// Effet d'un repas et de son bolus `t` minutes après le bolus, le repas étant pris `delay` minutes après.
    private static func mealEffect(_ t: Double, carbs: Double, bolus: Double, delay: Double, ratio: Double, settings: Settings) -> Double {
        let isf = settings.sensitivity
        return carbs / ratio * isf * GlucoseModel.carbsAbsorbed(t - delay)
            // Bolus fait maintenant : courbe en vigueur maintenant.
            - bolus * isf * (1 - GlucoseModel.insulinRemaining(t, curve: settings.insulinCurve(at: .now)))
    }

    /// Z : 30 min après le pic attendu, entre 1 h et 2 h après le début du repas (repère post-prandial habituel).
    /// `date` : heure du repas, qui choisit le ratio.
    static func checkMinutes(carbs: Double, bolus: Double, delay: Double, settings: Settings, at date: Date) -> Double {
        let ratio = settings.carbRatio(at: date)
        guard ratio > 0, settings.sensitivity > 0 else { return 120 }
        let times = Array(stride(from: delay, through: 300, by: 5))
        let effect = { (t: Double) in mealEffect(t, carbs: carbs, bolus: bolus, delay: delay, ratio: ratio, settings: settings) }
        let peak = times.max { effect($0) < effect($1) } ?? 90
        return min(max(peak + 30, delay + 60), delay + 120)
    }
}

// MARK: - Conduites à tenir et causes possibles, sans IA

extension ForecastAlert {
    /// Repère pour les bandelettes de cétones (dans le sang, en mmol/L).
    static let ketoneGuide = "Cétones dans le sang : moins de 0,6 = normal. De 0,6 à 1,5 = correction au stylo, boire de l'eau, recontrôler dans 1 à 2 h. De 1,5 à 3 = appelle ton équipe médicale. Plus de 3, ou nausées et vomissements = urgences (15)."

    static func resugarSteps(_ settings: Settings) -> [String] {
        [
            "Prends 15 g de sucre rapide, par exemple : \(QuickSugar.examples(15)). \(QuickSugar.avoid)",
            "Recontrôle 15 min après, et recommence si tu es encore sous \(settings.formatGlucose(settings.glucoseUnit.hypoThreshold)).",
            "Pas de bolus avant d'être remonté. Si le prochain repas est dans plus d'une heure, prends ensuite une collation : une tranche de pain, 2 biscottes ou un fruit.",
        ]
    }

    static let riskOfLowSteps = [
        "Contrôle ta glycémie maintenant et garde du sucre à portée de main (morceaux de sucre, petite brique de jus).",
        "Si elle passe sous 70 : 15 g de sucre rapide (\(QuickSugar.examples(15))), et recontrôle 15 min après.",
        "Pas de nouveau bolus de correction tant que la baisse continue.",
    ]

    static let highSteps = [
        "Vérifie dans l'historique de la pompe que le dernier bolus est bien parti.",
        "Fais la correction proposée par l'écran Repas : elle tient compte de l'insuline encore active.",
        "Si tu restes au-dessus de 250 plus d'1 h, ou dès 300 : contrôle les cétones.",
        ketoneGuide,
    ]

    /// Règle de la personne : jamais de changement de patch avant de dormir. Un patch neuf peut mal
    /// fonctionner les premières heures, et la nuit on ne le verrait pas.
    static let noPatchChangeBeforeSleep = "Règle : ne change jamais de patch avant de dormir. Un patch neuf peut mal marcher les premières heures, et la nuit tu ne le verrais pas."

    /// Soir et nuit (20 h - 6 h) : on n'est pas loin du coucher.
    static func isBeforeSleep(_ date: Date) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return hour >= 20 || hour < 6
    }

    static func pumpSteps(now: Date = .now) -> [String] {
        var steps = [
            "Regarde la pompe : alarme, réservoir vide, pile, bolus bien parti.",
            "Vérifie la tubulure (bulle, coude, fuite) et le site du patch (douleur, rougeur, humidité, odeur d'insuline).",
            "Contrôle les cétones avec une bandelette.",
        ]
        if isBeforeSleep(now) {
            steps += [
                "Fais la correction au stylo, pas à la pompe. \(noPatchChangeBeforeSleep) Change-le demain matin, au réveil.",
                "Mets un réveil pour recontrôler ta glycémie dans 2 h. Si elle ne baisse pas, ou si les cétones dépassent 1,5 : appelle ton équipe médicale (ou le 15 la nuit).",
            ]
        } else {
            steps += [
                "Fais la correction au stylo, pas à la pompe, puis change le patch (et le réservoir en cas de doute).",
                "Recontrôle la glycémie 1 h après : si elle ne baisse pas, appelle ton équipe médicale. Rappel : jamais de changement de patch juste avant de dormir.",
            ]
        }
        return steps + [ketoneGuide]
    }

    /// Causes possibles d'une hypo, de la plus probable à la moins probable.
    static func lowCauses(meals: [Meal], readings: [GlucoseReading], settings: Settings, now: Date = .now) -> [String] {
        let sorted = meals.filter { $0.date <= now }.sorted { $0.date < $1.date }
        let recent = sorted.filter { $0.date > now.addingTimeInterval(-5 * 3600) }
        let hour = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let sensor = readings.filter(\.source.isSensor).sorted { $0.date < $1.date }
        func glucose(at date: Date) -> Double? {
            sensor.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                .flatMap { abs($0.date.timeIntervalSince(date)) <= 20 * 60 ? $0.value(in: settings.glucoseUnit) : nil }
        }
        var causes: [String] = []

        for meal in recent where meal.bolus > 0 {
            let before = sorted.filter { $0.date < meal.date }
            let advised = BolusCalculator.compute(
                carbs: meal.carbs, glucose: glucose(at: meal.date) ?? meal.glucose, settings: settings, at: meal.date,
                insulinOnBoard: GlucoseModel.insulinOnBoard(meals: before, at: meal.date, settings: settings),
                carbsOnBoard: GlucoseModel.carbsOnBoard(meals: before, at: meal.date),
                carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: before, at: meal.date, settings: settings)
            ).total
            if meal.carbs < 1 {
                causes.append("Correction de \(meal.bolus.fr(1)) U à \(hour(meal.date)) : elle agit encore.")
            } else if meal.bolus > advised + 0.9 {
                causes.append("Bolus de \(hour(meal.date)) plus fort que le calcul : \(meal.bolus.fr(1)) U au lieu de \(advised.fr(1)) U.")
            }
        }
        let stacked = recent.filter { $0.bolus > 0 && $0.date > now.addingTimeInterval(-3 * 3600) }
        if stacked.count >= 2 {
            causes.append("\(stacked.count) bolus en moins de 3 h (\(stacked.reduce(0) { $0 + $1.bolus }.fr(1)) U en tout) : leurs effets s'additionnent.")
        }
        let iob = GlucoseModel.insulinOnBoard(meals: sorted, at: now, settings: settings)
        let cob = GlucoseModel.carbsOnBoard(meals: sorted, at: now)
        if iob - GlucoseModel.carbsOnBoardInsulin(meals: sorted, at: now, settings: settings) >= 1 {
            causes.append("\(iob.fr(1)) U d'insuline encore active pour seulement \(cob.fr(0)) g de glucides à digérer : elle continue de faire baisser.")
        }
        causes += [
            "Glucides surestimés, ou repas pas terminé ?",
            "Activité physique aujourd'hui, même de la marche : elle fait baisser jusqu'à 24 h après.",
            "Alcool, chaleur (bain chaud, soleil) : ils accélèrent la baisse.",
            "Basale un peu forte à cette heure, si ça se répète au même moment.",
        ]
        return causes
    }

    /// Causes possibles d'une glycémie trop haute après un repas, de la plus probable à la moins probable.
    static func highCauses(meal: Meal?, analysis: MealAnalysis?, trend: Double?, settings: Settings) -> [String] {
        var causes = (analysis?.causes ?? [])
            .filter { $0.impact > 0 && $0.impact != .infinity && $0.symbol != "questionmark.circle" }
            .map { "\($0.title) : \($0.text)" }
        if let meal, meal.carbs >= 5, meal.bolus == 0 {
            causes.insert("Pas de bolus enregistré pour le repas de \(meal.date.formatted(date: .omitted, time: .shortened)) : oublié ?", at: 0)
        }
        causes.append("Glucides sous-estimés : plat maison, sauce, pain ou dessert en plus ?")
        if let meal, meal.protein >= 30 || meal.kcal >= 900 {
            causes.append("Repas riche (\(meal.protein.fr(0)) g de protéines, \(meal.kcal.fr(0)) kcal) : le gras et les protéines font monter plus tard et plus longtemps.")
        }
        causes += [
            "Bolus fait au moment de manger ou après : l'insuline a démarré en retard.",
            "Stress, douleur, maladie ou règles : ils font monter.",
            "Insuline abîmée : réservoir exposé à la chaleur, ou ouvert depuis plus de 28 jours.",
        ]
        if let trend, trend >= 0.5 * settings.glucoseUnit.fromMgdl {
            causes.append("La glycémie monte encore : pense à une panne de pompe ou à un cathéter bouché.")
        }
        return causes
    }

    /// Glycémie qui monte malgré l'insuline : signe possible d'une panne de pompe ou de cathéter.
    static func pumpFailure(readings: [GlucoseReading], meals: [Meal], settings: Settings, now: Date = .now) -> ForecastAlert? {
        let unit = settings.glucoseUnit, mgdl = unit.fromMgdl
        let sensor = readings.filter { $0.source.isSensor && $0.date <= now }.sorted { $0.date < $1.date }
        guard let last = sensor.last, now.timeIntervalSince(last.date) < 20 * 60 else { return nil }
        func glucose(at date: Date) -> Double? {
            sensor.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                .flatMap { abs($0.date.timeIntervalSince(date)) <= 15 * 60 ? $0.value(in: unit) : nil }
        }
        let g = last.value(in: unit)
        let rise = glucose(at: last.date.addingTimeInterval(-3600)).map { g - $0 }
        let sorted = meals.filter { $0.date <= now }.sorted { $0.date < $1.date }
        let iob = GlucoseModel.insulinOnBoard(meals: sorted, at: now, settings: settings)
        let netInsulin = max(0, iob - GlucoseModel.carbsOnBoardInsulin(meals: sorted, at: now, settings: settings))
        let fmt = { (v: Double) in settings.formatGlucose(v) }

        // Dans les 3 h après un repas, une hausse est normale : seule une glycémie très haute compte.
        let recentCarbs = sorted.contains { $0.carbs >= 5 && $0.date > now.addingTimeInterval(-3 * 3600) }

        var reason: String?
        if g >= (recentCarbs ? 300 : 250) * mgdl, let rise, rise >= 20 * mgdl {
            reason = "\(fmt(g)), toujours en hausse depuis 1 h (+\(rise.fr(unit.fractionDigits)))."
        } else if !recentCarbs, g >= 180 * mgdl, let rise, rise >= 30 * mgdl, netInsulin >= 1 {
            reason = "+\(rise.fr(unit.fractionDigits)) en 1 h alors que \(netInsulin.fr(1)) U d'insuline active devraient faire baisser."
        } else if let correction = sorted.last(where: {
            $0.carbs < 1 && $0.bolus >= 1
                && $0.date <= now.addingTimeInterval(-3600) && $0.date >= now.addingTimeInterval(-150 * 60)
        }), let before = glucose(at: correction.date) ?? correction.glucose, before >= 180 * mgdl, g >= before - 10 * mgdl {
            reason = "La correction de \(correction.bolus.fr(1)) U à \(correction.date.formatted(date: .omitted, time: .shortened)) n'a pas fait baisser : \(fmt(before)) → \(fmt(g))."
        }
        guard let reason else { return nil }
        return ForecastAlert(
            kind: .pumpFailure,
            title: "Possible panne de pompe ou de cathéter",
            message: reason + " L'insuline n'agit peut-être pas.",
            causes: [
                "Un repas ou un en-cas pas encore enregistré dans l'app ?",
                "Cathéter bouché, coudé ou arraché, ou site irrité.",
                "Bulle d'air ou fuite dans la tubulure.",
                "Réservoir vide, ou bolus interrompu par une alarme.",
                "Insuline abîmée par la chaleur.",
            ],
            steps: pumpSteps(now: now)
        )
    }
}
