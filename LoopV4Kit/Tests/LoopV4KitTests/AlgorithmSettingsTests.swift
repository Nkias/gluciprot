import XCTest
@testable import LoopV4Kit

final class AlgorithmSettingsTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    func testDefaultsMatchSpec() {
        let s = AlgorithmSettings.default
        XCTAssertEqual(s.version, 1)
        XCTAssertEqual(s.riseSlope, 2.0)
        XCTAssertEqual(s.riseSlopeInWindow, 1.5)
        XCTAssertEqual(s.preBolusLead, 15)
        XCTAssertEqual(s.preBolusShare, 0.3)
        XCTAssertEqual(s.totalShare, 0.8)
        XCTAssertEqual(s.carbPercentile, 0.25)
        XCTAssertEqual(s.value(of: "usualStartOffset.lunch"), 0)
    }

    func testApplyingRejectsUnknownSafetyAndOutOfBounds() {
        let changes = [
            SettingChange(parameter: "noMealFloor", from: 100, to: 80, reason: "sécurité"),
            SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.6, reason: "hors bornes"),
            SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.35, reason: "pic trop haut le midi")
        ]
        let (result, rejected) = AlgorithmSettings.applying(changes, to: .default)
        XCTAssertEqual(rejected.count, 2)
        XCTAssertEqual(rejected.map(\.parameter), ["noMealFloor", "preBolusShare"])
        XCTAssertEqual(result.preBolusShare, 0.35, accuracy: 1e-12)
        XCTAssertEqual(result.version, 2)
    }

    func testApplyingRejectsEverySafetyName() {
        let safety = ["maxPerDose", "maxPerHour", "validationLimit", "noMealFloor", "lowGlucoseLimit",
                      "highIOBLimit", "night", "nightStart", "maxTotalShare", "minKnownMeals", "sensitivity",
                      "carbRatio", "fraction", "maxPerLoop"]
        let changes = safety.map { SettingChange(parameter: $0, from: 0, to: 1, reason: "") }
        let (result, rejected) = AlgorithmSettings.applying(changes, to: .default)
        XCTAssertEqual(rejected.count, safety.count)
        XCTAssertEqual(result, .default)
        for name in safety { XCTAssertNil(AlgorithmSettings.bounds[name], name) }
    }

    func testApplyingRejectsNonFiniteAndWrongFrom() {
        let changes = [
            SettingChange(parameter: "riseSlope", from: 2, to: .nan, reason: ""),
            SettingChange(parameter: "riseSlope", from: 2, to: .infinity, reason: ""),
            SettingChange(parameter: "riseSlope", from: 1.8, to: 2.5, reason: "ancienne valeur fausse"),
            SettingChange(parameter: "totalShare", from: 0.8, to: 0.81, reason: "au-delà de 80 %"),
            SettingChange(parameter: "usualStartOffset.lunch", from: 0, to: 61, reason: "")
        ]
        let (result, rejected) = AlgorithmSettings.applying(changes, to: .default)
        XCTAssertEqual(rejected.count, changes.count)
        XCTAssertEqual(result.version, 1, "rien d'accepté : même version")
    }

    func testApplyingAcceptsUsualStartOffsetAndDecodesOldFile() throws {
        let change = SettingChange(parameter: "usualStartOffset.dinner", from: 0, to: -30, reason: "dîner plus tôt")
        let (result, rejected) = AlgorithmSettings.applying([change], to: .default)
        XCTAssertTrue(rejected.isEmpty)
        XCTAssertEqual(result.value(of: "usualStartOffset.dinner"), -30)
        let data = try JSONEncoder().encode(result)
        XCTAssertEqual(try JSONDecoder().decode(AlgorithmSettings.self, from: data), result)
        // Fichier ancien ou partiel : valeurs par défaut.
        let partial = try JSONDecoder().decode(AlgorithmSettings.self, from: Data(#"{"version":3}"#.utf8))
        XCTAssertEqual(partial.version, 3)
        XCTAssertEqual(partial.preBolusShare, 0.3)
        // Valeur hors bornes dans le fichier : ramenée au défaut.
        let wrong = try JSONDecoder().decode(AlgorithmSettings.self,
                                             from: Data(#"{"version":3,"preBolusShare":0.9}"#.utf8))
        XCTAssertEqual(wrong.preBolusShare, 0.3)
    }

    // MARK: - Effet réel des réglages

    private var lunchHistory: [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).map {
            MealRecord(date: cal.date(byAdding: .day, value: -$0, to: at(12, 30))!, carbs: 50, moment: .lunch)
        }
    }

    private func input(_ now: Date) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 200) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 200) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: lunchHistory,
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    func testSettingsChangeEngineDecision() {
        let journal = GhostJournal.inMemory()
        // Défaut : pré-bolus 30 % de 5 U = 1,5 U à 12 h 15.
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15)), journal: journal).mealUnits, 1.5, accuracy: 1e-9)
        let s = AlgorithmSettings(version: 2, preBolusShare: 0.2)
        let d = GhostEngine.decide(input(at(12, 15)), journal: journal, settings: s)
        XCTAssertEqual(d.mealUnits, 1.0, accuracy: 1e-9)
        XCTAssertEqual(d.algorithmVersion, "v4-2.2")
        // Avance de 5 min : à 12 h 15, pas encore de pré-bolus.
        let late = AlgorithmSettings(version: 2, preBolusLead: 5, preBolusShare: 0.2)
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15)), journal: journal, settings: late).mealUnits, 0)
        // Heure habituelle avancée de 15 min : pré-bolus dès 12 h.
        let early = AlgorithmSettings(usualStartOffsets: ["lunch": -15])
        XCTAssertEqual(GhostEngine.decide(input(at(12, 0)), journal: journal, settings: early).mealUnits,
                       1.5, accuracy: 1e-9)
        XCTAssertEqual(GhostEngine.decide(input(at(12, 0)), journal: journal).mealUnits, 0)
    }

    func testCarbPercentileChangesEstimate() {
        let now = at(9, 0)
        let meals = (1...40).map {
            MealRecord(date: now.addingTimeInterval(-Double($0) * 86400 + 3600 * 3), carbs: Double($0 % 10) * 10 + 10,
                       moment: .lunch)
        }
        let low = MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: paris, settings: .default)
        let mid = MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: paris,
                                    settings: AlgorithmSettings(carbPercentile: 0.5))
        XCTAssertLessThan(low[0].estimatedCarbs, mid[0].estimatedCarbs)
    }

    func testInitClampsEveryValueIntoBounds() {
        let s = AlgorithmSettings(version: 7, riseSlope: 0, riseSlopeInWindow: -3, preBolusLead: 600,
                                  preBolusShare: .nan, totalShare: 5, carbPercentile: -.infinity,
                                  usualStartOffsets: ["lunch": 600, "dinner": .nan, "noMealFloor": 10])
        XCTAssertEqual(s.version, 7)
        XCTAssertEqual(s.riseSlope, 1.0)
        XCTAssertEqual(s.riseSlopeInWindow, 1.0)
        XCTAssertEqual(s.preBolusLead, 30)
        XCTAssertEqual(s.preBolusShare, 0.3, "non fini → défaut")
        XCTAssertEqual(s.totalShare, 0.8)
        XCTAssertEqual(s.carbPercentile, 0.25)
        XCTAssertEqual(s.usualStartOffsets, ["lunch": 60])
        for name in AlgorithmSettings.parameterNames {
            XCTAssertTrue(AlgorithmSettings.bounds[name]!.contains(s.value(of: name)!), name)
        }
    }

    func testOutOfBoundsValuesCannotReachPlanner() {
        let journal = GhostJournal.inMemory()
        // Pré-bolus 10 h avant : ramené à 30 min, donc rien à 9 h pour un déjeuner à 12 h 30.
        let farLead = AlgorithmSettings(preBolusLead: 600)
        XCTAssertEqual(GhostEngine.decide(input(at(9, 0)), journal: journal, settings: farLead).mealUnits, 0)
        XCTAssertNil(GhostEngine.decide(input(at(9, 0)), journal: journal, settings: farLead).episode)
        XCTAssertEqual(GhostEngine.decide(input(at(12, 0)), journal: journal, settings: farLead).mealUnits,
                       1.5, accuracy: 1e-9, "à 12 h 00, 30 min avant : pré-bolus")
        // Pente de montée 0 : ramenée à 1 ; une glycémie plate à 200 hors des heures habituelles n'est pas un repas.
        let flat = AlgorithmSettings(riseSlope: 0, riseSlopeInWindow: 0)
        let d = GhostEngine.decide(input(at(16, 0)), journal: journal, settings: flat)
        XCTAssertNil(d.episode)
        XCTAssertNil(d.alert)
    }

    // MARK: - Courbe d'action de l'insuline

    func testInsulinCurve() {
        let curve = InsulinCurve(durationMinutes: 240, peakMinutes: 75, delayMinutes: 10)
        XCTAssertEqual(curve.cumulativeEffect(minutes: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(curve.cumulativeEffect(minutes: 10), 0, accuracy: 1e-9)   // délai de Loop
        XCTAssertEqual(curve.cumulativeEffect(minutes: -10), 0)
        XCTAssertEqual(curve.cumulativeEffect(minutes: 250), 1, accuracy: 1e-6)
        XCTAssertEqual(curve.cumulativeEffect(minutes: 500), 1)
        XCTAssertEqual(curve.cumulativeEffect(minutes: 190), 0.92, accuracy: 0.02)
        // Croissante, plus rapide autour du pic (75 min).
        let early = curve.cumulativeEffect(minutes: 95) - curve.cumulativeEffect(minutes: 75)
        let late = curve.cumulativeEffect(minutes: 230) - curve.cumulativeEffect(minutes: 210)
        XCTAssertGreaterThan(early, late)
        // Courbe incohérente : la dose est comptée entière (aucun effet produit).
        XCTAssertEqual(InsulinCurve(durationMinutes: 100, peakMinutes: 75, delayMinutes: 0).cumulativeEffect(minutes: 60), 0)
    }

    /// Chaque dose garde la courbe de sa date : une dose d'avant le passage à 7 h finit en 4 h.
    func testEmptyCurveHistoryIsRejectedWhenDecoding() throws {
        XCTAssertThrowsError(try JSONDecoder().decode(InsulinCurveHistory.self, from: Data(#"{"entries":[]}"#.utf8)))
        let encoded = try JSONEncoder().encode(InsulinCurveHistory.recordedBeforeV42)
        XCTAssertEqual(try JSONDecoder().decode(InsulinCurveHistory.self, from: encoded), .recordedBeforeV42)
    }

    func testCurveHistoryIsDated() {
        let change = Date(timeIntervalSinceReferenceDate: 815_000_000)
        let history = InsulinCurveHistory(entries: [
            .init(date: .distantPast, curve: InsulinCurve(durationMinutes: 240, peakMinutes: 75, delayMinutes: 10)),
            .init(date: change, curve: InsulinCurve(durationMinutes: 420, peakMinutes: 75, delayMinutes: 10)),
        ])!
        XCTAssertEqual(history.curve(at: change.addingTimeInterval(-1)).durationMinutes, 240)
        XCTAssertEqual(history.curve(at: change).durationMinutes, 420)
        XCTAssertEqual(history.longestMinutes, 430)
        XCTAssertNil(InsulinCurveHistory(entries: []))
        // Entrées d'avant la v4-2 : 6 h jusqu'au 03/11/2026 21:34, 4 h ensuite.
        XCTAssertEqual(InsulinCurveHistory.recordedBeforeV42.curve(at: Date(timeIntervalSinceReferenceDate: 815_256_802)).durationMinutes, 360)
        XCTAssertEqual(InsulinCurveHistory.recordedBeforeV42.curve(at: Date(timeIntervalSinceReferenceDate: 815_500_000)).durationMinutes, 240)
    }
}
