import XCTest
@testable import LoopV4Kit

final class SensorRecoveryTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func readings(_ values: [Double], every minutes: Double = 5, endingAgo: Double = 1) -> [GlucosePoint] {
        let count = values.count
        return values.enumerated().map {
            GlucosePoint(date: now.addingTimeInterval(-(endingAgo + Double(count - 1 - $0.offset) * minutes) * 60), mgdl: $0.element)
        }
    }

    func testOpensAfterTwentyMinutes() {
        XCTAssertFalse(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 19 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 21 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: false, glucoseAge: nil))
    }

    func testResumesAfterFifteenMinutesOfSteadyReadings() {
        XCTAssertTrue(SensorGuard.canResume(glucose: readings([150, 155, 160]), now: now))
        // Moins de 10 min couvertes.
        XCTAssertFalse(SensorGuard.canResume(glucose: readings([150, 155, 160], every: 2), now: now))
        // Deux mesures seulement.
        XCTAssertFalse(SensorGuard.canResume(glucose: readings([150, 160], every: 10), now: now))
        // Saut de plus de 50.
        XCTAssertFalse(SensorGuard.canResume(glucose: readings([150, 210, 215]), now: now))
        // Dernière mesure trop ancienne.
        XCTAssertFalse(SensorGuard.canResume(glucose: readings([150, 155, 160], endingAgo: 6), now: now))
        // Valeur implausible.
        XCTAssertFalse(SensorGuard.canResume(glucose: readings([150, 155, 20]), now: now))
        // Libre à la minute : 15 mesures régulières.
        XCTAssertTrue(SensorGuard.canResume(glucose: readings(Array(stride(from: 120.0, to: 135.0, by: 1)), every: 1), now: now))
    }

    func testRecoveryStore() {
        let defaults = UserDefaults(suiteName: "SensorRecoveryTests")!
        defaults.removePersistentDomain(forName: "SensorRecoveryTests")
        let store = SensorRecoveryStore(defaults: defaults)
        XCTAssertNil(store.pending)
        store.save(.closed, openedAt: now)
        XCTAssertEqual(store.pending?.mode, .closed)
        store.save(.open, openedAt: now)
        XCTAssertNil(store.pending)
        XCTAssertFalse(SensorRecoveryStore.changedByHand(modeChangedAt: now.addingTimeInterval(1), openedAt: now))
        XCTAssertTrue(SensorRecoveryStore.changedByHand(modeChangedAt: now.addingTimeInterval(600), openedAt: now))
    }
}
