import XCTest
@testable import LoopV4Kit

final class CorrectionPolicyTests: XCTestCase {
    // Tests écrits pour les plafonds du cahier du 1er novembre : rejoués avec eux (ceux en vigueur ont changé
    // le 15/11/2026, voir `DoseLimitsTests`).
    override func setUp() { super.setUp(); DoseLimits.current = .spec }
    override func tearDown() { DoseLimits.current = .november15; super.tearDown() }

    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// Entrée neutre à 14 h : glycémie et prévision à 1 h réglables, aucun verrou.
    private func input(glucose: Double = 260, predicted1h: Double = 230, correction: Double) -> GhostInput {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14, minute: 0))!
        let past = stride(from: 2, through: 180, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval(-Double($0) * 60), mgdl: glucose)
        }.sorted { $0.date < $1.date }
        let future = stride(from: 5, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval(Double($0) * 60), mgdl: $0 == 60 ? predicted1h : 200)
        }
        return GhostInput(
            date: now, timeZone: paris, glucose: past, predicted: future,
            insulinOnBoard: 2, loopCorrectionUnits: correction, sensorReliable: true,
            pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: false,
            lastAlcohol: nil, meals: [],
            therapy: TherapyValues(sensitivity: 50, carbRatio: 10, target: 100, suspendThreshold: 70, maxBolus: 5),
            realBolusUnits: 0)
    }

    private func units(_ i: GhostInput, locks: [SafetyLock] = [],
                       previous: [(date: Date, units: Double)] = []) -> Double {
        CorrectionPolicy.units(for: i, locks: locks, previousAutomatic: previous)
    }

    private func ago(_ i: GhostInput, _ minutes: Double, _ u: Double) -> (date: Date, units: Double) {
        (i.date.addingTimeInterval(-minutes * 60), u)
    }

    func testFortyPercentCappedAtOneUnit() {
        XCTAssertEqual(units(input(correction: 5)), 1.0)
        XCTAssertEqual(units(input(correction: 2)), 0.8, accuracy: 1e-9)
    }

    func testThresholds() {
        XCTAssertEqual(units(input(glucose: 180, correction: 3)), 0)
        XCTAssertEqual(units(input(predicted1h: 180, correction: 3)), 0)
        XCTAssertEqual(units(input(glucose: 181, predicted1h: 181, correction: 3)), 1.0)
    }

    func testHourlyCap() {
        let i = input(correction: 3)
        XCTAssertEqual(units(i, previous: [ago(i, 30, 2.5)]), 0.5, accuracy: 1e-9)
        XCTAssertEqual(units(i, previous: [ago(i, 30, 3)]), 0)
        XCTAssertEqual(units(i, previous: [ago(i, 61, 3)]), 1.0)
    }

    func testAnyLockBlocks() {
        let i = input(correction: 3)
        for lock in SafetyLock.allCases {
            let d = CorrectionPolicy.decide(for: i, locks: [lock], previousAutomatic: [])
            XCTAssertEqual(d.units, 0, "\(lock)")
            XCTAssertFalse(d.needsValidation, "\(lock)")
        }
    }

    func testRoundedToPumpStep() {
        // 0,4 × 1,9 = 0,76 → 0,75 ; 0,4 × 1,1 = 0,44 → 0,40
        XCTAssertEqual(units(input(correction: 1.9)), 0.75, accuracy: 1e-9)
        XCTAssertEqual(units(input(correction: 1.1)), 0.4, accuracy: 1e-9) // 0,44 → 0,40
    }

    func testInvalidCorrectionGivesZero() {
        XCTAssertEqual(units(input(correction: .nan)), 0)
        XCTAssertEqual(units(input(correction: .infinity)), 0)
        XCTAssertEqual(units(input(correction: -2)), 0)
    }

    func testNoPredictionAtOneHourGivesZero() {
        var i = input(correction: 3)
        i.predicted = []
        XCTAssertEqual(units(i), 0)
    }

    func testValidationAboveFiveUnits() {
        let d = CorrectionPolicy.decide(for: input(correction: 5.5), locks: [], previousAutomatic: [])
        XCTAssertTrue(d.needsValidation)
        XCTAssertEqual(d.units, 0)
        XCTAssertFalse(d.reason.isEmpty)
        // Correction de 8 U : validation aussi.
        let big = CorrectionPolicy.decide(for: input(correction: 8), locks: [], previousAutomatic: [])
        XCTAssertTrue(big.needsValidation)
        XCTAssertEqual(big.units, 0)
        // À valider : la dose ordinaire (40 %, ≤ 1 U), jamais les 5,5 ou 8 U.
        XCTAssertEqual(d.validationUnits, 1)
        XCTAssertEqual(big.validationUnits, 1)
        // Exactement 5 U : automatique.
        let five = CorrectionPolicy.decide(for: input(correction: 5), locks: [], previousAutomatic: [])
        XCTAssertFalse(five.needsValidation)
    }

    func testEpisodeTotalFiveUnits() {
        let i = input(correction: 3)
        let recent = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [ago(i, 90, 4.6)])
        XCTAssertTrue(recent.needsValidation)
        XCTAssertEqual(recent.units, 0)
        XCTAssertEqual(recent.validationUnits, 1)
        // Plafond horaire déjà atteint : rien à valider.
        let full = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [ago(i, 90, 2), ago(i, 30, 3)])
        XCTAssertTrue(full.needsValidation)
        XCTAssertNil(full.validationUnits)
        // Doses de plus de 3 h : ne comptent plus.
        let old = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [ago(i, 181, 4.6)])
        XCTAssertFalse(old.needsValidation)
        XCTAssertEqual(old.units, 1.0)
    }

    func testValidationNotRequiredWhenLockedOrBelowThreshold() {
        let d = CorrectionPolicy.decide(for: input(glucose: 150, correction: 9), locks: [], previousAutomatic: [])
        XCTAssertEqual(d.units, 0)
        XCTAssertFalse(d.needsValidation)
    }

    func testCorruptHistoryBlocks() {
        let i = input(correction: 3)
        for bad in [Double.nan, .infinity, -1] {
            let d = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [ago(i, 30, bad)])
            XCTAssertEqual(d.units, 0)
            XCTAssertFalse(d.needsValidation)
            XCTAssertEqual(d.reason, "Historique des doses incohérent")
        }
    }

    func testFutureDatedDoseCounts() {
        let i = input(correction: 3)
        let future = (date: i.date.addingTimeInterval(120), units: 1.0)
        XCTAssertEqual(units(i, previous: [(future.date, 2.5)]), 0.5, accuracy: 1e-9)
        let d = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [(future.date, 4.5)])
        XCTAssertTrue(d.needsValidation)
    }

    func testWindowBoundariesInclusive() {
        let i = input(correction: 3)
        XCTAssertEqual(units(i, previous: [ago(i, 60, 3)]), 0)
        let d = CorrectionPolicy.decide(for: i, locks: [], previousAutomatic: [ago(i, 180, 4.6)])
        XCTAssertTrue(d.needsValidation)
    }

    func testPredictionToleranceBoundary() {
        var i = input(correction: 3)
        // Seul point à +70 min (à 10 min) : accepté ; à +71 min : refusé.
        i.predicted = [GlucosePoint(date: i.date.addingTimeInterval(70 * 60), mgdl: 230)]
        XCTAssertEqual(units(i), 1.0)
        i.predicted = [GlucosePoint(date: i.date.addingTimeInterval(71 * 60), mgdl: 230)]
        XCTAssertEqual(units(i), 0)
    }
}
