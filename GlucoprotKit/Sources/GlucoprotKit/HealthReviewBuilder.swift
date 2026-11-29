import Foundation

/// Données du bilan : tout ce que le calcul lit, rassemblé pour rester pur et testable.
struct ReviewInputs {
    var readings: [GlucoseReading]
    var meals: [Meal]
    var weights: [WeightEntry]
    var vitals: VitalsCache
    var present: Set<Vital>
    var myAirNights: [MyAirNight]
    var settings: Settings

    @MainActor
    static func current(store: Store) -> ReviewInputs {
        ReviewInputs(readings: store.glucoseReadings, meals: store.meals, weights: store.weights,
                     vitals: HealthVitals.shared.cache,
                     present: HealthVitals.shared.present(settings: store.settings),
                     myAirNights: SleepNights.merged(store.sleepNights, MyAirService.shared.report?.nights ?? []),
                     settings: store.settings)
    }
}

/// Valeur moyenne d'une constante sur une semaine ou un mois de la période.
struct SeriesPoint: Equatable {
    let start: Date
    let value: Double
}

/// Une constante dans le bilan : période actuelle, précédente, tendance et courbe.
struct ConstantReview: Identifiable, Equatable {
    let constant: Constant
    let current: Summary?
    let previous: Summary?
    let trend: Trend
    let outOfReference: Bool
    let series: [SeriesPoint]

    var id: Constant { constant }
}

struct HealthReviewResult {
    let label: String
    let improving: [ConstantReview]
    let worsening: [ConstantReview]
    let watch: [ConstantReview]
    let themes: [(theme: ReviewTheme, items: [ConstantReview])]
}

/// Calcul pur du bilan de santé.
enum HealthReviewBuilder {
    /// Un jour de glycémie compte à partir de 24 mesures du capteur.
    static let sensorReadingsPerDay = 24

    // MARK: Résumés

    static func summary(_ c: Constant, in interval: DateInterval, inputs: ReviewInputs,
                        calendar: Calendar = .current) -> Summary? {
        let days = dayStarts(interval, calendar: calendar)
        guard !days.isEmpty else { return nil }
        let dayCount = Double(days.count)
        let vitalDays = inputs.vitals.days.filter { inInterval($0.day, interval, calendar) }

        switch c {
        case .timeInRange, .timeBelow70, .glucoseVariability, .gmi:
            return glucoseSummary(c, interval: interval, days: days, inputs: inputs, calendar: calendar)

        case .weight:
            let values = inputs.weights.filter { inInterval($0.date, interval) }.map(\.kg)
            guard !values.isEmpty else { return nil }
            return Summary(value: mean(values), coverage: values.count >= 2 ? 1 : 0)

        case .restingHeartRate, .nightHeartRate, .heartRateVariability, .sleep, .nightRespiratoryRate:
            guard let vital = c.vital else { return nil }
            let values = vitalDays.compactMap { $0.value(vital) }
            guard !values.isEmpty else { return nil }
            return Summary(value: mean(values), coverage: min(1, Double(values.count) / dayCount))

        case .nightOxygen:
            let nights = vitalDays.filter { $0.oxygenMean != nil }
            guard !nights.isEmpty else { return nil }
            let low = nights.filter { ($0.oxygenMin ?? 100) < 90 }.count
            return Summary(value: mean(nights.compactMap(\.oxygenMean)), coverage: min(1, Double(nights.count) / dayCount),
                           secondary: Double(low))

        case .vo2Max:
            guard let last = vitalDays.last(where: { $0.vo2Max != nil })?.vo2Max else { return nil }
            return Summary(value: last, coverage: 1)

        case .bloodPressure:
            let measured = vitalDays.filter { $0.systolic != nil }
            guard !measured.isEmpty else { return nil }
            let diastolic = measured.compactMap(\.diastolic)
            return Summary(value: mean(measured.compactMap(\.systolic)), coverage: measured.count >= 3 ? 1 : 0,
                           secondary: diastolic.isEmpty ? nil : mean(diastolic))

        case .heartEvents:
            guard !vitalDays.isEmpty else { return nil }
            return Summary(value: Double(vitalDays.reduce(0) { $0 + $1.heartEvents.count }), coverage: 1)

        case .wristTemperature:
            return temperatureGap(interval: interval, inputs: inputs, calendar: calendar)

        case .ahi, .maskUsage:
            let nights = inputs.myAirNights.filter { night in night.date.map { inInterval($0, interval) } ?? false }
            let values = nights.compactMap { c == .ahi ? $0.ahi : $0.totalUsage.map { $0 / 60 } }
            guard !values.isEmpty else { return nil }
            return Summary(value: mean(values), coverage: min(1, Double(values.count) / dayCount))

        case .carbs, .kcal, .protein, .salt, .alcohol:
            var perDay: [Date: [Meal]] = [:]
            for meal in inputs.meals where inInterval(meal.date, interval) {
                perDay[calendar.startOfDay(for: meal.date), default: []].append(meal)
            }
            guard !perDay.isEmpty else { return nil }
            let totals = perDay.values.map { meals in
                meals.reduce(0.0) { sum, meal in
                    switch c {
                    case .carbs: sum + meal.carbs
                    case .kcal: sum + meal.kcal
                    case .protein: sum + meal.protein
                    case .salt: sum + meal.salt
                    default: sum + meal.alcohol / 10   // un verre = 10 g d'alcool pur
                    }
                }
            }
            return Summary(value: mean(totals), coverage: min(1, Double(perDay.count) / dayCount))

        case .activeMinutes, .steps:
            // Lecture de l'activité coupée : le cache peut rester sur le disque, on ne l'utilise plus.
            guard inputs.settings.readEnabled else { return nil }
            let stepDays = vitalDays.compactMap(\.steps)
            if c == .steps {
                guard !stepDays.isEmpty else { return nil }
                return Summary(value: mean(stepDays), coverage: min(1, Double(stepDays.count) / dayCount))
            }
            let workoutMinutes = vitalDays.reduce(0) { $0 + ($1.workoutMinutes ?? 0) }
            guard !stepDays.isEmpty || workoutMinutes > 0 else { return nil }
            return Summary(value: workoutMinutes / (dayCount / 7), coverage: min(1, Double(stepDays.count) / dayCount))
        }
    }

    private static func glucoseSummary(_ c: Constant, interval: DateInterval, days: [Date], inputs: ReviewInputs,
                                       calendar: Calendar) -> Summary? {
        let sensor = inputs.readings.filter { $0.source.isSensor && inInterval($0.date, interval) }
        guard !sensor.isEmpty else { return nil }
        let values = sensor.map(\.mgdl)
        let perDay = Dictionary(grouping: sensor, by: { calendar.startOfDay(for: $0.date) })
        let fullDays = perDay.values.filter { $0.count >= sensorReadingsPerDay }.count
        let coverage = min(1, Double(fullDays) / Double(days.count))
        let count = Double(values.count)
        let average = mean(values)
        switch c {
        case .timeInRange:
            return Summary(value: Double(values.filter { $0 >= 70 && $0 <= 180 }.count) / count * 100, coverage: coverage)
        case .timeBelow70:
            return Summary(value: Double(values.filter { $0 < 70 }.count) / count * 100, coverage: coverage,
                           secondary: Double(values.filter { $0 < 54 }.count) / count * 100)
        case .glucoseVariability:
            let variance = values.reduce(0) { $0 + ($1 - average) * ($1 - average) } / count
            return Summary(value: average > 0 ? variance.squareRoot() / average * 100 : 0, coverage: coverage)
        default:
            return Summary(value: 3.31 + 0.02392 * average, coverage: coverage)
        }
    }

    /// Écart de la dernière nuit à la moyenne des 30 jours qui la précèdent.
    private static func temperatureGap(interval: DateInterval, inputs: ReviewInputs, calendar: Calendar) -> Summary? {
        let days = inputs.vitals.days.filter { inInterval($0.day, interval, calendar) && $0.wristTemperature != nil }
        guard let last = days.last, let value = last.wristTemperature,
              let from = calendar.date(byAdding: .day, value: -30, to: last.day) else { return nil }
        let baseline = inputs.vitals.days.filter { $0.day >= from && $0.day < last.day }.compactMap(\.wristTemperature)
        guard !baseline.isEmpty else { return nil }
        let total = Double(dayStarts(interval, calendar: calendar).count)
        return Summary(value: value - mean(baseline), coverage: min(1, Double(days.count) / total))
    }

    // MARK: Constantes visibles

    static func visibleConstants(inputs: ReviewInputs, now: Date, calendar: Calendar = .current) -> [Constant] {
        let from = calendar.date(byAdding: .day, value: -VitalsCache.presenceDays, to: calendar.startOfDay(for: now))!
        let recent = DateInterval(start: from, end: max(now, from))
        let hasSensor = inputs.readings.contains { $0.source.isSensor && inInterval($0.date, recent) }
        let hasMeals = inputs.meals.contains { inInterval($0.date, recent) }
        let hasSteps = inputs.settings.readEnabled && inputs.vitals.days.contains { inInterval($0.day, recent, calendar) && $0.steps != nil }
        return Constant.allCases.filter { c in
            switch c.theme {
            case .glucose: return inputs.settings.tracksGlucose && hasSensor
            case .nutrition: return hasMeals
            case .activity: return hasSteps
            default: break
            }
            if c == .weight { return !inputs.weights.isEmpty }
            if c == .ahi || c == .maskUsage { return !inputs.myAirNights.isEmpty }
            if let vital = c.vital { return inputs.present.contains(vital) }
            return false
        }
    }

    // MARK: Bilan

    static func review(period: ReviewPeriod, inputs: ReviewInputs, now: Date,
                       calendar: Calendar = .current) -> HealthReviewResult {
        review(current: period.interval(now: now, calendar: calendar), previous: period.previous(now: now, calendar: calendar),
               label: period.label, bucket: period.bucket, inputs: inputs, now: now, calendar: calendar)
    }

    static func review(current: DateInterval, previous: DateInterval, label: String, bucket: Calendar.Component,
                       inputs: ReviewInputs, now: Date, calendar: Calendar = .current) -> HealthReviewResult {
        let reviews: [ConstantReview] = visibleConstants(inputs: inputs, now: now, calendar: calendar).map { c in
            let latest = summary(c, in: current, inputs: inputs, calendar: calendar)
            let before = summary(c, in: previous, inputs: inputs, calendar: calendar)
            let trend = ReviewRules.trend(c, current: latest, previous: before, settings: inputs.settings)
            let out = latest.map { ReviewRules.isOutOfReference(c, current: $0, settings: inputs.settings) } ?? false
            return ConstantReview(constant: c, current: latest, previous: before, trend: trend, outOfReference: out,
                                  series: series(c, in: current, bucket: bucket, inputs: inputs, calendar: calendar))
        }
        let themes: [(theme: ReviewTheme, items: [ConstantReview])] = ReviewTheme.allCases.compactMap { theme in
            let items = reviews.filter { $0.constant.theme == theme }
            return items.isEmpty ? nil : (theme: theme, items: items)
        }
        return HealthReviewResult(
            label: label,
            improving: reviews.filter { $0.trend == .improving },
            worsening: reviews.filter { $0.trend == .worsening },
            watch: reviews.filter { $0.trend != .improving && $0.trend != .worsening && $0.outOfReference && ($0.current?.coverage ?? 0) >= ReviewRules.minimumCoverage },
            themes: themes)
    }

    /// Moyenne par semaine ou par mois de la période actuelle.
    private static func series(_ c: Constant, in interval: DateInterval, bucket: Calendar.Component,
                               inputs: ReviewInputs, calendar: Calendar) -> [SeriesPoint] {
        var points: [SeriesPoint] = []
        var start = interval.start
        while start < interval.end {
            let next = calendar.date(byAdding: bucket, value: 1, to: start) ?? interval.end
            let end = min(next, interval.end)
            if let value = summary(c, in: DateInterval(start: start, end: end), inputs: inputs, calendar: calendar)?.value {
                points.append(SeriesPoint(start: start, value: value))
            }
            guard next > start else { break }
            start = next
        }
        return points
    }

    // MARK: Phrases

    /// « Cœur au repos : 68 → 63 bpm (3 mois) » avec tendance ; « Temps dans la cible : 64 % (repère ≥ 70 %) » hors repère.
    static func sentence(_ r: ConstantReview, label: String, settings: Settings) -> String {
        let c = r.constant
        func text(_ value: Double) -> String { value.fr(c.digits) }
        let unit = c.unit.isEmpty ? "" : (c.unit == "%" ? " %" : " \(c.unit)")
        guard let now = r.current else { return "\(c.label) : pas assez de données" }
        if (r.trend == .improving || r.trend == .worsening), let before = r.previous {
            return "\(c.label) : \(text(before.value)) → \(text(now.value))\(unit) (\(label))"
        }
        if r.outOfReference {
            let reference = displayedReference(ReviewRules.reference(c, settings: settings).text)
            if !reference.isEmpty {
                return "\(c.label) : \(text(now.value))\(unit) (\(reference))"
            }
        }
        return "\(c.label) : \(text(now.value))\(unit)"
    }

    /// Repère sans sa parenthèse d'explication, précédé de « repère » (sauf s'il commence déjà par ce mot).
    private static func displayedReference(_ text: String) -> String {
        let short = text.components(separatedBy: " (").first ?? text
        guard !short.isEmpty else { return "" }
        return short.hasPrefix("repère") ? short : "repère \(short)"
    }

    // MARK: Sommeil

    /// Moyenne des phases des nuits qui en ont, nil sinon.
    static func sleepStages(in interval: DateInterval, inputs: ReviewInputs) -> SleepStages? {
        let stages = inputs.vitals.days.filter { interval.contains($0.day) }.compactMap { $0.sleep?.stages }
        guard !stages.isEmpty else { return nil }
        let count = Double(stages.count)
        return SleepStages(deep: stages.reduce(0) { $0 + $1.deep } / count,
                           rem: stages.reduce(0) { $0 + $1.rem } / count,
                           core: stages.reduce(0) { $0 + $1.core } / count)
    }

    // MARK: Aides

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    private static func inInterval(_ date: Date, _ interval: DateInterval) -> Bool {
        date >= interval.start && date < interval.end
    }

    /// Jour (début de journée) dans l'intervalle, borne de fin exclue.
    private static func inInterval(_ day: Date, _ interval: DateInterval, _ calendar: Calendar) -> Bool {
        day >= calendar.startOfDay(for: interval.start) && day < interval.end
    }

    /// Débuts de journée couverts par l'intervalle (le dernier jour peut être entamé).
    private static func dayStarts(_ interval: DateInterval, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }
}
