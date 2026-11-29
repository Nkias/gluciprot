import Foundation

/// Habitude de mode de vie comparée jour avec / jour sans.
enum Habit: String, CaseIterable {
    case richDinner, lateMeal, alcohol, workout, activeDay, shortNight, highAHI, fattyDinner

    var phrase: String {
        switch self {
        case .richDinner: "Les soirs où le dîner dépasse 80 g de glucides"
        case .lateMeal: "Les soirs où tu manges après 21 h"
        case .alcohol: "Les jours avec alcool"
        case .workout: "Les jours avec une séance de sport"
        case .activeDay: "Les jours plus actifs que d'habitude"
        case .shortNight: "Les nuits de moins de 6 h"
        case .highAHI: "Les nuits avec un IAH au-dessus de 5"
        case .fattyDinner: "Les soirs où le dîner est plus gras que d'habitude"
        }
    }
}

/// Effet observé la nuit ou le lendemain.
enum LinkEffect: String, CaseIterable {
    case nightHeartRate, nightHRV, nightGlucose, nightTimeInRange, nightHypo, wakeGlucose, sleepDuration, nextRestingHeartRate

    var phrase: String {
        switch self {
        case .nightHeartRate: "ton cœur la nuit"
        case .nightHRV: "ta variabilité cardiaque la nuit"
        case .nightGlucose: "ta glycémie de la nuit"
        case .nightTimeInRange: "ton temps dans la cible la nuit"
        case .nightHypo: "une hypo la nuit"
        case .wakeGlucose: "ta glycémie au réveil"
        case .sleepDuration: "ta durée de sommeil"
        case .nextRestingHeartRate: "ton cœur au repos le lendemain"
        }
    }

    /// Écart minimal entre « avec » et « sans » pour montrer le lien.
    var threshold: Significance {
        switch self {
        case .nightHeartRate, .nextRestingHeartRate: .absolute(3)
        case .nightHRV: .relative(0.10)
        case .nightGlucose, .wakeGlucose: .absolute(15)
        case .nightTimeInRange, .nightHypo: .absolute(10)
        case .sleepDuration: .absolute(20)
        }
    }
}

/// Ce qu'on sait d'un jour D : soirée de D, nuit qui finit le matin de D + 1.
struct DayFacts: Equatable {
    var habits: Set<Habit>
    /// Habitudes dont la donnée existe ce jour-là (présentes ou absentes).
    var known: Set<Habit>
    var effects: [LinkEffect: Double]
}

struct ObservedLink: Identifiable, Equatable {
    let habit: Habit
    let effect: LinkEffect
    let withMean, withoutMean: Double
    let withDays, withoutDays: Int
    let strength: Double

    var id: String { "\(habit.rawValue)-\(effect.rawValue)" }

    func sentence(settings: Settings) -> String {
        if effect == .nightHypo {
            return "\(habit.phrase), une hypo survient \(withMean.fr(0)) % des nuits, contre \(withoutMean.fr(0)) % les autres."
        }
        return "\(habit.phrase), \(effect.phrase) est en moyenne de \(format(withMean, settings)) contre \(format(withoutMean, settings)) les autres jours."
    }

    private func format(_ value: Double, _ settings: Settings) -> String {
        switch effect {
        case .nightGlucose, .wakeGlucose:
            return settings.formatGlucose(value * settings.glucoseUnit.fromMgdl)
        case .nightTimeInRange, .nightHypo:
            return "\(value.fr(0)) %"
        case .nightHeartRate, .nextRestingHeartRate:
            return "\(value.fr(0)) bpm"
        case .nightHRV:
            return "\(value.fr(0)) ms"
        case .sleepDuration:
            let minutes = Int(value.rounded())
            return "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
        }
    }
}

/// Liens observés entre habitudes et constantes : calcul pur, jamais une cause.
enum ObservedLinks {
    static let minimumDays = 8
    static let shownCount = 5
    static let caution = "Lien observé, pas forcément une cause."

    // MARK: Faits par jour

    static func facts(inputs: ReviewInputs, interval: DateInterval, calendar: Calendar = .current) -> [Date: DayFacts] {
        let days = dayStarts(interval, calendar: calendar)
        let reading = inputs.settings.readEnabled
        let sensor = inputs.readings.filter(\.source.isSensor)
        let vitalsByDay = Dictionary(inputs.vitals.days.map { (calendar.startOfDay(for: $0.day), $0) },
                                     uniquingKeysWith: { _, last in last })
        var mealsByDay: [Date: [Meal]] = [:]
        for meal in inputs.meals { mealsByDay[calendar.startOfDay(for: meal.date), default: []].append(meal) }
        var ahiByDay: [Date: Double] = [:]
        for night in inputs.myAirNights {
            if let day = day(of: night.startDate, calendar: calendar), let ahi = night.ahi { ahiByDay[day] = ahi }
        }

        // Médianes sur la période : pas, lipides des dîners.
        let stepsMedian = reading ? median(days.compactMap { vitalsByDay[$0]?.steps }) : nil
        func dinnerFat(_ meals: [Meal]) -> Double? {
            let dinners = meals.filter { $0.resolvedMoment == .dinner }
            let fats = dinners.compactMap(\.fat)
            return fats.isEmpty ? nil : fats.reduce(0, +)
        }
        let fatMedian = median(days.compactMap { dinnerFat(mealsByDay[$0] ?? []) })

        var result: [Date: DayFacts] = [:]
        for day in days {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            var habits = Set<Habit>(), known = Set<Habit>()
            func set(_ habit: Habit, _ value: Bool) {
                known.insert(habit)
                if value { habits.insert(habit) }
            }
            let meals = mealsByDay[day] ?? []
            let evening = meals.filter { [.dinner, .eveningSnack].contains($0.resolvedMoment) }
            if !evening.isEmpty { set(.richDinner, evening.reduce(0) { $0 + $1.carbs } > 80) }
            if !meals.isEmpty {
                set(.lateMeal, meals.contains { calendar.component(.hour, from: $0.date) >= 21 })
                set(.alcohol, meals.contains { $0.alcohol > 0 })
            }
            if let fat = dinnerFat(meals), let fatMedian { set(.fattyDinner, fat > fatMedian) }
            if reading, let today = vitalsByDay[day] {
                if let workout = today.workoutMinutes { set(.workout, workout > 0) }
                if let steps = today.steps, let stepsMedian { set(.activeDay, steps > stepsMedian) }
            }
            let tomorrow = vitalsByDay[next]
            if inputs.present.contains(.sleep), let minutes = tomorrow?.sleep?.asleepMinutes { set(.shortNight, minutes < 360) }
            if let ahi = ahiByDay[day] { set(.highAHI, ahi > 5) }

            var effects: [LinkEffect: Double] = [:]
            if inputs.present.contains(.nightHeartRate), let v = tomorrow?.nightHeartRate { effects[.nightHeartRate] = v }
            if inputs.present.contains(.heartRateVariability), let v = tomorrow?.hrvNight { effects[.nightHRV] = v }
            if inputs.present.contains(.restingHeartRate), let v = tomorrow?.restingHeartRate { effects[.nextRestingHeartRate] = v }
            if inputs.present.contains(.sleep), let v = tomorrow?.sleep?.asleepMinutes { effects[.sleepDuration] = v }

            let nightEnd = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: next)!
            let wakeEnd = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: next)!
            let night = sensor.filter { $0.date >= next && $0.date < nightEnd }.map(\.mgdl)
            if night.count >= 12 {
                effects[.nightGlucose] = mean(night)
                effects[.nightTimeInRange] = Double(night.filter { $0 >= 70 && $0 <= 180 }.count) / Double(night.count) * 100
                effects[.nightHypo] = night.contains { $0 < 70 } ? 100 : 0
            }
            let wake = sensor.filter { $0.date >= nightEnd && $0.date < wakeEnd }.map(\.mgdl)
            if wake.count >= wakeMinimum { effects[.wakeGlucose] = mean(wake) }

            result[day] = DayFacts(habits: habits, known: known, effects: effects)
        }
        return result
    }

    /// Mesures minimales du capteur entre 6 h et 8 h pour avoir une glycémie au réveil.
    private static let wakeMinimum = 4

    // MARK: Liens

    static func links(_ facts: [Date: DayFacts]) -> [ObservedLink] {
        var found: [ObservedLink] = []
        for habit in Habit.allCases {
            for effect in LinkEffect.allCases {
                if habit == .shortNight && effect == .sleepDuration { continue }
                var with: [Double] = [], without: [Double] = []
                for day in facts.values where day.known.contains(habit) {
                    guard let value = day.effects[effect] else { continue }
                    if day.habits.contains(habit) { with.append(value) } else { without.append(value) }
                }
                guard with.count >= minimumDays, without.count >= minimumDays else { continue }
                let withMean = mean(with), withoutMean = mean(without)
                let gap = abs(withMean - withoutMean)
                let limit: Double
                switch effect.threshold {
                case .absolute(let value): limit = value
                case .relative(let share): limit = share * abs(withoutMean)
                }
                guard limit > 0, gap >= limit else { continue }
                found.append(ObservedLink(habit: habit, effect: effect, withMean: withMean, withoutMean: withoutMean,
                                          withDays: with.count, withoutDays: without.count, strength: gap / limit))
            }
        }
        return found.enumerated().sorted { $0.element.strength != $1.element.strength ? $0.element.strength > $1.element.strength : $0.offset < $1.offset }
            .map(\.element)
    }

    static func links(inputs: ReviewInputs, interval: DateInterval, calendar: Calendar = .current) -> [ObservedLink] {
        links(facts(inputs: inputs, interval: interval, calendar: calendar))
    }

    // MARK: Long terme

    /// « Depuis 3 mois : −3 kg et −5 bpm au repos », seulement si poids et cœur au repos existent le premier et le dernier mois.
    static func longTerm(inputs: ReviewInputs, period: ReviewPeriod, now: Date, calendar: Calendar = .current) -> String? {
        guard period.months >= 3, inputs.present.contains(.restingHeartRate) else { return nil }
        let span = period.interval(now: now, calendar: calendar)
        guard let firstEnd = calendar.date(byAdding: .month, value: 1, to: span.start),
              let lastStart = calendar.date(byAdding: .month, value: -1, to: span.end) else { return nil }
        let first = DateInterval(start: span.start, end: firstEnd)
        let last = DateInterval(start: lastStart, end: span.end)
        func weight(_ i: DateInterval) -> Double? {
            let v = inputs.weights.filter { $0.date >= i.start && $0.date < i.end }.map(\.kg)
            return v.isEmpty ? nil : mean(v)
        }
        func resting(_ i: DateInterval) -> Double? {
            let v = inputs.vitals.days.filter { $0.day >= i.start && $0.day < i.end }.compactMap(\.restingHeartRate)
            return v.isEmpty ? nil : mean(v)
        }
        guard let w0 = weight(first), let w1 = weight(last), let h0 = resting(first), let h1 = resting(last) else { return nil }
        return "Depuis \(period.months) mois : \(signed(w1 - w0)) kg et \(signed(h1 - h0)) bpm au repos"
    }

    // MARK: Aides

    private static func signed(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        if rounded == 0 { return "0" }
        return rounded > 0 ? "+\(rounded)" : "−\(-rounded)"
    }

    private static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// Jour `aaaa-mm-jj` de MyAir, en début de journée du calendrier.
    private static func day(of text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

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
