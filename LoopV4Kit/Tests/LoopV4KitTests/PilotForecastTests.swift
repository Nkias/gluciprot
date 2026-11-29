import XCTest
@testable import LoopV4Kit

final class PilotForecastTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func points(_ n: Int) -> [GlucosePoint] {
        (0..<n).map { GlucosePoint(date: now.addingTimeInterval(Double($0) * 300), mgdl: 150 - Double($0)) }
    }

    func testFreshForecastIsShownWithItsName() {
        let store = PilotForecastStore()
        store.set(name: "Trio", points: points(10), date: now)
        XCTAssertEqual(store.current(now: now.addingTimeInterval(600))?.name, "Trio")
        XCTAssertEqual(PilotForecastStore.chartTitle(store.current(now: now)), "Glycémie · prévision Trio en couleur, Loop en gris")
    }

    func testStaleEmptyOrClearedForecastIsNotShown() {
        let store = PilotForecastStore()
        store.set(name: "Trio", points: points(10), date: now)
        XCTAssertNil(store.current(now: now.addingTimeInterval(16 * 60)))
        store.set(name: "Trio", points: points(1), date: now)
        XCTAssertNil(store.current(now: now))
        store.set(name: "sur mesure", points: points(10), date: now)
        store.clear()
        XCTAssertNil(store.current(now: now))
        XCTAssertEqual(PilotForecastStore.chartTitle(nil), "Glycémie")
    }

    /// Écran verrouillé : un point toutes les 10 min sur 6 h, prévision courte prolongée à plat.
    func testResamplingCoversSixHours() throws {
        // 4 h de prévision toutes les 5 min, de 150 à 102.
        let r = try XCTUnwrap(PilotForecastStore.resampled(points(49)))
        XCTAssertEqual(r.start, now)
        XCTAssertEqual(r.values.count, 37)
        XCTAssertEqual(r.values[0], 150, accuracy: 1e-9)
        XCTAssertEqual(r.values[1], 148, accuracy: 1e-9)      // +10 min
        XCTAssertEqual(r.values[24], 102, accuracy: 1e-9)     // +4 h, dernier point
        XCTAssertEqual(r.values[36], 102, accuracy: 1e-9)     // +6 h, prolongé à plat
        XCTAssertNil(PilotForecastStore.resampled(points(1)))
    }

    func testResamplingInterpolatesIrregularPoints() throws {
        let irregular = [GlucosePoint(date: now, mgdl: 100), GlucosePoint(date: now.addingTimeInterval(1800), mgdl: 160)]
        let r = try XCTUnwrap(PilotForecastStore.resampled(irregular, step: 600, horizon: 1800))
        XCTAssertEqual(r.values, [100, 120, 140, 160])
    }
}
