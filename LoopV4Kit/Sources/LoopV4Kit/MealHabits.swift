import Foundation

// Habitudes de repas (spec § 4 et § 4 bis) : heure habituelle, quantité basse et montée habituelle,
// par moment et par type de jour. Fonctions pures.

/// Type de jour : André travaille en semaine, mange parfois plus tard le week-end et les jours fériés.
public enum DayKind: String, Codable, Equatable, Sendable, CaseIterable {
    case workday, weekend

    /// Samedi, dimanche et jours fériés français (fixes, lundi de Pâques, Ascension, lundi de Pentecôte) = week-end.
    public static func of(_ date: Date, timeZone: TimeZone) -> DayKind {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .weekday], from: date)
        guard let year = c.year, let month = c.month, let day = c.day, let weekday = c.weekday else { return .weekend }
        if weekday == 1 || weekday == 7 { return .weekend }
        let fixed = [(1, 1), (5, 1), (5, 8), (7, 14), (8, 15), (11, 1), (11, 11), (12, 25)]
        if fixed.contains(where: { $0.0 == month && $0.1 == day }) { return .weekend }
        // Fêtes mobiles : Pâques + 1, + 39, + 50 jours.
        let easter = easterSunday(year)
        guard let easterDate = cal.date(from: DateComponents(year: year, month: easter.month, day: easter.day)),
              let today = cal.date(from: DateComponents(year: year, month: month, day: day)) else { return .weekend }
        let offset = cal.dateComponents([.day], from: easterDate, to: today).day
        return [1, 39, 50].contains(offset) ? .weekend : .workday
    }

    /// Dimanche de Pâques grégorien (algorithme de Meeus/Jones/Butcher).
    static func easterSunday(_ y: Int) -> (month: Int, day: Int) {
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4
        let f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        return ((h + l - 7 * m + 114) / 31, (h + l - 7 * m + 114) % 31 + 1)
    }
}

/// Habitude d'un moment de repas pour un type de jour.
public struct MealHabit: Codable, Equatable, Sendable {
    public var moment: MealMoment
    public var dayKind: DayKind
    /// Heure et minute locales du début habituel.
    public var usualStart: DateComponents
    /// Estimation basse des glucides, en g.
    public var estimatedCarbs: Double
    /// Montée habituelle après le repas, en mg/dL.
    public var usualRise: Double
    /// Repas connus pour ce moment sur 90 jours, tous types de jour.
    public var knownMeals: Int
    /// Moins de 30 repas connus : pas de dose de repas automatique.
    public var insufficientHistory: Bool

    public init(moment: MealMoment, dayKind: DayKind, usualStart: DateComponents, estimatedCarbs: Double,
                usualRise: Double, knownMeals: Int, insufficientHistory: Bool) {
        self.moment = moment
        self.dayKind = dayKind
        self.usualStart = usualStart
        self.estimatedCarbs = estimatedCarbs
        self.usualRise = usualRise
        self.knownMeals = knownMeals
        self.insufficientHistory = insufficientHistory
    }
}

public enum MealHabits {
    // Valeurs de la spec.
    static let historyDays = 90.0
    static let minMealsPerDayKind = 15        // sinon tous jours confondus
    static let minKnownMeals = 30             // § 4 : sinon pas de dose automatique
    static let recentDays = 14.0              // poids 2 pour les repas récents
    // Centile de l'estimation basse et décalage des heures habituelles : réglables (`AlgorithmSettings`).
    // Montée habituelle : valeurs retenues pour cette tâche.
    static let defaultRise = 60.0             // mg/dL, moins de 3 repas avec glycémie
    static let minRiseSamples = 3
    static let riseHours = 2.0
    static let baselineMinutes = 10.0

    public static func habits(meals: [MealRecord], glucose: [GlucosePoint], now: Date,
                              timeZone: TimeZone, settings: AlgorithmSettings = .default) -> [MealHabit] {
        let start = now.addingTimeInterval(-historyDays * 86400)
        // Repas incohérents (NaN, négatifs, nuls) ou hors des 90 jours : ignorés.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let valid = cleanedBreakfasts(
            meals.filter { $0.date >= start && $0.date <= now && $0.carbs.isFinite && $0.carbs > 0 }, calendar: cal)

        var result: [MealHabit] = []
        for moment in MealMoment.allCases {
            let all = valid.filter { $0.moment == moment }
            guard !all.isEmpty else { continue }
            for kind in DayKind.allCases {
                let own = all.filter { DayKind.of($0.date, timeZone: timeZone) == kind }
                let sample = own.count >= minMealsPerDayKind ? own : all
                guard let carbs = weightedLowQuartile(sample, now: now, quantile: settings.carbPercentile),
                      let largest = sample.map(\.carbs).max() else { continue }
                let minutes = median(sample.map { meal -> Double in
                    let c = cal.dateComponents([.hour, .minute], from: meal.date)
                    return Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
                })
                // Décalage réglable (± 60 min), sans sortir de la journée.
                let shifted = min(1439, max(0, minutes + settings.usualStartOffset(moment)))
                // Valeur incohérente (NaN) : pas d'habitude pour ce moment plutôt qu'un plantage.
                guard let startMinute = SafeNumbers.int(shifted.rounded(.down)) else { continue }
                result.append(MealHabit(
                    moment: moment, dayKind: kind,
                    usualStart: DateComponents(hour: startMinute / 60, minute: startMinute % 60),
                    estimatedCarbs: min(carbs, largest / 2),
                    usualRise: usualRise(sample, glucose: glucose),
                    knownMeals: all.count,
                    insufficientHistory: all.count < minKnownMeals))
            }
        }
        return result
    }

    static let breakfastEarliest = 5 * 60          // 5 h 00
    static let breakfastLatest = 11 * 60 + 30      // 11 h 30
    static let sameMealMinutes = 45.0              // deux saisies à moins de 45 min : le même repas

    /// Petits-déjeuners nettoyés pour les habitudes : saisies « petit-déjeuner » hors de 5 h – 11 h 30 ignorées
    /// (moment mal étiqueté), saisies à moins de 45 min de la précédente fusionnées (heure de la première,
    /// glucides additionnés). Les autres moments sont rendus tels quels.
    static func cleanedBreakfasts(_ meals: [MealRecord], calendar cal: Calendar) -> [MealRecord] {
        let others = meals.filter { $0.moment != .breakfast }
        let breakfasts = meals.filter { meal in
            guard meal.moment == .breakfast else { return false }
            let c = cal.dateComponents([.hour, .minute], from: meal.date)
            let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            return minutes >= breakfastEarliest && minutes <= breakfastLatest
        }.sorted { $0.date < $1.date }
        var merged: [MealRecord] = []
        for meal in breakfasts {
            if let last = merged.last, meal.date.timeIntervalSince(last.date) < sameMealMinutes * 60 {
                merged[merged.count - 1].carbs += meal.carbs
            } else {
                merged.append(meal)
            }
        }
        return others + merged
    }

    /// Centile pondéré (25e par défaut ; poids 2 pour les repas de moins de 14 jours) : premier repas, trié par
    /// glucides, dont le poids cumulé atteint ce centile du total.
    static func weightedLowQuartile(_ meals: [MealRecord], now: Date,
                                    quantile: Double = AlgorithmSettings.default.carbPercentile) -> Double? {
        let weighted = meals.map { ($0.carbs, now.timeIntervalSince($0.date) < recentDays * 86400 ? 2.0 : 1.0) }
            .sorted { $0.0 < $1.0 }
        let total = weighted.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var cumulative = 0.0
        for (carbs, weight) in weighted {
            cumulative += weight
            if cumulative >= quantile * total { return carbs }
        }
        return weighted.last?.0
    }

    /// Médiane des montées (pic sur 2 h − glycémie au début à 10 min près) ; moins de 3 repas → 60 mg/dL.
    static func usualRise(_ meals: [MealRecord], glucose: [GlucosePoint]) -> Double {
        let points = glucose.filter { $0.mgdl.isFinite }
        let rises: [Double] = meals.compactMap { meal in
            let near = points.filter { abs($0.date.timeIntervalSince(meal.date)) <= baselineMinutes * 60 }
            guard let base = near.min(by: {
                abs($0.date.timeIntervalSince(meal.date)) < abs($1.date.timeIntervalSince(meal.date))
            }) else { return nil }
            let end = meal.date.addingTimeInterval(riseHours * 3600)
            guard let peak = points.filter({ $0.date >= meal.date && $0.date <= end }).map(\.mgdl).max() else {
                return nil
            }
            return peak - base.mgdl
        }
        return rises.count >= minRiseSamples ? median(rises) : defaultRise
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}
