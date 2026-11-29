import Foundation

// Repas attendus dans les 4 prochaines heures et doses que `MealPlanner` prévoit pour eux : ce que le graphe de
// l'écran Principal montre à l'avance. Fonction pure, affichage seul : rien n'est proposé ni envoyé ici. Les doses
// réelles restent décidées boucle après boucle par `MealPlanner.step`, avec ses sécurités (garde anti-hypo, verrous,
// montée confirmée) : celles d'ici sont le plan si tout se passe comme d'habitude.

/// Un repas habituel attendu.
public struct ExpectedMeal: Equatable, Sendable {
    public var moment: MealMoment
    /// Début habituel du repas.
    public var start: Date
    /// Estimation basse des glucides, en g.
    public var estimatedCarbs: Double
    /// Montée habituelle après ce repas, en mg/dL.
    public var usualRise: Double
    public var knownMeals: Int
    /// Moins de 30 repas connus : habitude encore peu sûre.
    public var insufficientHistory: Bool
    /// Petit-déjeuner manuel (week-end, vacances) : aucune dose automatique ni proposée.
    public var manual: Bool
    /// Première dose avant le repas, puis la suite une fois la montée confirmée.
    public var plannedDoses: [PlannedDose]
    /// Sauté par l'utilisateur ce jour-là : montré pour pouvoir le rétablir, sans dose ni effet sur la courbe.
    public var skipped: Bool
    /// Différé par l'utilisateur : `start` est la nouvelle heure.
    public var deferred: Bool

    public init(moment: MealMoment, start: Date, estimatedCarbs: Double, usualRise: Double, knownMeals: Int,
                insufficientHistory: Bool, manual: Bool, plannedDoses: [PlannedDose], skipped: Bool = false,
                deferred: Bool = false) {
        self.skipped = skipped
        self.deferred = deferred
        self.moment = moment
        self.start = start
        self.estimatedCarbs = estimatedCarbs
        self.usualRise = usualRise
        self.knownMeals = knownMeals
        self.insufficientHistory = insufficientHistory
        self.manual = manual
        self.plannedDoses = plannedDoses
    }
}

public enum MealOutlook {
    /// Fenêtre de prévision affichée.
    public static let horizon: TimeInterval = 4 * 3600
    /// La montée se confirme sur 15 min de pente : la suite de la dose est placée à début + 15 min.
    static let restDelay = 15.0               // min
    static let restSpacing = 5.0              // min, une boucle
    static let moments: [MealMoment] = [.breakfast, .lunch, .dinner]

    /// Repas principaux attendus entre `now − 25 min` (une montée peut encore être confirmée) et `now + 4 h`,
    /// du plus proche au plus lointain. Un repas déjà saisi ce jour-là pour le même moment n'est plus attendu.
    public static func upcoming(habits: [MealHabit], meals: [MealRecord], now: Date, timeZone: TimeZone,
                                therapy: TherapyValues, settings: AlgorithmSettings = .default,
                                vacations: [VacationPeriod] = [], changes: [MealDayChange] = []) -> [ExpectedMeal] {
        upcoming(habits: habits, meals: meals, now: now, timeZone: timeZone, carbRatio: { _ in therapy.carbRatio },
                 settings: settings, vacations: vacations, changes: changes)
    }

    /// `carbRatio` : ratio glucides (g par unité) en vigueur à l'heure du repas, lu dans les réglages de Loop.
    public static func upcoming(habits: [MealHabit], meals: [MealRecord], now: Date, timeZone: TimeZone,
                                carbRatio: (Date) -> Double, settings: AlgorithmSettings = .default,
                                vacations: [VacationPeriod] = [], changes: [MealDayChange] = []) -> [ExpectedMeal] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let end = now.addingTimeInterval(horizon)
        // Le jour même et, si la fenêtre passe minuit, le lendemain : chacun avec son type de jour.
        let days = cal.isDate(now, inSameDayAs: end) ? [now] : [now, end]
        var result: [ExpectedMeal] = []
        for day in days {
            let kind = DayKind.of(day, timeZone: timeZone)
            for original in habits where original.dayKind == kind && moments.contains(original.moment) {
                let change = MealDayChanges.change(for: original.moment, on: day, timeZone: timeZone, in: changes)
                let skipped = change?.isSkipped ?? false
                // Sauté : gardé à son heure habituelle, pour être montré et rétabli. Différé : à sa nouvelle heure.
                let habit = skipped ? original
                    : MealDayChanges.apply([original], changes: changes, on: day, timeZone: timeZone).first ?? original
                guard let start = MealPlanner.startDate(habit, on: day, timeZone: timeZone),
                      start > now.addingTimeInterval(-MealPlanner.noRiseDelay * 60), start <= end else { continue }
                let entered = meals.contains { $0.moment == habit.moment && cal.isDate($0.date, inSameDayAs: start) }
                if entered { continue }
                let manual = habit.moment == .breakfast
                    && MealPlanner.manualBreakfastReason(start, timeZone: timeZone, vacations: vacations) != nil
                result.append(ExpectedMeal(
                    moment: habit.moment, start: start, estimatedCarbs: habit.estimatedCarbs,
                    usualRise: habit.usualRise, knownMeals: habit.knownMeals,
                    insufficientHistory: habit.insufficientHistory, manual: manual,
                    plannedDoses: manual || skipped ? []
                        : doses(habit, start: start, carbRatio: carbRatio(start), settings: settings),
                    skipped: skipped, deferred: change != nil && !skipped))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Plan des doses : la part du pré-bolus à `début − avance`, puis le reste jusqu'à la part totale, par doses de
    /// 2 U au plus toutes les 5 min à partir de `début + 15 min`, sans dépasser 6 U sur l'heure.
    static func doses(_ habit: MealHabit, start: Date, carbRatio: Double,
                      settings: AlgorithmSettings) -> [PlannedDose] {
        guard habit.estimatedCarbs.isFinite, habit.estimatedCarbs > 0,
              carbRatio.isFinite, carbRatio > 0 else { return [] }
        let bolus = habit.estimatedCarbs / carbRatio
        guard bolus.isFinite, bolus > 0 else { return [] }
        let totalShare = min(MealPlanner.maxTotalShare, settings.totalShare)
        var budget = min(CorrectionPolicy.roundDown(totalShare * bolus), MealPlanner.maxPerHour)
        var planned: [PlannedDose] = []
        func add(_ units: Double, at date: Date) {
            let dose = CorrectionPolicy.roundDown(min(units, MealPlanner.maxPerDose, budget))
            guard dose > 0 else { return }
            planned.append(PlannedDose(date: date, units: dose))
            budget -= dose
        }
        add(min(settings.preBolusShare, totalShare) * bolus, at: start.addingTimeInterval(-settings.preBolusLead * 60))
        var date = start.addingTimeInterval(restDelay * 60)
        while CorrectionPolicy.roundDown(budget) > 0 {
            add(budget, at: date)
            date = date.addingTimeInterval(restSpacing * 60)
        }
        return planned
    }
}
