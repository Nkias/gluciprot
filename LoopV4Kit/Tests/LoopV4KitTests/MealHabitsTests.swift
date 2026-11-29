import XCTest
@testable import LoopV4Kit

final class MealHabitsTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// Lundi 2 novembre 2026, 20 h.
    private var now: Date { date(2026, 11, 2, 20) }

    /// Jour J − `daysAgo`, à hh:mm locale.
    private func day(_ daysAgo: Int, _ h: Int, _ m: Int) -> Date {
        let d = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        return calendar.date(bySettingHour: h, minute: m, second: 0, of: d)!
    }

    private func habit(_ habits: [MealHabit], _ moment: MealMoment, _ kind: DayKind) -> MealHabit? {
        habits.first { $0.moment == moment && $0.dayKind == kind }
    }

    func testDayKind() {
        XCTAssertEqual(DayKind.of(date(2026, 10, 31), timeZone: paris), .weekend)   // samedi
        XCTAssertEqual(DayKind.of(date(2026, 11, 11), timeZone: paris), .weekend)   // 11 novembre, mercredi
        XCTAssertEqual(DayKind.of(date(2026, 11, 2), timeZone: paris), .workday)    // lundi
        // Fêtes mobiles 2026 : Pâques le 5 avril → lundi 6 avril, Ascension 14 mai, Pentecôte lundi 25 mai.
        XCTAssertEqual(DayKind.of(date(2026, 4, 6), timeZone: paris), .weekend)
        XCTAssertEqual(DayKind.of(date(2026, 5, 14), timeZone: paris), .weekend)
        XCTAssertEqual(DayKind.of(date(2026, 5, 25), timeZone: paris), .weekend)
        XCTAssertEqual(DayKind.of(date(2026, 5, 26), timeZone: paris), .workday)
    }

    func testUsualStartPerDayKind() {
        var meals: [MealRecord] = []
        var work = 0, weekend = 0
        for d in 1...89 {
            let kind = DayKind.of(day(d, 12, 0), timeZone: paris)
            if kind == .workday, work < 20 {
                meals.append(MealRecord(date: day(d, 12, 30), carbs: 50, moment: .lunch)); work += 1
            } else if kind == .weekend, weekend < 20 {
                meals.append(MealRecord(date: day(d, 13, 30), carbs: 50, moment: .lunch)); weekend += 1
            }
        }
        XCTAssertEqual(weekend, 20)
        let habits = MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: paris)
        let w = habit(habits, .lunch, .workday)
        let we = habit(habits, .lunch, .weekend)
        XCTAssertEqual(w?.usualStart.hour, 12); XCTAssertEqual(w?.usualStart.minute, 30)
        XCTAssertEqual(we?.usualStart.hour, 13); XCTAssertEqual(we?.usualStart.minute, 30)
        XCTAssertEqual(w?.knownMeals, 40)
        XCTAssertEqual(w?.insufficientHistory, false)
        XCTAssertNil(habit(habits, .dinner, .workday))
    }

    func testFallbackAllDays() {
        // 10 déjeuners le week-end seulement : moins de 15, on prend tous les jours.
        var weekendDays: [Int] = []
        for d in 1...89 where DayKind.of(day(d, 12, 0), timeZone: paris) == .weekend && weekendDays.count < 10 {
            weekendDays.append(d)
        }
        let meals = weekendDays.map { MealRecord(date: day($0, 13, 0), carbs: 40, moment: .lunch) }
        var habits = MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: paris)
        XCTAssertEqual(habit(habits, .lunch, .weekend)?.knownMeals, 10)
        XCTAssertEqual(habit(habits, .lunch, .weekend)?.insufficientHistory, true)
        XCTAssertEqual(habit(habits, .lunch, .workday)?.usualStart.hour, 13)

        // Avec 11 déjeuners en semaine à 12 h : le week-end (10) est calculé sur les 21 repas → 12 h.
        var workDays: [Int] = []
        for d in 1...89 where DayKind.of(day(d, 12, 0), timeZone: paris) == .workday && workDays.count < 11 {
            workDays.append(d)
        }
        let all = meals + workDays.map { MealRecord(date: day($0, 12, 0), carbs: 40, moment: .lunch) }
        habits = MealHabits.habits(meals: all, glucose: [], now: now, timeZone: paris)
        XCTAssertEqual(habit(habits, .lunch, .weekend)?.usualStart.hour, 12)
        XCTAssertEqual(habit(habits, .lunch, .weekend)?.usualStart.minute, 0)
    }

    func testEstimateLowQuartileAndCap() {
        // 30 anciens repas de 60 g (poids 1) et 10 récents de 40 g (poids 2) : 25e centile pondéré = 40 g.
        let old = (15..<45).map { MealRecord(date: day($0, 12, 30), carbs: 60, moment: .lunch) }
        let recent = (1...10).map { MealRecord(date: day($0, 12, 30), carbs: 40, moment: .lunch) }
        let quartile = MealHabits.weightedLowQuartile(old + recent, now: now)
        XCTAssertNotNil(quartile)
        XCTAssertGreaterThanOrEqual(quartile!, 40)
        XCTAssertLessThan(quartile!, 60)
        // Plafond de la spec (§ 4) : moitié du plus gros repas, 60 / 2 = 30 g.
        let habits = MealHabits.habits(meals: old + recent, glucose: [], now: now, timeZone: paris)
        XCTAssertEqual(habit(habits, .lunch, .workday)?.estimatedCarbs, 30)

        // 30 repas de 20 g et un de 30 g : 25e centile 20 g, plafonné à 15 g.
        let small = (1...30).map { MealRecord(date: day($0, 12, 30), carbs: 20, moment: .lunch) }
            + [MealRecord(date: day(31, 12, 30), carbs: 30, moment: .lunch)]
        let h = MealHabits.habits(meals: small, glucose: [], now: now, timeZone: paris)
        XCTAssertEqual(habit(h, .lunch, .workday)?.estimatedCarbs, 15)
        XCTAssertEqual(habit(h, .lunch, .weekend)?.estimatedCarbs, 15)
    }

    func testOldAndInvalidMealsIgnored() {
        let meals = [
            MealRecord(date: day(91, 12, 30), carbs: 50, moment: .lunch),    // plus de 90 jours
            MealRecord(date: day(2, 12, 30), carbs: .nan, moment: .lunch),
            MealRecord(date: day(3, 12, 30), carbs: -10, moment: .lunch)
        ]
        XCTAssertTrue(MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: paris).isEmpty)
    }

    func testUsualRise() {
        // 3 déjeuners avec glycémie : montées de 40, 50 et 80 → médiane 50.
        var meals: [MealRecord] = []
        var glucose: [GlucosePoint] = []
        for (d, rise) in [(1, 40.0), (2, 50.0), (3, 80.0)] {
            let start = day(d, 12, 30)
            meals.append(MealRecord(date: start, carbs: 50, moment: .lunch))
            glucose.append(GlucosePoint(date: start.addingTimeInterval(-5 * 60), mgdl: 120))
            glucose.append(GlucosePoint(date: start.addingTimeInterval(60 * 60), mgdl: 120 + rise))
            glucose.append(GlucosePoint(date: start.addingTimeInterval(3 * 3600), mgdl: 300)) // hors 2 h
        }
        var h = MealHabits.habits(meals: meals, glucose: glucose, now: now, timeZone: paris)
        XCTAssertEqual(habit(h, .lunch, .workday)?.usualRise, 50)
        // Moins de 3 repas avec glycémie : 60 par défaut.
        h = MealHabits.habits(meals: Array(meals.prefix(2)), glucose: glucose, now: now, timeZone: paris)
        XCTAssertEqual(habit(h, .lunch, .workday)?.usualRise, 60)
    }
}
