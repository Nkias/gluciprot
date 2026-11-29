import XCTest
@testable import LoopV4Kit

final class SafetyLocksTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// Date locale à Paris (15 juin 2026, heure d'été).
    private func parisDate(_ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: hour, minute: minute))!
    }

    /// Entrée neutre : aucun verrou ne doit se déclencher.
    private func neutral(at date: Date? = nil, glucose level: Double = 200) -> GhostInput {
        let now = date ?? parisDate(14, 0)
        let glucose = stride(from: 2, through: 180, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval(-Double($0) * 60), mgdl: level)
        }.sorted { $0.date < $1.date }
        let predicted = stride(from: 5, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval(Double($0) * 60), mgdl: 200)
        }
        return GhostInput(
            date: now, timeZone: paris, glucose: glucose, predicted: predicted,
            insulinOnBoard: 2, loopCorrectionUnits: 0, sensorReliable: true,
            pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: false,
            lastAlcohol: nil, meals: [],
            therapy: TherapyValues(sensitivity: 50, carbRatio: 10, target: 100, suspendThreshold: 70, maxBolus: 5),
            realBolusUnits: 0)
    }

    func testNightIsLocalTime() {
        XCTAssertFalse(NightWindow.contains(parisDate(23, 59), timeZone: paris))
        XCTAssertTrue(NightWindow.contains(parisDate(0, 0), timeZone: paris))
        XCTAssertTrue(NightWindow.contains(parisDate(5, 59), timeZone: paris))
        XCTAssertFalse(NightWindow.contains(parisDate(6, 0), timeZone: paris))
        let bangkok = TimeZone(identifier: "Asia/Bangkok")!
        let threeAmParis = parisDate(3, 0)
        XCTAssertTrue(NightWindow.contains(threeAmParis, timeZone: paris))
        XCTAssertFalse(NightWindow.contains(threeAmParis, timeZone: bangkok))
    }

    func testNeutralHasNoLock() {
        XCTAssertEqual(SafetyLocks.active(for: neutral()), [])
    }

    func testEachLockAlone() {
        // V1
        XCTAssertEqual(SafetyLocks.active(for: neutral(glucose: 119)), [.lowGlucose])

        // V2
        var v2 = neutral()
        v2.predicted[10].mgdl = 89
        XCTAssertEqual(SafetyLocks.active(for: v2), [.lowPrediction])

        // V3 : −1,2 mg/dL/min sur 15 min
        var v3 = neutral()
        let now = v3.date
        let falling = [12, 7, 2].map {
            GlucosePoint(date: now.addingTimeInterval(-Double($0) * 60), mgdl: 200 + 1.2 * Double($0 - 2))
        }
        v3.glucose = v3.glucose.filter { $0.date < now.addingTimeInterval(-15 * 60) } + falling
        XCTAssertEqual(SafetyLocks.active(for: v3), [.falling])

        // V4
        var v4 = neutral()
        v4.insulinOnBoard = 8.1
        XCTAssertEqual(SafetyLocks.active(for: v4), [.highIOB])

        // V5 : dernière mesure il y a 16 min
        var v5 = neutral()
        v5.glucose = v5.glucose.filter { $0.date <= now.addingTimeInterval(-16 * 60) }
        XCTAssertEqual(SafetyLocks.active(for: v5), [.staleGlucose])

        // V6 : saut de 41 mg/dL en 5 min
        var v6 = neutral()
        v6.glucose[v6.glucose.count - 2].mgdl = 159
        XCTAssertEqual(SafetyLocks.active(for: v6), [.unreliableSensor])

        // V6 : capteur signalé non fiable
        var v6b = neutral()
        v6b.sensorReliable = false
        XCTAssertEqual(SafetyLocks.active(for: v6b), [.unreliableSensor])

        // V7
        var v7 = neutral()
        v7.reservoir = 9
        XCTAssertEqual(SafetyLocks.active(for: v7), [.pumpUncertain])
        var v7b = neutral()
        v7b.bolusInProgress = true
        XCTAssertEqual(SafetyLocks.active(for: v7b), [.pumpUncertain])
        var v7c = neutral()
        v7c.pumpReachable = false
        XCTAssertEqual(SafetyLocks.active(for: v7c), [.pumpUncertain])

        // V8
        var v8 = neutral()
        v8.activityActive = true
        XCTAssertEqual(SafetyLocks.active(for: v8), [.activity])

        // V9 : 2 h à Paris
        XCTAssertEqual(SafetyLocks.active(for: neutral(at: parisDate(2, 0))), [.night])

        // V10
        var v10 = neutral()
        v10.lastAlcohol = v10.date.addingTimeInterval(-11 * 3600)
        XCTAssertEqual(SafetyLocks.active(for: v10), [.alcohol])
        var v10b = neutral()
        v10b.lastAlcohol = v10b.date.addingTimeInterval(-13 * 3600)
        XCTAssertEqual(SafetyLocks.active(for: v10b), [])
    }

    func testBoundaries() {
        XCTAssertEqual(SafetyLocks.active(for: neutral(glucose: 120)), [])
        var iob = neutral()
        iob.insulinOnBoard = 8.0
        XCTAssertEqual(SafetyLocks.active(for: iob), [])
        var old = neutral()
        old.glucose = old.glucose.filter { $0.date <= old.date.addingTimeInterval(-17 * 60) }
            + [GlucosePoint(date: old.date.addingTimeInterval(-15 * 60), mgdl: 200)]
        XCTAssertEqual(SafetyLocks.active(for: old), [])
        var reservoir = neutral()
        reservoir.reservoir = 10
        XCTAssertEqual(SafetyLocks.active(for: reservoir), [])
        var alcohol = neutral()
        alcohol.lastAlcohol = alcohol.date.addingTimeInterval(-12 * 3600)
        XCTAssertEqual(SafetyLocks.active(for: alcohol), [])
    }

    func testMissingDataTriggersV5() {
        var input = neutral()
        input.glucose = []
        XCTAssertEqual(SafetyLocks.active(for: input), [.staleGlucose])
    }

    func testLocksKeepDeclarationOrder() {
        var input = neutral(at: parisDate(2, 0))
        input.activityActive = true
        input.insulinOnBoard = 9
        XCTAssertEqual(SafetyLocks.active(for: input), [.highIOB, .activity, .night])
    }

    func testSlopeNeedsThreePoints() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let two = [GlucosePoint(date: now.addingTimeInterval(-240), mgdl: 100),
                   GlucosePoint(date: now, mgdl: 110)]
        XCTAssertNil(SafetyLocks.glucoseSlope(two, over: 15, at: now))
        XCTAssertNil(SafetyLocks.glucoseSlope([], over: 15, at: now))
    }

    func testSlopeTwoSpacedPoints() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let two = [GlucosePoint(date: now.addingTimeInterval(-900), mgdl: 100),
                   GlucosePoint(date: now, mgdl: 130)]
        XCTAssertEqual(try XCTUnwrap(SafetyLocks.glucoseSlope(two, over: 15, at: now)), 2.0, accuracy: 1e-9)
    }

    func testSlopeRegression() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pts = [10, 5, 0].map { GlucosePoint(date: now.addingTimeInterval(-Double($0) * 60), mgdl: 200 - 3 * Double($0)) }
        // Un point hors fenêtre est ignoré.
        let old = GlucosePoint(date: now.addingTimeInterval(-3600), mgdl: 500)
        XCTAssertEqual(try XCTUnwrap(SafetyLocks.glucoseSlope(pts + [old], over: 15, at: now)), 3.0, accuracy: 1e-9)
    }

    func testUnknownReservoirLocks() {
        var input = neutral()
        input.reservoir = nil
        XCTAssertEqual(SafetyLocks.active(for: input), [.pumpUncertain])
    }

    /// Deux dernières mesures espacées de `gap` secondes, la dernière à +`delta`.
    private func jumpInput(gap: Double, delta: Double) -> GhostInput {
        var input = neutral()
        let last = input.glucose.count - 1
        input.glucose[last - 1].mgdl = 150
        input.glucose[last].mgdl = 150 + delta
        input.glucose[last - 1].date = input.glucose[last].date.addingTimeInterval(-gap)
        // Pas d'autre mesure dans l'intervalle : seule cette paire est jugée.
        let lastDate = input.glucose[last].date
        input.glucose = input.glucose.enumerated().filter { index, point in
            index >= last - 1 || point.date < lastDate.addingTimeInterval(-gap - 1)
        }.map(\.element)
        return input
    }

    func testJumpToleratesTimestampJitter() {
        XCTAssertTrue(SafetyLocks.active(for: jumpInput(gap: 302, delta: 41)).contains(.unreliableSensor))
        XCTAssertTrue(SafetyLocks.active(for: jumpInput(gap: 420, delta: 41)).contains(.unreliableSensor))
        XCTAssertFalse(SafetyLocks.active(for: jumpInput(gap: 600, delta: 45)).contains(.unreliableSensor))
    }

    func testNonFiniteValuesLock() {
        for bad in [Double.nan, .infinity] {
            var g = neutral(); g.glucose[5].mgdl = bad
            XCTAssertTrue(SafetyLocks.active(for: g).contains(.unreliableSensor))
            var p = neutral(); p.predicted[3].mgdl = bad
            XCTAssertTrue(SafetyLocks.active(for: p).contains(.unreliableSensor))
            var i = neutral(); i.insulinOnBoard = bad
            XCTAssertTrue(SafetyLocks.active(for: i).contains(.highIOB))
            var r = neutral(); r.reservoir = bad
            XCTAssertTrue(SafetyLocks.active(for: r).contains(.pumpUncertain))
            var t = neutral(); t.therapy.sensitivity = bad
            XCTAssertFalse(SafetyLocks.active(for: t).isEmpty)
        }
    }
}
