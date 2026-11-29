import XCTest
@testable import LoopV4Kit

/// Moteur v4-2 : la prévision sur mesure décide, celle de Loop sert de garde-fou (toujours la plus prudente).
final class ForecastGuardTests: XCTestCase {
    // Tests écrits pour les plafonds du cahier du 1er novembre (40 % par boucle) : rejoués avec eux.
    override func setUp() { super.setUp(); DoseLimits.current = .spec }
    override func tearDown() { DoseLimits.current = .november15; super.tearDown() }

    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let therapy = TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10)
    private let insulin = InsulinCurve(durationMinutes: 240, peakMinutes: 75, delayMinutes: 10)

    /// Mardi 3 novembre 2026, 16 h : hors repas habituels et hors nuit.
    private var now: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 16))!
    }

    private func curve(_ value: Double, hours: Double = 6) -> [GlucosePoint] {
        stride(from: 5.0, through: hours * 60, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: value) }
    }

    private func input(loopCorrection: Double = 0, glucose: Double = 220, predicted: Double = 220,
                       custom: [GlucosePoint]? = nil, customInsulinOnly: [GlucosePoint]? = nil) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: glucose) }
        return GhostInput(
            date: now, timeZone: paris, glucose: past, predicted: curve(predicted), insulinOnBoard: 1,
            loopCorrectionUnits: loopCorrection, sensorReliable: true, pumpReachable: true, reservoir: 100,
            bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [], therapy: therapy,
            realBolusUnits: 0, predictedInsulinOnly: curve(200), customPredicted: custom,
            customPredictedInsulinOnly: customInsulinOnly,
            insulinCurves: InsulinCurveHistory(entries: [.init(date: .distantPast, curve: insulin)]))
    }

    // MARK: - Correction sur mesure

    func testFullCorrectionUsesSettingsSensitivityAndTheSmallestNeed() {
        // 200 partout, cible 100, sensibilité 20 : à 4 h, presque toute l'insuline a agi (délai de 10 min de Loop)
        // → 100 / (20 × effet à 4 h), un peu plus de 5 U (plus petit besoin).
        XCTAssertEqual(ForecastGuard.fullCorrection(curve(200), therapy: therapy, curve: insulin, now: now),
                       100 / (20 * insulin.cumulativeEffect(minutes: 240)), accuracy: 1e-9)
        XCTAssertEqual(ForecastGuard.fullCorrection(curve(200), therapy: therapy, curve: insulin, now: now), 5, accuracy: 0.02)
        // Sous la cible : rien.
        XCTAssertEqual(ForecastGuard.fullCorrection(curve(90), therapy: therapy, curve: insulin, now: now), 0)
    }

    func testFullCorrectionIsZeroWhenUnsafeOrIncomplete() {
        var dip = curve(200)
        dip[10].mgdl = 65   // sous le seuil de suspension à 55 min
        XCTAssertEqual(ForecastGuard.fullCorrection(dip, therapy: therapy, curve: insulin, now: now), 0)
        XCTAssertEqual(ForecastGuard.fullCorrection(curve(200, hours: 2), therapy: therapy, curve: insulin, now: now), 0)
        XCTAssertEqual(ForecastGuard.fullCorrection([], therapy: therapy, curve: insulin, now: now), 0)
        var gap = curve(200)
        gap.removeSubrange(10..<14)
        XCTAssertEqual(ForecastGuard.fullCorrection(gap, therapy: therapy, curve: insulin, now: now), 0)
    }

    // MARK: - Moteur

    func testSmallerOfTheTwoCorrectionsIsKept() {
        let journal = GhostJournal.inMemory()
        // Sur mesure : 200 jusqu'à 1 h 30 puis 150 → 2,51 U ; Loop 3 U → 40 % de 2,51 = 1 U (arrondi au pas de la pompe).
        let falling = curve(200).map { GlucosePoint(date: $0.date, mgdl: $0.date.timeIntervalSince(now) > 90 * 60 ? 150 : 200) }
        let custom = GhostEngine.decide(input(loopCorrection: 3, custom: falling), journal: journal)
        XCTAssertEqual(custom.correctionUnits, 1, accuracy: 1e-9)
        XCTAssertTrue(custom.reason.contains("Gluciprote 2,51 U, Loop 3 U"), custom.reason)
        // Sur mesure plus haute (300 → 10 U) : Loop limite à 1 U → 0,4 U.
        let capped = GhostEngine.decide(input(loopCorrection: 1, custom: curve(300)), journal: journal)
        XCTAssertEqual(capped.correctionUnits, 0.4, accuracy: 1e-9)
        XCTAssertTrue(capped.reason.contains("Loop 1 U, la plus petite retenue"), capped.reason)
        // Sans prévision sur mesure dans l'entrée (ancienne entrée, reconstitution) : Loop seule.
        XCTAssertEqual(GhostEngine.decide(input(loopCorrection: 1), journal: journal).correctionUnits, 0.4, accuracy: 1e-9)
    }

    func testCustomBelowThresholdAtOneHourStopsTheCorrection() {
        let d = GhostEngine.decide(input(loopCorrection: 3, custom: curve(170)), journal: GhostJournal.inMemory())
        XCTAssertEqual(d.correctionUnits, 0)
        XCTAssertTrue(d.reason.contains("Gluciprote"), d.reason)
    }

    func testUnreadableCustomForecastGivesNothing() {
        let d = GhostEngine.decide(input(loopCorrection: 3, custom: []), journal: GhostJournal.inMemory())
        XCTAssertEqual(d.totalUnits, 0)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: input(custom: [], customInsulinOnly: []), pendingUnits: 0), 0)
    }

    func testEitherForecastBelow90Locks() {
        var low = curve(220)
        low[20].mgdl = 85   // 1 h 45
        XCTAssertTrue(SafetyLocks.active(for: input(custom: low)).contains(.lowPrediction))
        XCTAssertFalse(SafetyLocks.active(for: input(custom: curve(220))).contains(.lowPrediction))
    }

    func testNoMealGuaranteeKeepsBothScenariosAbove100() {
        // Loop seule (200) : (200 − 100) / 20 = 5 U ; sur mesure 120 : 1 U → 1 U.
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: input(), pendingUnits: 0), 5, accuracy: 1e-9)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: input(customInsulinOnly: curve(120)), pendingUnits: 0),
                       1, accuracy: 1e-9)
    }

    func testBlockedCorrectionIsRecordedForTheActionLog() {
        // Glycémie en baisse rapide : V3 bloque la correction que la boucle aurait donnée.
        var falling = input(loopCorrection: 1, custom: curve(300))
        falling.glucose = stride(from: 30.0, through: 0, by: -5).map {
            GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 220 + $0 * 2)
        }
        let d = GhostEngine.decide(falling, journal: GhostJournal.inMemory())
        XCTAssertTrue(d.locks.contains(.falling))
        XCTAssertEqual(d.correctionUnits, 0)
        XCTAssertEqual(d.blockedCorrectionUnits ?? 0, 0.4, accuracy: 1e-9)
    }
}
