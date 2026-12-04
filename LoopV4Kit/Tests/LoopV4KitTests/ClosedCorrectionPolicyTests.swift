import XCTest
@testable import LoopV4Kit

final class ClosedCorrectionPolicyTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour, minute: minute))!
    }

    private func tier(_ glucose: Double?, predicted: Double? = 250, now: Date, mode: LoopMode = .closed) -> ClosedCorrectionPolicy.Tier {
        ClosedCorrectionPolicy.tier(mode: mode, glucose: glucose, predicted30: predicted, now: now, timeZone: paris)
    }

    func testThresholdsDaytime() {
        let now = date(15)
        XCTAssertEqual(tier(189.9, now: now), .suggest)
        XCTAssertEqual(tier(190, now: now), .propose)
        XCTAssertEqual(tier(209.9, now: now), .propose)
        XCTAssertEqual(tier(210, now: now), .automatic)
        XCTAssertEqual(tier(300, now: now), .automatic)
    }

    func testAutomaticNeedsPredictionStillHigh() {
        XCTAssertEqual(tier(230, predicted: 175, now: date(15)), .propose)
        XCTAssertEqual(tier(230, predicted: nil, now: date(15)), .propose)
        XCTAssertEqual(tier(230, predicted: .nan, now: date(15)), .propose)
    }

    func testNightIsAlwaysSuggestion() {
        XCTAssertEqual(tier(300, now: date(1)), .suggest)
        XCTAssertEqual(tier(300, now: date(5, 59)), .suggest)
        XCTAssertEqual(tier(300, now: date(6, 1)), .automatic)
    }

    func testOnlyClosedModeAutomates() {
        XCTAssertEqual(tier(300, now: date(13), mode: .semiClosed), .propose)
        XCTAssertEqual(tier(300, now: date(1), mode: .semiClosed), .propose)
        XCTAssertEqual(tier(150, now: date(13), mode: .semiClosed), .propose)
    }

    func testUnknownGlucoseNeverAutomatic() {
        XCTAssertEqual(tier(nil, now: date(13)), .propose)
        XCTAssertEqual(tier(.nan, now: date(13)), .propose)
        XCTAssertEqual(tier(.infinity, now: date(13)), .propose)
    }

    func testAutomaticUnits() {
        // Après repas : correction entière, 5 U au plus.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 3, inMealWindow: true, glucose: 300, sensitivity: 20,
                                                             insulinOnBoard: 0), 3, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 8, inMealWindow: true, glucose: 400, sensitivity: 20,
                                                             insulinOnBoard: 0), 5, accuracy: 1e-9)
        // Hors repas : 40 %, 2 U au plus.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 3, inMealWindow: false, glucose: 300, sensitivity: 20,
                                                             insulinOnBoard: 0), 1.2, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 8, inMealWindow: false, glucose: 400, sensitivity: 20,
                                                             insulinOnBoard: 0), 2, accuracy: 1e-9)
        // Plancher 110 : 220, sensibilité 20, 4 U actives → (220 − 110) ÷ 20 − 4 = 1,5 U.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 20,
                                                             insulinOnBoard: 4), 1.5, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 20,
                                                             insulinOnBoard: 6), 0)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 0,
                                                             insulinOnBoard: 0), 0)
    }

    func testMealWindowAndPrediction() {
        XCTAssertTrue(ClosedCorrectionPolicy.inMealWindow(lastMeal: date(12), now: date(13, 59)))
        XCTAssertFalse(ClosedCorrectionPolicy.inMealWindow(lastMeal: date(12), now: date(14)))
        XCTAssertFalse(ClosedCorrectionPolicy.inMealWindow(lastMeal: nil, now: date(14)))
        let points = [GlucosePoint(date: date(15, 25), mgdl: 200), GlucosePoint(date: date(15, 30), mgdl: 190)]
        XCTAssertEqual(ClosedCorrectionPolicy.predicted30(points, now: date(15)), 190)
        XCTAssertNil(ClosedCorrectionPolicy.predicted30(points, now: date(14)))
    }

    func testLastMealIgnoresFuture() {
        let meals = [MealRecord(date: date(8), carbs: 30, moment: .breakfast),
                     MealRecord(date: date(12), carbs: 50, moment: .lunch),
                     MealRecord(date: date(19), carbs: 60, moment: .dinner)]
        XCTAssertEqual(ClosedCorrectionPolicy.lastMeal(meals, now: date(13)), date(12))
        XCTAssertNil(ClosedCorrectionPolicy.lastMeal([], now: date(13)))
    }
}
