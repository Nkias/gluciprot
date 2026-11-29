import XCTest
@testable import LoopV4Kit

final class ClosedCorrectionPolicyTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: hour, minute: minute))!
    }

    private func tier(_ glucose: Double?, mealAt: Date?, now: Date, mode: LoopMode = .closed) -> ClosedCorrectionPolicy.Tier {
        ClosedCorrectionPolicy.tier(mode: mode, glucose: glucose, lastMeal: mealAt, now: now, timeZone: paris)
    }

    func testMealWindowThresholds() {
        let meal = date(12, 20), now = date(13, 30)
        XCTAssertEqual(tier(180, mealAt: meal, now: now), .suggest)
        XCTAssertEqual(tier(189.9, mealAt: meal, now: now), .suggest)
        XCTAssertEqual(tier(190, mealAt: meal, now: now), .propose)
        XCTAssertEqual(tier(230, mealAt: meal, now: now), .propose)
        XCTAssertEqual(tier(231, mealAt: meal, now: now), .automatic)
    }

    func testOutsideMealWindowIsProposal() {
        XCTAssertEqual(tier(300, mealAt: date(12, 0), now: date(14, 1)), .propose)
        XCTAssertEqual(tier(300, mealAt: nil, now: date(15)), .propose)
        // Repas daté dans le futur : ignoré.
        XCTAssertEqual(tier(300, mealAt: date(16), now: date(15)), .propose)
    }

    func testNightIsAlwaysSuggestion() {
        XCTAssertEqual(tier(300, mealAt: date(0, 10), now: date(1)), .suggest)
        XCTAssertEqual(tier(300, mealAt: nil, now: date(5, 59)), .suggest)
        XCTAssertEqual(tier(300, mealAt: date(5, 30), now: date(6, 1)), .automatic)
    }

    func testOnlyClosedModeAutomates() {
        XCTAssertEqual(tier(300, mealAt: date(12), now: date(13), mode: .semiClosed), .propose)
        XCTAssertEqual(tier(300, mealAt: date(0, 10), now: date(1), mode: .semiClosed), .propose)
    }

    func testUnknownGlucoseNeverAutomatic() {
        XCTAssertEqual(tier(nil, mealAt: date(12), now: date(13)), .propose)
        XCTAssertEqual(tier(.nan, mealAt: date(12), now: date(13)), .propose)
        XCTAssertEqual(tier(.infinity, mealAt: date(12), now: date(13)), .propose)
    }

    func testLastMealIgnoresFuture() {
        let meals = [MealRecord(date: date(8), carbs: 30, moment: .breakfast),
                     MealRecord(date: date(12), carbs: 50, moment: .lunch),
                     MealRecord(date: date(19), carbs: 60, moment: .dinner)]
        XCTAssertEqual(ClosedCorrectionPolicy.lastMeal(meals, now: date(13)), date(12))
        XCTAssertNil(ClosedCorrectionPolicy.lastMeal([], now: date(13)))
    }
}
