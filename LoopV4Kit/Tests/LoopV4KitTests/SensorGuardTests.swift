import XCTest
@testable import LoopV4Kit

final class SensorGuardTests: XCTestCase {
    func testBolusNeedsReadingUnderFiveMinutes() {
        XCTAssertTrue(SensorGuard.allowsAutomaticBolus(glucoseAge: 35))
        XCTAssertTrue(SensorGuard.allowsAutomaticBolus(glucoseAge: 299))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: 300))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: 600))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: nil), "aucune mesure : pas de bolus")
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: -3600), "mesure datée du futur : pas de bolus")
        XCTAssertTrue(SensorGuard.heldBody(glucoseAge: 7 * 60).contains("7 min"))
    }

    func testWarningOnlyWhenHighAndStale() {
        XCTAssertNil(SensorGuard.warning(glucoseAge: 9 * 60, lastGlucose: 250))
        XCTAssertEqual(SensorGuard.warning(glucoseAge: 11 * 60, lastGlucose: 250), .message)
        XCTAssertEqual(SensorGuard.warning(glucoseAge: 21 * 60, lastGlucose: 250), .messageWithBeep)
        XCTAssertNil(SensorGuard.warning(glucoseAge: 30 * 60, lastGlucose: 120), "glycémie normale : pas de bolus attendu")
        XCTAssertNil(SensorGuard.warning(glucoseAge: nil, lastGlucose: 250))
    }

    func testOpenLoopAfterTwentyMinutesOrWithoutSensor() {
        XCTAssertFalse(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 19 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 21 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: false, glucoseAge: 30), "capteur retiré : tout de suite")
        XCTAssertFalse(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: nil), "âge inconnu : pas de bascule à tort")
    }
}
