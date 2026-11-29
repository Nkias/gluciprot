import XCTest
@testable import LoopV4Kit

final class MealOutlookTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let therapy = TherapyValues(sensitivity: 20, carbRatio: 10, target: 100, suspendThreshold: 70, maxBolus: 10)

    /// Novembre 2026 : le 2 est un lundi, le 6 un vendredi, le 7 un samedi.
    private func at(_ day: Int, _ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    private func habit(_ moment: MealMoment, _ kind: DayKind, _ h: Int, _ m: Int, carbs: Double = 50,
                       known: Int = 40) -> MealHabit {
        MealHabit(moment: moment, dayKind: kind, usualStart: DateComponents(hour: h, minute: m),
                  estimatedCarbs: carbs, usualRise: 60, knownMeals: known, insufficientHistory: known < 30)
    }

    private func upcoming(_ habits: [MealHabit], now: Date, meals: [MealRecord] = [],
                          therapy: TherapyValues? = nil, vacations: [VacationPeriod] = [],
                          changes: [MealDayChange] = []) -> [ExpectedMeal] {
        MealOutlook.upcoming(habits: habits, meals: meals, now: now, timeZone: paris,
                             therapy: therapy ?? self.therapy, vacations: vacations, changes: changes)
    }

    func testSkippedMealIsShownWithoutDose() {
        let skip = [MealDayChange(day: "2026-11-02", moment: .lunch, kind: .skipped)]
        let meals = upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 11, 30), changes: skip)
        XCTAssertEqual(meals.count, 1)
        XCTAssertTrue(meals[0].skipped)
        XCTAssertFalse(meals[0].deferred)
        XCTAssertEqual(meals[0].start, at(2, 12, 30))
        XCTAssertTrue(meals[0].plannedDoses.isEmpty)
    }

    func testDeferredMealMovesWithItsDoses() {
        let later = [MealDayChange(day: "2026-11-02", moment: .lunch, kind: .deferred, minutes: 13 * 60 + 30)]
        let meal = upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 11, 30), changes: later)[0]
        XCTAssertTrue(meal.deferred)
        XCTAssertFalse(meal.skipped)
        XCTAssertEqual(meal.start, at(2, 13, 30))
        XCTAssertEqual(meal.plannedDoses.first?.date, at(2, 13, 15))
    }

    func testStoreKeepsOneChangePerMealAndForgetsPastDays() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meal-changes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MealDayChangeStore(fileURL: url)
        XCTAssertTrue(store.set(MealDayChange(day: "2026-11-01", moment: .dinner, kind: .skipped), today: "2026-11-01"))
        XCTAssertTrue(store.set(MealDayChange(day: "2026-11-02", moment: .lunch, kind: .skipped), today: "2026-11-02"))
        XCTAssertTrue(store.set(MealDayChange(day: "2026-11-02", moment: .lunch, kind: .deferred, minutes: 810),
                                today: "2026-11-02"))
        XCTAssertEqual(store.changes.map(\.kind), [.deferred])
        // Refusés : collation, différé sans heure valide, jour mal formé.
        XCTAssertFalse(store.set(MealDayChange(day: "2026-11-02", moment: .afternoonSnack, kind: .skipped), today: "2026-11-02"))
        XCTAssertFalse(store.set(MealDayChange(day: "2026-11-02", moment: .lunch, kind: .deferred), today: "2026-11-02"))
        XCTAssertFalse(store.set(MealDayChange(day: "demain", moment: .lunch, kind: .skipped), today: "2026-11-02"))
        XCTAssertTrue(store.remove(moment: .lunch, day: "2026-11-02", today: "2026-11-02"))
        XCTAssertTrue(store.changes.isEmpty)
    }

    func testLunchInOneHourPlansFirstDoseThenTheRest() {
        // 50 g, ratio 10 : bolus estimé 5 U. Première dose 30 % = 1,5 U à 12 h 15 ; total 80 % = 4 U.
        let meals = upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 11, 30))
        XCTAssertEqual(meals.count, 1)
        let meal = meals[0]
        XCTAssertEqual(meal.moment, .lunch)
        XCTAssertEqual(meal.start, at(2, 12, 30))
        XCTAssertEqual(meal.estimatedCarbs, 50)
        XCTAssertEqual(meal.usualRise, 60)
        XCTAssertFalse(meal.manual)
        XCTAssertFalse(meal.insufficientHistory)
        XCTAssertEqual(meal.plannedDoses.map(\.date), [at(2, 12, 15), at(2, 12, 45), at(2, 12, 50)])
        XCTAssertEqual(meal.plannedDoses[0].units, 1.5, accuracy: 0.001)
        XCTAssertEqual(meal.plannedDoses[1].units, 2, accuracy: 0.001)
        XCTAssertEqual(meal.plannedDoses[2].units, 0.5, accuracy: 0.001)
    }

    func testDosesNeverExceedSixUnitsPerHour() {
        // 120 g : bolus estimé 12 U, 80 % = 9,6 U. Plafonds : 2 U par dose, 6 U sur l'heure.
        let meal = upcoming([habit(.lunch, .workday, 12, 30, carbs: 120)], now: at(2, 11, 30))[0]
        XCTAssertTrue(meal.plannedDoses.allSatisfy { $0.units <= MealPlanner.maxPerDose + 0.001 })
        XCTAssertEqual(meal.plannedDoses.reduce(0) { $0 + $1.units }, MealPlanner.maxPerHour, accuracy: 0.001)
    }

    func testMealBeyondFourHoursIsAbsent() {
        XCTAssertTrue(upcoming([habit(.dinner, .workday, 19, 30)], now: at(2, 14, 0)).isEmpty)
        XCTAssertEqual(upcoming([habit(.dinner, .workday, 19, 30)], now: at(2, 15, 30)).count, 1)
    }

    func testMealStaysWhileARiseCanStillBeConfirmed() {
        // Jusqu'à 25 min après l'heure habituelle, puis l'épisode est arrêté.
        XCTAssertEqual(upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 12, 50)).count, 1)
        XCTAssertTrue(upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 12, 55)).isEmpty)
    }

    func testMealAlreadyEnteredTodayIsAbsent() {
        let entered = [MealRecord(date: at(2, 11, 50), carbs: 40, moment: .lunch)]
        XCTAssertTrue(upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 12, 0), meals: entered).isEmpty)
        // Le déjeuner de la veille ne compte pas.
        let yesterday = [MealRecord(date: at(1, 12, 30), carbs: 40, moment: .lunch)]
        XCTAssertEqual(upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 12, 0), meals: yesterday).count, 1)
    }

    func testWeekendBreakfastIsManualWithoutDose() {
        let meals = upcoming([habit(.breakfast, .weekend, 8, 30)], now: at(7, 7, 0))
        XCTAssertEqual(meals.count, 1)
        XCTAssertTrue(meals[0].manual)
        XCTAssertTrue(meals[0].plannedDoses.isEmpty)
    }

    func testWindowAcrossMidnightUsesTomorrowsDayKind() {
        // Vendredi 23 h : le petit-déjeuner de 2 h 30 du samedi suit l'habitude du week-end.
        let habits = [habit(.breakfast, .workday, 2, 0), habit(.breakfast, .weekend, 2, 30)]
        let meals = upcoming(habits, now: at(6, 23, 0))
        XCTAssertEqual(meals.map(\.start), [at(7, 2, 30)])
        XCTAssertTrue(meals[0].manual)
    }

    func testUnusableRatioShowsTheMealWithoutDose() {
        let broken = TherapyValues(sensitivity: 20, carbRatio: 0, target: 100, suspendThreshold: 70, maxBolus: 10)
        let meals = upcoming([habit(.lunch, .workday, 12, 30)], now: at(2, 11, 30), therapy: broken)
        XCTAssertEqual(meals.count, 1)
        XCTAssertTrue(meals[0].plannedDoses.isEmpty)
    }

    func testSnacksAreIgnoredAndMealsAreSorted() {
        let habits = [habit(.dinner, .workday, 14, 30), habit(.afternoonSnack, .workday, 13, 0),
                      habit(.lunch, .workday, 12, 30, known: 12)]
        let meals = upcoming(habits, now: at(2, 11, 30))
        XCTAssertEqual(meals.map(\.moment), [.lunch, .dinner])
        XCTAssertTrue(meals[0].insufficientHistory)
        XCTAssertEqual(meals[0].knownMeals, 12)
    }
}
