import Foundation

/// Heure habituelle d'un repas principal, fournie par Loop v4 (`MealHabits` : médiane sur 90 jours,
/// semaine et week-end séparés) pour le type du jour.
public struct PreBolusHabit: Equatable, Sendable {
    public enum Moment: String, Sendable { case breakfast, lunch, dinner }

    public let moment: Moment
    /// Minutes depuis minuit.
    public let minutes: Int
    /// Estimation basse des glucides de l'habitude : sert au délai quand aucun repas n'est préparé.
    public let estimatedCarbs: Double

    public init(moment: Moment, minutes: Int, estimatedCarbs: Double) {
        self.moment = moment
        self.minutes = minutes
        self.estimatedCarbs = estimatedCarbs
    }

    var mealMoment: MealMoment {
        switch moment {
        case .breakfast: .breakfast
        case .lunch: .lunch
        case .dinner: .dinner
        }
    }
}

/// Alerte « c'est l'heure du bolus » (boucle ouverte) : quand la déclencher et quoi y proposer.
struct PreBolusAlert: Equatable {
    enum Kind: Equatable {
        /// Pas de repas préparé : dose estimée sur les glucides habituels de ce repas, à ajuster dans Repas.
        case reminder(glucose: Double, carbs: Double, units: Double)
        /// Repas préparé : dose calculée comme sur l'écran Repas, à enregistrer d'un geste.
        case prepared(draftID: UUID, carbs: Double, units: Double, glucose: Double, readingDate: Date)
        /// Glycémie basse ou sous le seuil de sécurité : resucrage, pas de bolus.
        case low(glucose: Double)
        /// Pas de mesure du capteur de moins de 15 min.
        case noRecentGlucose(draftID: UUID?)
    }

    let moment: MealMoment
    let mealTime: Date
    let kind: Kind
}

enum PreBolusPlanner {
    /// L'alerte peut partir jusqu'à 30 min avant l'heure habituelle (délai maximal de `BolusTiming`).
    static let windowMinutes = 30
    /// Sans glycémie récente : 15 min avant.
    static let blindLeadMinutes = 15
    /// Un repas de ce moment enregistré depuis 90 min avant l'heure habituelle : déjà fait.
    static let recentMealMinutes = 90

    /// Repas préparé pour ce moment (le plus ancien), avec ses glucides.
    struct Draft: Equatable {
        let id: UUID
        let carbs: Double
    }

    /// Alerte à envoyer maintenant, ou nil. Appelé à chaque passage (toutes les 5 min) : `alreadySent` empêche
    /// la seconde alerte du même repas le même jour.
    static func evaluate(habit: PreBolusHabit, now: Date, calendar: Calendar = .current, settings: Settings,
                         reading: GlucoseReading?, trend: Double?, unexplained: Double, meals: [Meal],
                         insulinOnBoard: Double, draft: Draft?, alreadySent: Bool) -> PreBolusAlert? {
        guard !alreadySent, calendar.component(.hour, from: now) >= 6 else { return nil }
        let mealTime = Self.mealTime(on: now, minutes: habit.minutes, calendar: calendar)
        let minutesBefore = mealTime.timeIntervalSince(now) / 60
        guard minutesBefore >= 0, minutesBefore <= Double(windowMinutes) else { return nil }
        let moment = habit.mealMoment
        let since = mealTime.addingTimeInterval(-Double(recentMealMinutes) * 60)
        guard !meals.contains(where: { $0.resolvedMoment == moment && $0.date >= since && $0.date <= now }) else { return nil }

        guard let reading else {
            guard minutesBefore <= Double(blindLeadMinutes) else { return nil }
            return PreBolusAlert(moment: moment, mealTime: mealTime, kind: .noRecentGlucose(draftID: draft?.id))
        }
        let carbs = draft?.carbs ?? habit.estimatedCarbs
        guard case let .result(result, glucose, readingDate) = BolusPreview.make(
            carbs: carbs, reading: reading, settings: settings, insulinOnBoard: insulinOnBoard, meals: meals, now: now)
        else {
            guard minutesBefore <= Double(blindLeadMinutes) else { return nil }
            return PreBolusAlert(moment: moment, mealTime: mealTime, kind: .noRecentGlucose(draftID: draft?.id))
        }
        if result.isWithheld {
            return PreBolusAlert(moment: moment, mealTime: mealTime, kind: .low(glucose: glucose))
        }
        let timing = BolusTiming.make(glucose: glucose, trend: trend, unexplained: unexplained, meals: meals,
                                      carbs: carbs, bolus: result.total, settings: settings, now: now)
        let delay = Double(timing?.delayMinutes ?? 0)
        guard minutesBefore <= delay else { return nil }
        if let draft {
            return PreBolusAlert(moment: moment, mealTime: mealTime, kind: .prepared(
                draftID: draft.id, carbs: draft.carbs, units: result.total, glucose: glucose, readingDate: readingDate))
        }
        return PreBolusAlert(moment: moment, mealTime: mealTime, kind: .reminder(glucose: glucose, carbs: carbs, units: result.total))
    }
}

extension PreBolusPlanner {
    /// Habitudes de Loop, avec l'heure visée par l'alerte (`MealSchedule.preBolusMinutes`) : réglée à la main, sinon
    /// celle d'un repas « tôt » ; la médiane de Loop ne sert qu'à défaut.
    /// Un repas réglé à la main sans habitude dans Loop (moins de 3 repas connus) est visé aussi, sans glucides estimés.
    static func adjusted(_ habits: [PreBolusHabit], day: Date, settings: Settings, meals: [Meal],
                         calendar: Calendar = .current) -> [PreBolusHabit] {
        let known = habits.map {
            PreBolusHabit(moment: $0.moment,
                          minutes: MealSchedule.preBolusMinutes($0.mealMoment, day: day, settings: settings, meals: meals,
                                                                fallback: $0.minutes, calendar: calendar),
                          estimatedCarbs: $0.estimatedCarbs)
        }
        let added = MealSchedule.moments.compactMap { moment -> PreBolusHabit? in
            guard !known.contains(where: { $0.mealMoment == moment }),
                  let habitMoment = PreBolusHabit.Moment(rawValue: moment.rawValue),
                  let minutes = MealSchedule.setMinutes(moment, day: day, settings: settings, calendar: calendar) else { return nil }
            return PreBolusHabit(moment: habitMoment, minutes: minutes, estimatedCarbs: 0)
        }
        return known + added
    }

    /// Heure du repas ce jour-là, juste aussi les jours de changement d'heure.
    static func mealTime(on day: Date, minutes: Int, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
            ?? calendar.startOfDay(for: day).addingTimeInterval(Double(minutes) * 60)
    }

    /// Repas déjà fait : un repas de ce moment, ou n'importe quel repas avec bolus, enregistré depuis 90 min avant
    /// l'heure du repas. Le rappel de sécurité ne doit jamais pousser à un second bolus.
    static func isDone(_ moment: MealMoment, mealTime: Date, meals: [Meal], now: Date) -> Bool {
        let since = mealTime.addingTimeInterval(-Double(recentMealMinutes) * 60)
        return meals.contains {
            $0.date >= since && $0.date <= now && ($0.resolvedMoment == moment || $0.bolus > 0)
        }
    }

    /// Filet de sécurité, programmé dans l'iPhone (délivré même si Loop dort) : à l'heure visée, pour chaque repas
    /// des jours à venir, sauf repas déjà enregistré, alerte calculée déjà partie, heure passée ou avant 6 h.
    /// L'alerte calculée selon la glycémie le retire dès qu'elle part.
    struct Fallback: Equatable {
        let moment: MealMoment
        let mealTime: Date
    }

    static func fallbacks(habitsByDay: [(day: Date, habits: [PreBolusHabit])], settings: Settings, meals: [Meal],
                          now: Date, sent: (MealMoment, Date) -> Bool, calendar: Calendar = .current) -> [Fallback] {
        habitsByDay.flatMap { day, habits in
            adjusted(habits, day: day, settings: settings, meals: meals, calendar: calendar).compactMap { habit -> Fallback? in
                let moment = habit.mealMoment
                guard settings.preBolusMoments.contains(moment) else { return nil }
                let mealTime = Self.mealTime(on: day, minutes: habit.minutes, calendar: calendar)
                guard mealTime > now, calendar.component(.hour, from: mealTime) >= 6, !sent(moment, mealTime),
                      !isDone(moment, mealTime: mealTime, meals: meals, now: now) else { return nil }
                return Fallback(moment: moment, mealTime: mealTime)
            }
        }
    }
}

/// Alertes déjà envoyées (jour et moment), dans l'App Group : une seule par repas, même si Loop redémarre.
enum PreBolusLog {
    private static let key = "glucoprot.prebolus.sent"

    static func key(for moment: MealMoment, on date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)-\(moment.rawValue)"
    }

    static func wasSent(_ moment: MealMoment, on date: Date) -> Bool {
        sent[key(for: moment, on: date)] != nil
    }

    static func markSent(_ moment: MealMoment, on date: Date) {
        // Trois jours suffisent : seul le jour même compte.
        var current = sent.filter { date.timeIntervalSince($0.value) < 3 * 86_400 }
        current[key(for: moment, on: date)] = date
        sent = current
    }

    private static var sent: [String: Date] {
        get {
            guard let data = UserDefaults(suiteName: Store.appGroup)?.data(forKey: key),
                  let decoded = try? JSONDecoder().decode([String: Date].self, from: data) else { return [:] }
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: Store.appGroup)?.set(data, forKey: key)
        }
    }
}

/// Bouton « J'ai injecté » : refusé si le repas préparé n'existe plus, si un repas de ce moment a été enregistré
/// depuis l'alerte, si l'alerte a plus de 2 h, ou si Loop délivre lui-même (la dose n'est plus notée à la main).
enum PreBolusRecording {
    static let maxAge: TimeInterval = 2 * 3600

    enum Refusal: Equatable {
        case draftGone, mealAlreadyRecorded, tooOld, loopDelivers, invalidDose
    }

    static func refusal(draftIsLive: Bool, moment: MealMoment, alertDate: Date, units: Double, meals: [Meal],
                        recordsByHand: Bool, now: Date) -> Refusal? {
        guard recordsByHand else { return .loopDelivers }
        guard units.isFinite, units > 0 else { return .invalidDose }
        guard now.timeIntervalSince(alertDate) <= maxAge, now >= alertDate.addingTimeInterval(-60) else { return .tooOld }
        guard draftIsLive else { return .draftGone }
        if meals.contains(where: { $0.resolvedMoment == moment && $0.date >= alertDate && $0.date <= now }) {
            return .mealAlreadyRecorded
        }
        return nil
    }
}
