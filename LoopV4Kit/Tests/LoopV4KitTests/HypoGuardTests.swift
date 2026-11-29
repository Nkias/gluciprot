import XCTest
@testable import LoopV4Kit

final class HypoGuardTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Mesures toutes les 5 min, la dernière à `now` : valeurs de la plus ancienne à la plus récente.
    private func points(_ values: [Double], lastAge: TimeInterval = 0) -> [GlucosePoint] {
        values.enumerated().map { index, value in
            GlucosePoint(date: now.addingTimeInterval(-lastAge - Double(values.count - 1 - index) * 300), mgdl: value)
        }
    }

    func testNothingWhenStableOrHigh() {
        XCTAssertNil(HypoGuard.evaluate(glucose: points([120, 119, 121, 120]), now: now))
        // Chute brutale mais encore au-dessus de 100 : rien.
        XCTAssertNil(HypoGuard.evaluate(glucose: points([180, 165, 150, 140]), now: now))
        // Sous 95 mais stable ou en remontée : rien.
        XCTAssertNil(HypoGuard.evaluate(glucose: points([88, 88, 89, 90]), now: now))
    }

    func testFastDropUnder100CutsOneHour() {
        let d = HypoGuard.evaluate(glucose: points([130, 118, 106, 98]), now: now)
        XCTAssertEqual(d?.trigger, .fastDrop)
        XCTAssertEqual(d?.cutMinutes, 60)
    }

    func testSlowDropWaitsFor95ThenCuts30() {
        XCTAssertNil(HypoGuard.evaluate(glucose: points([106, 103, 100, 97]), now: now), "pas encore à 95")
        let d = HypoGuard.evaluate(glucose: points([104, 101, 98, 95]), now: now)
        XCTAssertEqual(d?.trigger, .slowDrop)
        XCTAssertEqual(d?.cutMinutes, 30)
    }

    func testUnder70AlwaysAlarms() {
        let stable = HypoGuard.evaluate(glucose: points([68, 68, 68, 68]), now: now)
        XCTAssertEqual(stable?.trigger, .urgentLow)
        XCTAssertEqual(stable?.cutMinutes, 60)
        XCTAssertEqual(HypoGuard.evaluate(glucose: points([66]), now: now)?.trigger, .urgentLow, "une seule mesure suffit")
        // Sous 70 et en chute brutale : la coupure d'une heure l'emporte.
        XCTAssertEqual(HypoGuard.evaluate(glucose: points([110, 95, 80, 66]), now: now)?.cutMinutes, 60)
    }

    func testStaleGlucoseDecidesNothing() {
        XCTAssertNil(HypoGuard.evaluate(glucose: points([110, 95, 80, 60], lastAge: 16 * 60), now: now))
        XCTAssertNotNil(HypoGuard.evaluate(glucose: points([110, 95, 80, 60], lastAge: 14 * 60), now: now))
    }

    func testStillLowAfterCutTriggersAgain() {
        // Même condition une demi-heure plus tard : la décision revient, donc on recoupe.
        let later = now.addingTimeInterval(1800)
        let again = [GlucosePoint(date: later.addingTimeInterval(-900), mgdl: 92), GlucosePoint(date: later, mgdl: 84)]
        XCTAssertEqual(HypoGuard.evaluate(glucose: again, now: later)?.trigger, .slowDrop)
    }

    func testMessagesSayWhatIsDoneWithBasal() {
        let d = HypoGuard.Decision(trigger: .fastDrop, glucose: 98, ratePerMinute: -2.4, cutMinutes: 60)
        XCTAssertTrue(d.body(cut: .started).contains("Basale coupée pour 60 min"))
        XCTAssertTrue(d.body(cut: .manual).contains("sur le PDM"))
    }
}
