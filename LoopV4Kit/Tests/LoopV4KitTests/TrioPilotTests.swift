import XCTest
@testable import LoopV4Kit

final class TrioPilotTests: XCTestCase {

    /// Tests écrits quand la boucle fermée faisait des bolus automatiques : règle levée (voir `NoAutomaticBolusTests`).
    override func invokeTest() {
        let saved = AutomaticBolus.allowed
        AutomaticBolus.allowed = true
        defer { AutomaticBolus.allowed = saved }
        super.invokeTest()
    }
    private func decision(rate: Double? = nil, duration: Double? = nil, units: Double? = nil) -> OrefDosing.Decision {
        var d = OrefDosing.Decision()
        d.rate = rate; d.duration = duration; d.units = units
        return d
    }

    func testNoDecisionOrErrorSendsNothing() {
        XCTAssertTrue(TrioPilot.order(from: nil, currentTemp: .none, maxBolus: 10).isEmpty)
        var d = decision(rate: 3, duration: 30, units: 1)
        d.error = "données incohérentes"
        XCTAssertTrue(TrioPilot.order(from: d, currentTemp: .none, maxBolus: 10).isEmpty)
    }

    func testTempBasalIsCappedAtThirtyMinutes() {
        let order = TrioPilot.order(from: decision(rate: 0, duration: 120), currentTemp: .none, maxBolus: 10)
        XCTAssertEqual(order.basal, .set(rate: 0, minutes: 30))
    }

    /// Une longue basale coupée déjà en cours n'est pas renvoyée à chaque boucle.
    func testLongZeroTempAlreadyRunningIsNotResent() {
        let running = OrefDosing.CurrentTemp(duration: 26, rate: 0)
        XCTAssertNil(TrioPilot.order(from: decision(rate: 0, duration: 90), currentTemp: running, maxBolus: 10).basal)
        let ending = OrefDosing.CurrentTemp(duration: 12, rate: 0)
        XCTAssertEqual(TrioPilot.order(from: decision(rate: 0, duration: 90), currentTemp: ending, maxBolus: 10).basal,
                       .set(rate: 0, minutes: 30))
    }

    func testCancelOnlyWhenATempIsRunning() {
        XCTAssertNil(TrioPilot.order(from: decision(rate: 0, duration: 0), currentTemp: .none, maxBolus: 10).basal)
        XCTAssertEqual(TrioPilot.order(from: decision(rate: 0, duration: 0), currentTemp: .init(duration: 10, rate: 2), maxBolus: 10).basal,
                       .cancel)
    }

    func testMicroBolusNeverExceedsMaxBolus() {
        XCTAssertEqual(TrioPilot.order(from: decision(units: 0.6), currentTemp: .none, maxBolus: 10).bolus, 0.6)
        XCTAssertEqual(TrioPilot.order(from: decision(units: 3), currentTemp: .none, maxBolus: 2).bolus, 2)
        XCTAssertNil(TrioPilot.order(from: decision(units: 3), currentTemp: .none, maxBolus: .nan).bolus)
        XCTAssertNil(TrioPilot.order(from: decision(units: .nan), currentTemp: .none, maxBolus: 5).bolus)
    }

    func testMicroBolusOnlyInClosedLoop() {
        XCTAssertTrue(TrioPilot.microBolusAllowed(mode: .closed))
        XCTAssertFalse(TrioPilot.microBolusAllowed(mode: .semiClosed))
        XCTAssertFalse(TrioPilot.microBolusAllowed(mode: .open))
    }
}
