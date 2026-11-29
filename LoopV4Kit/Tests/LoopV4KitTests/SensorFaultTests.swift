import XCTest
@testable import LoopV4Kit

final class SensorFaultTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "test.sensorFault.\(UUID().uuidString)")! }

    func testInactiveByDefaultAndAfterClear() {
        let s = SensorFaultStore(defaults: defaults())
        XCTAssertFalse(s.isActive(now: now))
        s.declare(now: now)
        XCTAssertEqual(s.since(now: now.addingTimeInterval(60)), now)
        s.clear()
        XCTAssertFalse(s.isActive(now: now.addingTimeInterval(60)))
    }

    /// La déclaration ne tombe jamais seule : seul l'utilisateur dit que le capteur remarche.
    func testNeverExpiresByItself() {
        let s = SensorFaultStore(defaults: defaults())
        s.declare(now: now)
        XCTAssertTrue(s.isActive(now: now.addingTimeInterval(6 * 3600 + 1)))
        XCTAssertTrue(s.isActive(now: now.addingTimeInterval(30 * 86_400)))
    }

    /// Horloge reculée : la déclaration tient (rester en boucle ouverte est le côté sûr).
    func testClockSetBackKeepsDeclaration() {
        let s = SensorFaultStore(defaults: defaults())
        s.declare(now: now)
        XCTAssertTrue(s.isActive(now: now.addingTimeInterval(-3600)))
    }

    /// Capteur déclaré défaillant : boucle ouverte d'office ; le mode choisi revient quand le capteur remarche.
    func testModeOpensThenReturnsToChosenMode() {
        let d = defaults()
        let modes = LoopModeStore(defaults: d)
        let fault = SensorFaultStore(defaults: d)
        modes.set(.closed)
        XCTAssertEqual(modes.mode, .closed)
        fault.declare(now: Date())
        XCTAssertEqual(modes.mode, .open)
        XCTAssertEqual(modes.chosenMode, .closed)
        fault.clear()
        XCTAssertEqual(modes.mode, .closed)
    }

    /// Un mode choisi pendant la déclaration ne referme pas la boucle : il attend que le capteur remarche.
    func testModeChosenDuringFaultWaits() {
        let d = defaults()
        let modes = LoopModeStore(defaults: d)
        let fault = SensorFaultStore(defaults: d)
        fault.declare(now: Date())
        modes.set(.closed)
        XCTAssertEqual(modes.mode, .open)
        fault.clear()
        XCTAssertEqual(modes.mode, .closed)
    }

    func testModeChangeIsAnnounced() {
        let d = defaults()
        let announced = expectation(forNotification: LoopModeStore.didChange, object: nil)
        SensorFaultStore(defaults: d).declare(now: now)
        wait(for: [announced], timeout: 1)
    }

    /// Mesure au doigt : valable 15 min pour calculer une dose.
    func testManualGlucoseFreshness() {
        XCTAssertFalse(SensorFaultStore.manualGlucoseIsFresh(enteredAt: nil, now: now))
        XCTAssertTrue(SensorFaultStore.manualGlucoseIsFresh(enteredAt: now, now: now))
        XCTAssertTrue(SensorFaultStore.manualGlucoseIsFresh(enteredAt: now.addingTimeInterval(-15 * 60), now: now))
        XCTAssertFalse(SensorFaultStore.manualGlucoseIsFresh(enteredAt: now.addingTimeInterval(-15 * 60 - 1), now: now))
        XCTAssertFalse(SensorFaultStore.manualGlucoseIsFresh(enteredAt: now.addingTimeInterval(3600), now: now))
    }
}
