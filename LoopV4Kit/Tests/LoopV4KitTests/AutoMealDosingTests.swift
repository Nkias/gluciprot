import XCTest
@testable import LoopV4Kit

final class AutoMealDosingTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: hour, minute: minute))!
    }

    private func series(from start: Date, values: [Double], every minutes: Double = 5) -> [GlucosePoint] {
        values.enumerated().map { GlucosePoint(date: start.addingTimeInterval(Double($0.offset) * minutes * 60), mgdl: $0.element) }
    }

    private func episode(start: Date, estimate: Double = 10, baseline: Double = 150) -> AutoMealEpisode {
        AutoMealEpisode(moment: .lunch, mealTime: start.addingTimeInterval(20 * 60), start: start,
                        estimatedUnits: estimate, baselineGlucose: baseline)
    }

    // MARK: Départ

    func testCanStartOnlyClosedPilotedDaytime() {
        let noon = date(12)
        XCTAssertTrue(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 0, lastMeal: nil))
        XCTAssertTrue(AutoMealDosing.canStart(mode: .semiClosed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .open, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: false, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: date(5, 50), timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
    }

    func testNoStartAfterRecentBolusOrMeal() {
        let noon = date(12)
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 2, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: nil, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: date(11)))
        XCTAssertTrue(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 1.9, lastMeal: date(10)))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 0,
                                               recentBolusUnits: 0, lastMeal: nil))
    }

    // MARK: 1re partie

    func testFirstPartIsFortyPercentWhenGlucoseAllows() {
        // 300 mg/dL, sensibilité 20 : marge (300 − 100) ÷ 20 = 10 U ; 40 % de 10 U = 4 U.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 20, insulinOnBoard: 0), 4, accuracy: 1e-9)
    }

    func testFirstPartNeverTakesGlucoseUnderFloor() {
        // 183, insuline active 2,1 : (183 − 100) ÷ 20 − 2,1 = 2,05 U.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 183, sensitivity: 20, insulinOnBoard: 2.1), 2.05, accuracy: 1e-9)
        // 120 : 1 U au plus.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 120, sensitivity: 20, insulinOnBoard: 0), 1, accuracy: 1e-9)
        // Sous 100, ou insuline active qui mange la marge : rien.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 95, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 140, sensitivity: 20, insulinOnBoard: 3), 0)
    }

    func testFirstPartCappedAndSafeOnBadData() {
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 20, glucose: 400, sensitivity: 20, insulinOnBoard: 0), 5, accuracy: 1e-9)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: nil, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: .nan, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 0, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 20, insulinOnBoard: .nan), 0)
    }

    // MARK: Montée et suite

    func testWaitsWithoutRiseThenStopsAfterOneHour() {
        let start = date(12)
        let flat = series(from: start, values: Array(repeating: 150, count: 13))
        var e = episode(start: start)
        e.sentUnits = 4
        e.lastSend = start
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(30 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(60 * 60)), .end(.noRise))
    }

    func testSendsRestWhenRiseDetectedInStepsOfFive() {
        let start = date(12)
        var e = episode(start: start, estimate: 13)
        e.sentUnits = 2
        e.lastSend = start
        let rising = series(from: start, values: [150, 150, 152, 158, 166])   // +16 en 20 min
        let now = start.addingTimeInterval(20 * 60)
        XCTAssertTrue(AutoMealDosing.isRising(baseline: 150, glucose: rising, now: now))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: now), .send(5))
        // 10 min après un envoi : on attend 15 min.
        e.sentUnits = 7
        e.lastSend = now
        e.riseSeen = true
        let later = series(from: start, values: [150, 150, 152, 158, 166, 175, 184])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: later, now: now.addingTimeInterval(10 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: later + [GlucosePoint(date: now.addingTimeInterval(15 * 60), mgdl: 190)],
                                           now: now.addingTimeInterval(15 * 60)), .send(5))
    }

    func testNeverExceedsEstimate() {
        let start = date(12)
        var e = episode(start: start, estimate: 10)
        e.sentUnits = 8.5
        e.lastSend = start
        e.riseSeen = true
        let rising = series(from: start, values: [150, 160, 170, 180, 190, 200])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: start.addingTimeInterval(25 * 60)), .send(1.5))
        e.sentUnits = 10
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: start.addingTimeInterval(45 * 60)), .end(.complete))
    }

    func testRiseNeedsFreshGlucose() {
        let start = date(12)
        let old = series(from: start, values: [150, 170])
        XCTAssertFalse(AutoMealDosing.isRising(baseline: 150, glucose: old, now: start.addingTimeInterval(40 * 60)))
    }

    func testAfterRiseSeenNoNoRiseStopButWindowEnds() {
        let start = date(12)
        var e = episode(start: start)
        e.sentUnits = 4
        e.riseSeen = true
        let flat = series(from: start, values: Array(repeating: 150, count: 25))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(90 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(120 * 60)), .end(.windowOver))
    }
}

/// « Envoyer le reste » et repas plus petit que prévu (validés le 01/12/2026).
final class AutoMealRemainderTests: XCTestCase {
    /// Petit-déjeuner du 01/12 : 7 U prévus, 1,6 U envoyés, glycémie 132, cible 100, sensibilité 20, IOB 1,61.
    private let breakfast = AutoMealRemainderContext(moment: .breakfast, estimatedUnits: 7, sentUnits: 1.6, carbRatio: 5,
                                                     sensitivity: 20, target: 100, glucose: 132, insulinOnBoard: 1.61)

    func testUsualTakesSmallerOfPlannedAndComputed() {
        let r = AutoMealRemainder.make(breakfast, size: .usual, carbs: nil)
        XCTAssertEqual(r.planned, 5.4, accuracy: 1e-9)
        XCTAssertEqual(r.computed!, 7 + 1.6 - 1.61, accuracy: 1e-9)
        XCTAssertEqual(r.units, 5.4, accuracy: 1e-9)
        XCTAssertTrue(r.explanation.hasPrefix("Prévu 7 U − déjà envoyé 1,6 U = 5,4 U"))
    }

    func testSizeAndCarbs() {
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .smaller, carbs: nil).units, 3.3, accuracy: 1e-9)   // 4,9 − 1,6
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .larger, carbs: nil).units, 7.5, accuracy: 1e-9)    // 9,1 − 1,6
        // 20 g au ratio 5 : 4 U − 1,6 = 2,4 U.
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .larger, carbs: 20).units, 2.4, accuracy: 1e-9)
    }

    func testFallingGlucoseLimitsDose() {
        var low = breakfast
        low.glucose = 80                         // 7 − 1 − 1,61 = 4,39
        XCTAssertEqual(AutoMealRemainder.make(low, size: .usual, carbs: nil).units, 4.35, accuracy: 1e-9)
        low.glucose = nil
        XCTAssertEqual(AutoMealRemainder.make(low, size: .usual, carbs: nil).units, 0)
    }

    func testExcessAndCarbs() {
        // Repas de 10 g au ratio 5 (2 U), glycémie à la cible, 4 U actives : 2 U de trop, 10 g à prévoir.
        let excess = AutoMealExcess.excess(mealUnits: 2, correction: 0, deductedInsulin: 4)
        XCTAssertEqual(excess!, 2, accuracy: 1e-9)
        XCTAssertEqual(AutoMealExcess.carbs(for: 2, carbRatio: 5), 10)
        XCTAssertNil(AutoMealExcess.excess(mealUnits: 2, correction: 0, deductedInsulin: 2.1))
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 2, scheduledRate: 1), 120)
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 0.4, scheduledRate: 1), 30)
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 1, scheduledRate: 1), 60)
    }
}
