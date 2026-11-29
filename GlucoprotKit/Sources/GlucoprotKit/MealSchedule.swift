import Foundation

/// Quand l'îlot dynamique est-il affiché : en permanence, ou seulement lors d'un événement.
enum IslandMode: String, Codable, CaseIterable {
    case always, eventsOnly
}

/// Heure d'un repas propre à certains jours de la semaine (`Calendar.weekday` : 1 dimanche … 7 samedi).
struct MealTimeRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var moment: MealMoment
    var weekdays: Set<Int>
    var minutes: Int

    /// Jours dans l'ordre français, du lundi au dimanche.
    static let weekOrder = [2, 3, 4, 5, 6, 7, 1]
    static let weekend: Set<Int> = [7, 1]

    /// « Sam, Dim », « Lun, Mar ».
    var daysText: String {
        let symbols = Calendar(identifier: .gregorian).shortWeekdaySymbols(locale: Locale(identifier: "fr_FR"))
        return Self.weekOrder.filter(weekdays.contains).map { symbols[$0 - 1] }.joined(separator: ", ")
    }
}

private extension Calendar {
    func shortWeekdaySymbols(locale: Locale) -> [String] {
        var calendar = self
        calendar.locale = locale
        return calendar.shortStandaloneWeekdaySymbols.map { $0.replacingOccurrences(of: ".", with: "").capitalized }
    }
}

/// Heures des repas principaux : réglées par l'utilisateur, sinon déduites des repas des 14 derniers jours.
enum MealSchedule {
    /// Seuls ces moments déclenchent l'îlot : les collations n'en font jamais un événement.
    static let moments: [MealMoment] = [.breakfast, .lunch, .dinner]

    /// Un repas attendu à `time`.
    struct MealEvent: Equatable {
        let moment: MealMoment
        let time: Date
    }

    /// Heure habituelle (minutes depuis minuit) : médiane des repas de ce moment sur les 14 jours
    /// précédant `now`. Nil sous 3 repas.
    static func habitualMinutes(_ moment: MealMoment, meals: [Meal], now: Date, calendar: Calendar = .current) -> Int? {
        let start = calendar.date(byAdding: .day, value: -14, to: now) ?? now.addingTimeInterval(-14 * 24 * 3600)
        let minutes = meals
            .filter { $0.date >= start && $0.date <= now }
            .filter { ($0.moment ?? MealMoment.suggested(for: $0.date, calendar: calendar)) == moment }
            .map { meal -> Int in
                let parts = calendar.dateComponents([.hour, .minute], from: meal.date)
                return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
            .sorted()
        guard minutes.count >= 3 else { return nil }
        let middle = minutes.count / 2
        return minutes.count % 2 == 1 ? minutes[middle] : (minutes[middle - 1] + minutes[middle]) / 2
    }

    /// Heure du moment en minutes depuis minuit : le réglage prime sur l'habitude.
    static func minutes(_ moment: MealMoment, settings: Settings, meals: [Meal], now: Date,
                        calendar: Calendar = .current) -> Int? {
        setMinutes(moment, day: now, settings: settings, calendar: calendar)
            ?? habitualMinutes(moment, meals: meals, now: now, calendar: calendar)
    }

    /// Heure réglée à la main pour le jour de `day` : la plage de ce jour de la semaine, sinon l'heure de tous les jours.
    static func setMinutes(_ moment: MealMoment, day: Date, settings: Settings, calendar: Calendar = .current) -> Int? {
        let weekday = calendar.component(.weekday, from: day)
        return settings.mealTimeRules.last { $0.moment == moment && $0.weekdays.contains(weekday) }?.minutes
            ?? settings.mealTimes[moment.rawValue]
    }

    /// Heure d'un repas « tôt » : le premier quart des heures de bolus de ce moment sur 90 jours, semaine et week-end
    /// séparés. André fait son bolus en saisissant le repas et mange dans les 5 min : viser la médiane ferait partir
    /// l'alerte du bolus après le début de la moitié des repas. Nil sous 3 repas.
    static func earlyMinutes(_ moment: MealMoment, weekend: Bool, meals: [Meal], now: Date,
                             calendar: Calendar = .current) -> Int? {
        let start = calendar.date(byAdding: .day, value: -90, to: now) ?? now.addingTimeInterval(-90 * 86_400)
        let minutes = meals
            .filter { $0.date >= start && $0.date <= now && calendar.isDateInWeekend($0.date) == weekend }
            .filter { ($0.moment ?? MealMoment.suggested(for: $0.date, calendar: calendar)) == moment }
            .map { meal -> Int in
                let parts = calendar.dateComponents([.hour, .minute], from: meal.date)
                return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
            .sorted()
        guard minutes.count >= 3 else { return nil }
        return minutes[(minutes.count - 1) / 4]
    }

    /// Heure visée par l'alerte du bolus pour le jour de `day` : le réglage, sinon le repas « tôt », sinon `fallback`.
    static func preBolusMinutes(_ moment: MealMoment, day: Date, settings: Settings, meals: [Meal], fallback: Int,
                                calendar: Calendar = .current) -> Int {
        setMinutes(moment, day: day, settings: settings, calendar: calendar)
            ?? earlyMinutes(moment, weekend: calendar.isDateInWeekend(day), meals: meals, now: day, calendar: calendar)
            ?? fallback
    }

    /// Repas dont l'heure du jour tombe dans `[now − 1 h, now + 1 h]`.
    static func activeEvent(settings: Settings, meals: [Meal], now: Date, calendar: Calendar = .current) -> MealEvent? {
        // La veille et le lendemain comptent aussi, pour un repas tardif autour de minuit.
        let candidates = events(settings: settings, meals: meals, now: now, calendar: calendar, dayOffsets: [-1, 0, 1])
        return candidates
            .filter { abs($0.time.timeIntervalSince(now)) <= 3600 }
            .min { abs($0.time.timeIntervalSince(now)) < abs($1.time.timeIntervalSince(now)) }
    }

    /// Prochain repas après `now`, aujourd'hui ou demain.
    static func nextMeal(settings: Settings, meals: [Meal], now: Date, calendar: Calendar = .current) -> MealEvent? {
        events(settings: settings, meals: meals, now: now, calendar: calendar, dayOffsets: [0, 1])
            .filter { $0.time > now }
            .min { $0.time < $1.time }
    }

    /// Rappels à programmer pour aujourd'hui et demain : une heure avant chaque repas, futur seulement.
    static func reminders(settings: Settings, meals: [Meal], now: Date, calendar: Calendar = .current)
        -> [(id: String, fireAt: Date, moment: MealMoment)] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return events(settings: settings, meals: meals, now: now, calendar: calendar, dayOffsets: [0, 1])
            .compactMap { event in
                let fireAt = event.time.addingTimeInterval(-3600)
                guard fireAt > now else { return nil }
                return (id: "glucoprot.island.meal.\(event.moment.rawValue).\(formatter.string(from: event.time))",
                        fireAt: fireAt, moment: event.moment)
            }
            .sorted { $0.fireAt < $1.fireAt }
    }

    /// Repas principaux connus, pour les jours décalés de `dayOffsets` par rapport à `now`.
    private static func events(settings: Settings, meals: [Meal], now: Date, calendar: Calendar,
                               dayOffsets: [Int]) -> [MealEvent] {
        let today = calendar.startOfDay(for: now)
        var result: [MealEvent] = []
        for moment in moments {
            guard let minutes = minutes(moment, settings: settings, meals: meals, now: now, calendar: calendar) else { continue }
            for offset in dayOffsets {
                guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                      // Heure murale (et non minutes écoulées), pour rester juste les jours de changement d'heure.
                      let time = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) else { continue }
                result.append(MealEvent(moment: moment, time: time))
            }
        }
        return result
    }
}
