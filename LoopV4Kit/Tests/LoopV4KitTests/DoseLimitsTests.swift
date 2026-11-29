import XCTest
@testable import LoopV4Kit

/// Plafonds en vigueur depuis le 15/11/2026 : 5 U par dose, 15 U de corrections sur 3 h avant validation.
final class DoseLimitsTests: XCTestCase {
    func testLimitsInForce() {
        XCTAssertEqual(DoseLimits.current, .november15)
        XCTAssertEqual(CorrectionPolicy.maxPerDose, 5)
        XCTAssertEqual(CorrectionPolicy.validationLimit, 15)
        XCTAssertEqual(GhostEngine.maxPerLoop, 5)
        XCTAssertLessThan(CorrectionPolicy.validationLimit, BolusCeiling.limit, "le plafond commun de 25 U reste au-dessus")
    }

    private func input(correction: Double, now: Date) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 300) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 300) }
        return GhostInput(date: now, timeZone: TimeZone(identifier: "Europe/Paris")!, glucose: past, predicted: future,
                          insulinOnBoard: 0, loopCorrectionUnits: correction, sensorReliable: true, pumpReachable: true,
                          reservoir: 100, bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    func testFirstDoseIsHalfCappedAtFive() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // Il manque 8 U : la moitié, 4 U.
        let d = CorrectionPolicy.decide(for: input(correction: 8, now: now), locks: [], previousAutomatic: [])
        XCTAssertEqual(d.units, 4, accuracy: 1e-6)
        // Il manque 14 U : la moitié ferait 7 U, plafonnée à 5 U.
        let capped = CorrectionPolicy.decide(for: input(correction: 14, now: now), locks: [], previousAutomatic: [])
        XCTAssertEqual(capped.units, 5, accuracy: 1e-6)
        // Plus de 15 U nécessaires : rien n'est donné seul, validation demandée.
        let big = CorrectionPolicy.decide(for: input(correction: 30, now: now), locks: [], previousAutomatic: [])
        XCTAssertEqual(big.units, 0)
        XCTAssertTrue(big.needsValidation)
    }

    func testFollowUpWaitsThenStepsOfTwo() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // Première dose il y a 5 puis 10 min : on attend son effet.
        for minutes in [5.0, 10.0] {
            let wait = CorrectionPolicy.decide(for: input(correction: 8, now: now), locks: [],
                                               previousAutomatic: [(date: now.addingTimeInterval(-minutes * 60), units: 4)])
            XCTAssertEqual(wait.units, 0, "\(minutes) min après")
            XCTAssertFalse(wait.needsValidation)
        }
        // 15 min après : un pas de 2 U au plus, même s'il manque encore 8 U.
        let step = CorrectionPolicy.decide(for: input(correction: 8, now: now), locks: [],
                                           previousAutomatic: [(date: now.addingTimeInterval(-15 * 60), units: 4)])
        XCTAssertEqual(step.units, 2, accuracy: 1e-6)
        // Il ne manque plus que 1 U : la moitié, 0,5 U.
        let small = CorrectionPolicy.decide(for: input(correction: 1, now: now), locks: [],
                                            previousAutomatic: [(date: now.addingTimeInterval(-20 * 60), units: 4)])
        XCTAssertEqual(small.units, 0.5, accuracy: 1e-6)
        // Plus de 3 h après la dernière correction : nouvel épisode, première dose jusqu'à 5 U.
        let fresh = CorrectionPolicy.decide(for: input(correction: 14, now: now), locks: [],
                                            previousAutomatic: [(date: now.addingTimeInterval(-181 * 60), units: 4)])
        XCTAssertEqual(fresh.units, 5, accuracy: 1e-6)
    }

    func testValidationAskedAboveFifteenUnitsOverThreeHours() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        // 14 U déjà données en corrections sur 3 h.
        let previous = [(date: now.addingTimeInterval(-170 * 60), units: 5.0), (date: now.addingTimeInterval(-100 * 60), units: 5.0),
                        (date: now.addingTimeInterval(-65 * 60), units: 4.0)]
        let d = CorrectionPolicy.decide(for: input(correction: 10, now: now), locks: [], previousAutomatic: previous)
        XCTAssertTrue(d.needsValidation, "14 U déjà données + 2 U dépasseraient 15 U : validation")
        XCTAssertEqual(d.units, 0)
    }
}
