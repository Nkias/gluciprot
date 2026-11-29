import Foundation

/// Rapport PDF pour l'équipe médicale : synthèse chiffrée, graphiques avec leur tableau, annexes détaillées.
/// Tout est calculé ici, sans IA ; `MedicalPDF` le dessine. Nombres à la française (virgule décimale).
enum MedicalExport {
    /// Un tableau du PDF : titre, note facultative, en-têtes, lignes et largeur relative des colonnes.
    struct Table: Equatable {
        var title: String
        var note: String = ""
        var header: [String]
        var rows: [[String]]
        /// Poids de chaque colonne (1 par défaut) ; la colonne la plus large prend le texte long.
        var widths: [Double] = []
    }

    // MARK: Données des graphiques

    /// Séries chiffrées des graphiques du PDF. Calculées hors du fil principal, dessinées ensuite.
    struct Charts {
        struct HourBand: Equatable {
            let hour: Int
            let p5, p25, p50, p75, p95: Double
        }

        /// Une journée (ou une semaine sur 6 mois et 1 an) de glycémie : moyenne, extrêmes et temps par zone.
        struct GlucoseBucket: Equatable {
            let start: Date
            let mean, min, max: Double
            /// Pourcentages : < 54, 54–70, 70–180, 180–250, > 250.
            let veryLow, low, inRange, high, veryHigh: Double
            let count: Int
        }

        struct Point: Equatable {
            let date: Date
            let value: Double
        }

        struct InsulinDay: Equatable {
            let day: Date
            let bolus, basal: Double
        }

        struct NutritionDay: Equatable {
            let day: Date
            let carbs, protein, kcal: Double
        }

        struct Night: Equatable {
            let day: Date
            let hours: Double
            let ahi: Double?
        }

        struct Indicator: Equatable {
            let label: String
            let current: String
            let previous: String
        }

        var title = ""
        var subtitle = ""
        var tracksGlucose = true
        var indicators: [Indicator] = []
        /// Répartition du temps sur toute la période (< 54, 54–70, 70–180, 180–250, > 250), en %.
        var timeInRanges: [Double] = []
        var hourly: [HourBand] = []
        var buckets: [GlucoseBucket] = []
        /// Vrai si `buckets` regroupe des semaines (6 mois et 1 an).
        var weekly = false
        /// Courbe complète du capteur : seulement pour 7 et 14 jours (lisible sur une page).
        var trace: [Point] = []
        var insulin: [InsulinDay] = []
        var nutrition: [NutritionDay] = []
        var weights: [Point] = []
        var nights: [Night] = []
        var hypos: [MedicalReport.Episode] = []
        var hyperCount = 0
        var summary: [String] = []
        var interval = DateInterval()
        /// Courbe et repas jour par jour : seulement pour 7 et 14 jours.
        var dailyTraces: [DayTrace] = []
        /// Tableau placé sous le profil par heure.
        var hourlyTable: Table?
        /// Avant / après le pilotage de la pompe par Gluciprote.
        var pumpComparison: Table?
        /// Annexes, dans l'ordre (A, B, C…).
        var annexes: [Table] = []
    }

    /// Une journée détaillée : glycémies du capteur, repas (glucides) et bolus.
    struct DayTrace: Equatable {
        let day: Date
        let points: [Charts.Point]
        let meals: [Charts.Point]
        let boluses: [Charts.Point]
    }

    static func charts(_ inputs: ReportInputs, period: ReportPeriod, now: Date, calendar: Calendar = .current) -> Charts {
        let interval = period.interval(now: now, calendar: calendar)
        let previous = period.previous(now: now, calendar: calendar)
        let review = inputs.review
        let sensor = review.readings.filter { $0.source.isSensor }.sorted { $0.date < $1.date }
        let current = sensor.filter { interval.contains($0.date) }
        let before = sensor.filter { previous.contains($0.date) }
        let meals = review.meals.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
        let name = inputs.firstName.trimmingCharacters(in: .whitespacesAndNewlines)

        var charts = Charts()
        charts.interval = interval
        charts.tracksGlucose = review.settings.tracksGlucose
        charts.title = "Rapport de suivi — \(name.isEmpty ? "patient" : name)"
        charts.subtitle = "Du \(frenchDay(interval.start)) au \(frenchDay(interval.end)) (\(period.label)) · glycémies en mg/dL"

        if charts.tracksGlucose, let comparison = MedicalReport.pumpComparison(
            review.readings, meals: review.meals, since: review.settings.gluciprotePumpSince, now: now, calendar: calendar) {
            let note = MedicalReport.comparisonLines(comparison, calendar: calendar).prefix { !$0.hasPrefix("|") }
                .filter { !$0.isEmpty }.joined(separator: " ")
            charts.pumpComparison = Table(title: "Avant / après le pilotage de la pompe par Gluciprote", note: note,
                                          header: ["Indicateur", "Avant", "Après"],
                                          rows: comparison.rows.map { [$0.0, $0.1, $0.2] }, widths: [3, 1, 1])
        }
        if charts.tracksGlucose, !current.isEmpty {
            charts.indicators = indicators(current, before)
            charts.timeInRanges = zones(current.map(\.mgdl))
            var byHour = [[Double]](repeating: [], count: 24)
            for reading in current { byHour[calendar.component(.hour, from: reading.date)].append(reading.mgdl) }
            charts.hourly = (0..<24).compactMap { hour in
                let sorted = byHour[hour].sorted()
                guard !sorted.isEmpty else { return nil }
                func p(_ x: Double) -> Double { MedicalReport.percentile(sorted, x) }
                return Charts.HourBand(hour: hour, p5: p(5), p25: p(25), p50: p(50), p75: p(75), p95: p(95))
            }
            charts.weekly = period == .halfYear || period == .year
            let groups = Dictionary(grouping: current) { reading -> Date in
                charts.weekly
                    ? (calendar.dateInterval(of: .weekOfYear, for: reading.date)?.start ?? calendar.startOfDay(for: reading.date))
                    : calendar.startOfDay(for: reading.date)
            }
            charts.buckets = groups.keys.sorted().map { start in
                let values = groups[start]!.map(\.mgdl)
                let z = zones(values)
                return Charts.GlucoseBucket(start: start, mean: values.reduce(0, +) / Double(values.count),
                                            min: values.min()!, max: values.max()!,
                                            veryLow: z[0], low: z[1], inRange: z[2], high: z[3], veryHigh: z[4], count: values.count)
            }
            if period.days != nil { charts.trace = current.map { Charts.Point(date: $0.date, value: $0.mgdl) } }
            charts.hypos = MedicalReport.episodeList(current, meals: meals, calendar: calendar, low: true) { $0 < MedicalReport.hypoMgdl }
            charts.hyperCount = MedicalReport.episodeList(current, meals: meals, calendar: calendar, low: false) { $0 > MedicalReport.hyperMgdl }.count
        }

        let deliveries = inputs.deliveries.filter { interval.contains($0.start) }
        if charts.tracksGlucose {
            charts.insulin = insulinDays(deliveries, meals: meals, calendar: calendar)
        }
        let mealDays = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }
        charts.nutrition = mealDays.keys.sorted().map { day in
            let totals = DayTotals(meals: mealDays[day]!)
            return Charts.NutritionDay(day: day, carbs: totals.carbs, protein: totals.protein, kcal: totals.kcal)
        }
        charts.weights = review.weights.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
            .map { Charts.Point(date: $0.date, value: $0.kg) }
        charts.nights = review.myAirNights.compactMap { night -> Charts.Night? in
            guard let day = night.date, interval.contains(day), let minutes = night.totalUsage else { return nil }
            return Charts.Night(day: day, hours: minutes / 60, ahi: night.ahi)
        }.sorted { $0.day < $1.day }
        charts.summary = summary(charts, meals: meals, interval: interval, calendar: calendar)
        if charts.tracksGlucose, !charts.hourly.isEmpty {
            charts.hourlyTable = Table(title: "Profil glycémique par heure (mg/dL)",
                                       header: ["Heure", "p5", "p25", "Médiane", "p75", "p95"],
                                       rows: charts.hourly.map { band in
                                           ["\(band.hour) h"] + [band.p5, band.p25, band.p50, band.p75, band.p95].map { fr($0, 0) }
                                       })
        }
        if period.days != nil, charts.tracksGlucose {
            let byDay = Dictionary(grouping: current) { calendar.startOfDay(for: $0.date) }
            let boluses = deliveries.isEmpty
                ? meals.filter { $0.bolus > 0 }.map { Charts.Point(date: $0.date, value: $0.bolus) }
                : deliveries.filter { $0.kind == .bolus && $0.units > 0 }.map { Charts.Point(date: $0.start, value: $0.units) }
            var day = calendar.startOfDay(for: interval.start)
            while day < interval.end, let next = calendar.date(byAdding: .day, value: 1, to: day) {
                let range = DateInterval(start: day, end: next)
                charts.dailyTraces.append(DayTrace(
                    day: day,
                    points: (byDay[day] ?? []).map { Charts.Point(date: $0.date, value: $0.mgdl) },
                    meals: meals.filter { range.contains($0.date) && $0.carbs > 0 }.map { Charts.Point(date: $0.date, value: $0.carbs) },
                    boluses: boluses.filter { range.contains($0.date) }))
                day = next
            }
        }
        charts.annexes = annexes(inputs, interval: interval, calendar: calendar)
        return charts
    }

    /// Bolus et basale par jour : Loop s'il a des doses, sinon les bolus saisis avec les repas.
    static func insulinDays(_ deliveries: [InsulinDelivery], meals: [Meal], calendar: Calendar) -> [Charts.InsulinDay] {
        if !deliveries.isEmpty {
            let days = Dictionary(grouping: deliveries) { calendar.startOfDay(for: $0.start) }
            return days.keys.sorted().map { day in
                let list = days[day]!
                return Charts.InsulinDay(day: day,
                                         bolus: list.filter { $0.kind == .bolus }.reduce(0) { $0 + $1.units },
                                         basal: list.filter { $0.kind == .basal }.reduce(0) { $0 + $1.units })
            }
        }
        let days = Dictionary(grouping: meals.filter { $0.bolus > 0 }) { calendar.startOfDay(for: $0.date) }
        return days.keys.sorted().map { Charts.InsulinDay(day: $0, bolus: days[$0]!.reduce(0) { $0 + $1.bolus }, basal: 0) }
    }

    /// Temps par zone, en % : < 54, 54–70, 70–180, 180–250, > 250.
    static func zones(_ values: [Double]) -> [Double] {
        guard !values.isEmpty else { return [0, 0, 0, 0, 0] }
        let n = Double(values.count)
        func share(_ test: (Double) -> Bool) -> Double { Double(values.filter(test).count) / n * 100 }
        return [share { $0 < 54 }, share { $0 >= 54 && $0 < 70 }, share { $0 >= 70 && $0 <= 180 },
                share { $0 > 180 && $0 <= 250 }, share { $0 > 250 }]
    }

    private static func indicators(_ current: [GlucoseReading], _ before: [GlucoseReading]) -> [Charts.Indicator] {
        func stats(_ readings: [GlucoseReading]) -> [String: String] {
            let values = readings.map(\.mgdl)
            guard !values.isEmpty else { return [:] }
            let mean = values.reduce(0, +) / Double(values.count)
            let sd = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            let z = zones(values)
            return ["n": "\(values.count)", "mean": fr(mean, 0), "gmi": fr(3.31 + 0.02392 * mean, 1), "cv": fr(sd / mean * 100, 0),
                    "tir": fr(z[2], 0), "tbr": fr(z[0] + z[1], 1), "tbr54": fr(z[0], 1), "tar": fr(z[3] + z[4], 0), "tar250": fr(z[4], 0)]
        }
        let now = stats(current), old = stats(before)
        let rows = [("Mesures du capteur", "n"), ("Moyenne (mg/dL)", "mean"), ("GMI (%, estimation de l'HbA1c)", "gmi"),
                    ("Variabilité CV (%)", "cv"), ("Temps dans la cible 70–180 (%)", "tir"), ("Sous 70 (%)", "tbr"),
                    ("Sous 54 (%)", "tbr54"), ("Au-dessus de 180 (%)", "tar"), ("Au-dessus de 250 (%)", "tar250")]
        return rows.map { Charts.Indicator(label: $0.0, current: now[$0.1] ?? "n/d", previous: old[$0.1] ?? "n/d") }
    }

    private static func summary(_ charts: Charts, meals: [Meal], interval: DateInterval, calendar: Calendar) -> [String] {
        let dayCount = max(1, Int((interval.duration / 86_400).rounded(.up)))
        var lines: [String] = []
        if charts.tracksGlucose {
            let readings = charts.buckets.reduce(0) { $0 + $1.count }
            lines.append("Couverture du capteur : \(fr(min(100, Double(readings) / (Double(dayCount) * 288) * 100), 0)) %")
            lines.append("Hypoglycémies (< 70) : \(charts.hypos.count) épisodes, dont \(charts.hypos.filter { $0.context == "nuit" }.count) la nuit (0 h–6 h) ; "
                + "\(charts.hypos.filter { $0.extreme < 54 }.count) sous 54")
            lines.append("Hyperglycémies (> 250) : \(charts.hyperCount) épisodes")
            if !charts.insulin.isEmpty {
                let n = Double(charts.insulin.count)
                let bolus = charts.insulin.reduce(0) { $0 + $1.bolus } / n, basal = charts.insulin.reduce(0) { $0 + $1.basal } / n
                lines.append("Insuline par jour (moyenne sur \(charts.insulin.count) j) : \(fr(bolus + basal, 1)) U, dont bolus \(fr(bolus, 1)) U et basale \(fr(basal, 1)) U")
            }
        }
        if !charts.nutrition.isEmpty {
            let n = Double(charts.nutrition.count)
            lines.append("Repas saisis : \(meals.count) sur \(charts.nutrition.count) jours sur \(dayCount) ; par jour : glucides \(fr(charts.nutrition.reduce(0) { $0 + $1.carbs } / n, 0)) g, "
                + "protéines \(fr(charts.nutrition.reduce(0) { $0 + $1.protein } / n, 0)) g, \(fr(charts.nutrition.reduce(0) { $0 + $1.kcal } / n, 0)) kcal")
        }
        if let first = charts.weights.first, let last = charts.weights.last {
            lines.append("Poids : \(fr(last.value, 1)) kg (\(charts.weights.count) pesées ; \(last.value >= first.value ? "+" : "")\(fr(last.value - first.value, 1)) kg sur la période)")
        }
        if !charts.nights.isEmpty {
            let observant = charts.nights.filter { $0.hours >= 4 }.count
            lines.append("PPC (myAir) : \(charts.nights.count) nuits, masque ≥ 4 h : \(observant) (\(fr(Double(observant) / Double(charts.nights.count) * 100, 0)) %)")
        }
        return lines
    }

    // MARK: Annexes

    /// Tableaux détaillés de fin de PDF, seulement ceux qui ont des lignes.
    static func annexes(_ inputs: ReportInputs, interval: DateInterval, calendar: Calendar = .current) -> [Table] {
        let review = inputs.review
        let glucose = review.settings.tracksGlucose
        let sensor = review.readings.filter { $0.source.isSensor && interval.contains($0.date) }.sorted { $0.date < $1.date }
        let meals = review.meals.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
        let deliveries = inputs.deliveries.filter { interval.contains($0.start) }.sorted { $0.start < $1.start }
        let days = dayList(interval, calendar: calendar)
        var tables: [Table] = []

        if glucose, !sensor.isEmpty {
            let byDay = Dictionary(grouping: sensor) { calendar.startOfDay(for: $0.date) }
            tables.append(Table(
                title: "Glycémie par jour",
                note: "Mesures du capteur, en mg/dL ; temps par zone en % de la journée. Couverture : part des 288 mesures attendues par jour.",
                header: ["Jour", "Mesures", "Couv. %", "Moy.", "Min", "Max", "70–180", "< 70", "< 54", "> 180", "> 250"],
                rows: days.map { day in
                    let values = (byDay[day] ?? []).map(\.mgdl)
                    guard !values.isEmpty else { return [shortDay(day, calendar), "0", "0"] + Array(repeating: "", count: 8) }
                    let z = zones(values)
                    return [shortDay(day, calendar), "\(values.count)", fr(min(100, Double(values.count) / 288 * 100), 0),
                            fr(values.reduce(0, +) / Double(values.count), 0), fr(values.min()!, 0), fr(values.max()!, 0),
                            fr(z[2], 0), fr(z[0] + z[1], 1), fr(z[0], 1), fr(z[3] + z[4], 0), fr(z[4], 0)]
                },
                widths: [1.6, 1.1, 1, 1, 1, 1, 1, 1, 1, 1, 1]))
        }

        let mealsByDay = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }
        let insulin = Dictionary(insulinDays(deliveries, meals: meals, calendar: calendar).map { ($0.day, $0) }) { first, _ in first }
        let weights = Dictionary(grouping: review.weights.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
        let foodRows: [[String]] = days.compactMap { day in
            let list = mealsByDay[day] ?? []
            let dose = insulin[day]
            let weight = weights[day]?.max { $0.date < $1.date }?.kg
            guard !list.isEmpty || dose != nil || weight != nil else { return nil }
            let t = DayTotals(meals: list)
            var row = [shortDay(day, calendar)]
            if glucose { row += [dose.map { fr($0.bolus, 1) } ?? "", dose.map { fr($0.basal, 1) } ?? "", dose.map { fr($0.bolus + $0.basal, 1) } ?? ""] }
            row += ["\(list.count)"]
            row += list.isEmpty ? Array(repeating: "", count: 5)
                : [fr(t.carbs, 0), fr(t.protein, 0), fr(t.kcal, 0), fr(t.salt, 1), fr(list.reduce(0) { $0 + $1.alcohol }, 0)]
            return row + [weight.map { fr($0, 1) } ?? ""]
        }
        tables.append(Table(
            title: glucose ? "Insuline et alimentation par jour" : "Alimentation par jour",
            note: glucose ? (deliveries.isEmpty ? "Insuline : bolus saisis avec les repas (pas de données de pompe)." : "Insuline délivrée d'après Loop (bolus, dont automatiques, et basale).") : "",
            header: ["Jour"] + (glucose ? ["Bolus U", "Basale U", "Total U"] : []) + ["Repas", "Gluc. g", "Prot. g", "kcal", "Sel g", "Alcool g", "Poids kg"],
            rows: foodRows,
            widths: [1.6] + (glucose ? [1, 1, 1] : []) + [0.8, 1, 1, 1, 0.8, 0.9, 1]))

        let vitals = review.vitals.days.filter { interval.contains($0.day) }.sorted { $0.day < $1.day }
        var vitalColumns: [(String, (DailyVitals) -> String?)] = []
        if review.settings.readEnabled {
            vitalColumns += [("Pas", { $0.steps.map { fr($0, 0) } }), ("kcal act.", { $0.activeKcal.map { fr($0, 0) } }),
                             ("Sport min", { $0.workoutMinutes.map { fr($0, 0) } })]
        }
        vitalColumns += [("Sommeil h", { $0.sleep.map { fr($0.asleepMinutes / 60, 1) } }),
                         ("Cœur repos", { $0.restingHeartRate.map { fr($0, 0) } }),
                         ("O₂ moy. %", { $0.oxygenMean.map { fr($0, 1) } }),
                         ("O₂ min %", { $0.oxygenMin.map { fr($0, 1) } }),
                         ("Resp./min", { $0.respiratoryRate.map { fr($0, 1) } })]
        vitalColumns = vitalColumns.filter { column in vitals.contains { column.1($0) != nil } }
        if !vitalColumns.isEmpty {
            tables.append(Table(
                title: "Mesures de la montre par jour",
                header: ["Jour"] + vitalColumns.map(\.0),
                rows: vitals.compactMap { day in
                    let cells = vitalColumns.map { $0.1(day) ?? "" }
                    return cells.allSatisfy(\.isEmpty) ? nil : [shortDay(day.day, calendar)] + cells
                },
                widths: [1.6] + vitalColumns.map { _ in 1 }))
        }

        if glucose {
            tables.append(Table(
                title: "Hypoglycémies (< 70 mg/dL)",
                note: "Un épisode = mesures consécutives sous 70 ; un trou de plus de 20 min les sépare. Nuit : début entre 0 h et 6 h ; repas : dans les 3 h après un repas.",
                header: ["Début", "Durée min", "Plus basse", "Niveau", "Contexte"],
                rows: MedicalReport.episodeList(sensor, meals: meals, calendar: calendar, low: true) { $0 < MedicalReport.hypoMgdl }.map {
                    [stamp($0.start, calendar), fr($0.minutes, 0), fr($0.extreme, 0), $0.extreme < 54 ? "2 (< 54)" : "1 (54–69)", $0.context]
                },
                widths: [2, 1, 1, 1, 1]))
            tables.append(Table(
                title: "Hyperglycémies (> 250 mg/dL)",
                header: ["Début", "Durée min", "Plus haute", "Contexte"],
                rows: MedicalReport.episodeList(sensor, meals: meals, calendar: calendar, low: false) { $0 > MedicalReport.hyperMgdl }.map {
                    [stamp($0.start, calendar), fr($0.minutes, 0), fr($0.extreme, 0), $0.context]
                },
                widths: [2, 1, 1, 1]))
            tables.append(Table(
                title: "Bolus délivrés (hors bolus automatiques)",
                note: "D'après Loop. Les bolus automatiques sont comptés par jour dans « Insuline et alimentation par jour ».",
                header: ["Date", "Unités"],
                rows: deliveries.filter { $0.kind == .bolus && !$0.automatic && $0.units > 0 }.map { [stamp($0.start, calendar), fr($0.units, 2)] },
                widths: [2, 1]))
            tables.append(Table(
                title: "Basales au stylo",
                header: ["Date", "Unités", "Insuline"],
                rows: inputs.penBasals.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
                    .map { [stamp($0.date, calendar), fr($0.units, 1), $0.insulin] },
                widths: [2, 1, 2]))
        }

        tables.append(Table(
            title: "Journal des repas",
            header: ["Date", "Moment", "Gluc. g", "Prot. g", "kcal"] + (glucose ? ["Glyc.", "Bolus U"] : []) + ["Aliments"],
            rows: meals.map { meal in
                var row = [stamp(meal.date, calendar), meal.resolvedMoment.label, fr(meal.carbs, 0), fr(meal.protein, 0), fr(meal.kcal, 0)]
                if glucose { row += [meal.glucose.map { fr($0, 0) } ?? "", meal.bolus > 0 ? fr(meal.bolus, 2) : ""] }
                return row + [meal.items.map { clean($0.foodName) }.joined(separator: ", ")]
            },
            widths: [1.9, 1.5, 0.8, 0.8, 0.8] + (glucose ? [0.7, 0.8] : []) + [4]))
        tables.append(Table(title: "Pesées", header: ["Date", "kg"],
                            rows: review.weights.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
                                .map { [stamp($0.date, calendar), fr($0.kg, 1)] },
                            widths: [2, 1]))
        tables.append(Table(
            title: "Nuits de PPC (myAir)",
            note: "Observance : masque porté au moins 4 h.",
            header: ["Nuit", "Masque h", "IAH", "Fuites", "Score", "≥ 4 h"],
            rows: review.myAirNights.filter { night in night.date.map { interval.contains($0) } ?? false }
                .sorted { $0.startDate < $1.startDate }.map { night in
                    let hours = night.totalUsage.map { $0 / 60 }
                    return [night.startDate, hours.map { fr($0, 1) } ?? "", night.ahi.map { fr($0, 1) } ?? "",
                            night.leakPercentile.map { fr($0, 0) } ?? "", night.sleepScore.map { fr($0, 0) } ?? "",
                            hours.map { $0 >= 4 ? "oui" : "non" } ?? ""]
                },
            widths: [1.6, 1, 1, 1, 1, 1]))
        return tables.filter { !$0.rows.isEmpty }
    }

    private static func dayList(_ interval: DateInterval, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end, let next = calendar.date(byAdding: .day, value: 1, to: day) {
            days.append(day)
            day = next
        }
        return days
    }

    /// « lun. 03/11 » : jour court, lisible dans un tableau.
    static func shortDay(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.weekday, .day, .month], from: date)
        let names = ["dim.", "lun.", "mar.", "mer.", "jeu.", "ven.", "sam."]
        return String(format: "%@ %02d/%02d", names[((c.weekday ?? 1) - 1) % 7], c.day ?? 0, c.month ?? 0)
    }

    // MARK: Mise en forme

    /// Nombre à la française : virgule décimale.
    static func fr(_ value: Double, _ digits: Int) -> String {
        MedicalReport.num(value, digits).replacingOccurrences(of: ".", with: ",")
    }

    /// « 11/11/26 14:05 ».
    static func stamp(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%02d/%02d/%02d %02d:%02d", c.day ?? 0, c.month ?? 0, (c.year ?? 0) % 100, c.hour ?? 0, c.minute ?? 0)
    }

    private static func frenchDay(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))
    }

    private static func clean(_ name: String) -> String {
        String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(60))
    }
}
