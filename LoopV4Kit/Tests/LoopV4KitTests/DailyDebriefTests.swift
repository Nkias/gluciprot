import XCTest
@testable import LoopV4Kit

final class DailyDebriefTests: XCTestCase {
    override func setUp() {
        super.setUp()
        DailyDebrief.setFirstName("Camille")
    }

    override func tearDown() {
        DailyDebrief.setFirstName("")
        super.tearDown()
    }

    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    private func decision(_ date: Date, glucose: Double, meal: Double = 0, detected: DetectedMeal? = nil,
                          entered: [MealRecord] = [], alert: MealAlert? = nil, reason: String = "rien") -> GhostDecision {
        GhostDecision(date: date, correctionUnits: 0, mealUnits: meal, locks: [], detectedMeal: detected,
                      reason: reason, realBolusUnits: 0, glucose: glucose, insulinOnBoard: 1, alert: alert,
                      enteredMeals: entered)
    }

    private var forecast: MealForecast {
        MealForecast(createdAt: at(12, 15), moment: .lunch, expectedStart: at(12, 30), estimatedCarbs: 50,
                     plannedDoses: [PlannedDose(date: at(12, 15), units: 1.5)],
                     expectedGlucose: [ExpectedGlucose(minutes: 60, mgdl: 180)], anticipated: true, algorithmVersion: 1)
    }

    /// Journal du lundi 2 novembre : glycémie toutes les heures, un déjeuner saisi (identifiant Gluciprote)
    /// repéré à 12 h 15, une fausse détection à 17 h, un pic à 245.
    private func journal() -> GhostJournal {
        let j = GhostJournal.inMemory()
        let lunch = MealRecord(date: at(12, 30), carbs: 65, moment: .lunch, id: "8F3A2C1E-UUID-GLUCIPROTE")
        let values: [Double] = [110, 105, 100, 95, 92, 90, 100, 120, 140, 150, 140, 130, 150, 245, 190, 160,
                                150, 200, 160, 140, 130, 120, 110, 60]
        for (h, g) in values.enumerated() {
            var detected: DetectedMeal?
            if h == 17 { detected = DetectedMeal(start: at(17, 0), estimatedCarbs: 20, insufficientHistory: false, knownMeals: 40) }
            j.append(decision(at(h, 0), glucose: g, entered: h >= 13 && h <= 18 ? [lunch] : [],
                              reason: h == 13 ? "Repas : 2 U" : "rien"))
            if h == 12 {
                var d = decision(at(12, 15), glucose: 150, meal: 1.5,
                                 detected: DetectedMeal(start: at(12, 15), estimatedCarbs: 50, insufficientHistory: false,
                                                        knownMeals: 40),
                                 reason: "Repas : 1,5 U")
                d.mealForecast = forecast
                j.append(d)
            }
            if let detected { j.append(decision(at(17, 5), glucose: 200, detected: detected, entered: [lunch], alert: .unusualTime)) }
        }
        return j
    }

    private func review() -> MealReviewResult {
        MealReview.review(forecast: forecast,
                          actual: [GlucosePoint(date: at(13, 0), mgdl: 245), GlucosePoint(date: at(12, 30), mgdl: 150)],
                          enteredMeal: MealRecord(date: at(12, 30), carbs: 65, moment: .lunch),
                          realDoses: [], ghostDoses: [(at(12, 15), 1.5)])
    }

    func testLocalStats() {
        let stats = DailyDebrief.local(day: at(20, 0), journal: journal(), reviews: [review()], timeZone: paris)
        XCTAssertEqual(stats.today.loops, 26)
        XCTAssertEqual(stats.today.mealsEntered, 1)
        XCTAssertEqual(stats.today.mealsDetected, 1)
        XCTAssertEqual(stats.today.missedMeals, 0)
        XCTAssertEqual(stats.today.falseDetections, 1)
        XCTAssertEqual(stats.today.lows, 1)
        XCTAssertEqual(stats.today.peak ?? 0, 245)
        XCTAssertEqual(stats.today.alerts, 1)
        XCTAssertEqual(stats.today.ghostUnits, 1.5, accuracy: 1e-9)
        // 26 glycémies : 1 sous 70 (60), 4 au-dessus de 180 (245, 190, 200 ×2) → 21 dans la cible.
        XCTAssertEqual(stats.today.timeInRange ?? 0, 21.0 / 26, accuracy: 1e-9)
        XCTAssertEqual(stats.today.meanAbsPeakError ?? 0, 65, accuracy: 1e-9)
        XCTAssertEqual(stats.today.meanAbsCarbError ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(stats.week.loops, 26)
        XCTAssertEqual(stats.decisions.count, 26)
        XCTAssertEqual(stats.decisions.first?.reason, "rien")
    }

    func testClaudeRequestIsCompleteAndAnonymous() {
        let stats = DailyDebrief.local(day: at(20, 0), journal: journal(), reviews: [review()], timeZone: paris)
        let previous = AlgorithmSettings.default
        let current = AlgorithmSettings(version: 2, preBolusShare: 0.35)
        let request = DailyDebrief.claudeRequest(stats: stats, reviews: [review()], settings: current,
                                                 history: [previous, current])
        // Prénom seulement : aucun identifiant de repas, d'app, d'équipe ni d'adresse.
        XCTAssertTrue(request.user.contains("Camille"))
        for forbidden in ["8F3A2C1E", "UUID", "ABCDE12345", "group.com", "@", "Yang", "file://"] {
            XCTAssertFalse(request.user.contains(forbidden), forbidden)
            XCTAssertFalse(request.system.contains(forbidden), forbidden)
        }
        // Rapport complet.
        XCTAssertTrue(request.user.contains("Temps dans la cible"), request.user)
        XCTAssertTrue(request.user.contains("7 derniers jours"))
        XCTAssertTrue(request.user.contains("pic à 245 au lieu de 180 prévus"))
        XCTAssertTrue(request.user.contains("Repas : 1,5 U"), "décisions et raisons")
        XCTAssertTrue(request.user.contains("preBolusShare"))
        XCTAssertTrue(request.user.contains("0,1 – 0,4"), "bornes")
        XCTAssertTrue(request.user.contains("version 2"))
        // Consigne : texte puis un seul bloc JSON, sécurités gelées.
        XCTAssertTrue(request.system.contains("```json"))
        XCTAssertTrue(request.system.contains(#"{"changes":"#))
        XCTAssertTrue(request.system.contains("gelé"))
        for name in AlgorithmSettings.parameterNames { XCTAssertTrue(request.system.contains(name), name) }
    }

    func testParseExtractsTextAndChanges() {
        let response = """
        Ce qui va : la nuit est stable.
        Ce qui ne va pas : pic à 245 le midi.

        ```json
        {"changes":[{"parameter":"preBolusShare","from":0.3,"to":0.35,"reason":"pic trop haut le midi"}]}
        ```
        """
        let parsed = DailyDebrief.parse(response)
        XCTAssertEqual(parsed.changes, [SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.35,
                                                      reason: "pic trop haut le midi")])
        XCTAssertTrue(parsed.text.hasPrefix("Ce qui va"))
        XCTAssertFalse(parsed.text.contains("```"))
        XCTAssertFalse(parsed.text.contains("changes"))
    }

    func testParseIgnoresInvalidJSON() {
        let broken = "Débrief.\n```json\n{\"changes\":[{\"parameter\":\"preBolusShare\",\"from\":0.3,}\n```"
        XCTAssertEqual(DailyDebrief.parse(broken).changes, [])
        XCTAssertEqual(DailyDebrief.parse(broken).text, "Débrief.")
        XCTAssertEqual(DailyDebrief.parse("Juste du texte.").changes, [])
        XCTAssertEqual(DailyDebrief.parse("Juste du texte.").text, "Juste du texte.")
        XCTAssertEqual(DailyDebrief.parse("").changes, [])
    }

    // MARK: - Rejeu sur 14 jours

    private var lunchHistory: [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).map {
            MealRecord(date: cal.date(byAdding: .day, value: -$0, to: at(12, 30))!, carbs: 50, moment: .lunch)
        }
    }

    private func input(_ now: Date, glucose: Double, sensitivity: Double = 50) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: glucose) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: glucose) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: lunchHistory,
                          therapy: TherapyValues(sensitivity: sensitivity, carbRatio: 5, target: 100,
                                                 suspendThreshold: 70, maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    /// Pré-bolus du déjeuner à 12 h 15 (glycémie 200), puis glycémie `later` de 13 h 30 à 15 h 30.
    private func inputs(later: Double) -> [GhostInput] {
        stride(from: 0.0, through: 195, by: 15).map { minutes in
            let date = at(12, 15).addingTimeInterval(minutes * 60)
            return input(date, glucose: minutes < 75 ? 200 : later)
        }
    }

    func testReplayRefusesChangePushingPastLowBelow70() {
        // 0,4 au lieu de 0,3 : 2 U au lieu de 1,5 U ; +0,5 U × 50 mg/dL/U ≈ −20 mg/dL à 3 h → 85 devient ~65.
        let change = SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.4, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 85))
        XCTAssertFalse(verdict.accepted)
        XCTAssertLessThan(verdict.minimumSimulated ?? 999, 70)
        XCTAssertTrue(verdict.reason.contains("hypo"), verdict.reason)
        XCTAssertEqual(verdict.extraGhostUnits, 0.5, accuracy: 1e-9)
        XCTAssertEqual(verdict.changedLoops, 1, "seul le pré-bolus de 12 h 15 change")
    }

    func testReplayAcceptsChangeNotWorseningRealLow() {
        // Hypo réelle à 55 ; 0,2 au lieu de 0,3 = moins d'insuline : la glycémie simulée reste sous 70 par
        // endroits mais remonte, hypo non aggravée → acceptée.
        let change = SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.2, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 55))
        XCTAssertTrue(verdict.accepted, verdict.reason)
        XCTAssertGreaterThan(verdict.minimumSimulated ?? 0, 55)
        XCTAssertLessThan(verdict.minimumSimulated ?? 999, 70, "le cas « sous 70 mais pas aggravé » est bien couvert")
    }

    func testReplayRefusesChangeWorseningRealLow() {
        // Hypo réelle à 65 ; 0,4 au lieu de 0,3 = plus d'insuline : 65 descend encore → refusée.
        let change = SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.4, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 65))
        XCTAssertFalse(verdict.accepted)
        XCTAssertLessThan(verdict.minimumSimulated ?? 999, 65)
        XCTAssertTrue(verdict.reason.contains("hypo"), verdict.reason)
    }

    func testReplayNotesSkippedDays() {
        let change = SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 120), skippedDays: ["2026-10-30"])
        XCTAssertTrue(verdict.accepted)
        XCTAssertEqual(verdict.skippedDays, ["2026-10-30"])
        XCTAssertEqual(verdict.changedLoops, 0, "glycémie plate : la pente hors fenêtre ne change aucune dose")
        XCTAssertTrue(verdict.reason.contains("2026-10-30"), verdict.reason)
    }

    func testReplayAcceptsHarmlessChange() {
        // Aucune montée dans ces données : le seuil de montée ne change aucune décision.
        let change = SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 85))
        XCTAssertTrue(verdict.accepted, verdict.reason)
        XCTAssertEqual(verdict.candidateTimeInRange ?? 0, verdict.currentTimeInRange ?? 1, accuracy: 1e-9)
        XCTAssertEqual(verdict.settings.version, 2)
        XCTAssertEqual(verdict.settings.riseSlope, 2.5)
    }

    func testReplayRefusesTimeInRangeDecrease() {
        // 0,1 au lieu de 0,3 : 1 U de moins → ~+40 mg/dL à 3 h : 170 sort de la cible.
        let change = SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.1, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: inputs(later: 170))
        XCTAssertFalse(verdict.accepted)
        XCTAssertLessThan(verdict.candidateTimeInRange ?? 1, verdict.currentTimeInRange ?? 0)
        XCTAssertTrue(verdict.reason.contains("cible"), verdict.reason)
    }

    func testReplayRefusesInvalidChangesAndMissingData() {
        let safety = SettingChange(parameter: "noMealFloor", from: 100, to: 80, reason: "test")
        XCTAssertFalse(DailyDebrief.replay(changes: [safety], settings: .default, days: 14,
                                           journalInputs: inputs(later: 120)).accepted)
        let fine = SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "test")
        XCTAssertFalse(DailyDebrief.replay(changes: [fine], settings: .default, days: 14, journalInputs: []).accepted)
    }

    func testReplayOnlyUsesLastFourteenDays() {
        // Une vieille journée qui aurait été refusée (85 → hypo) : hors des 14 jours, ignorée.
        let old = inputs(later: 85).map { i -> GhostInput in
            var copy = input(i.date.addingTimeInterval(-20 * 86400), glucose: i.glucose.last!.mgdl)
            copy.meals = []
            return copy
        }
        let change = SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.4, reason: "test")
        let verdict = DailyDebrief.replay(changes: [change], settings: .default, days: 14,
                                          journalInputs: old + inputs(later: 150))
        XCTAssertTrue(verdict.accepted, verdict.reason)
        XCTAssertEqual(verdict.loops, inputs(later: 150).count)
    }

    func testSansPrenomLeRapportDitLaPersonne() {
        DailyDebrief.setFirstName("")
        XCTAssertEqual(DailyDebrief.firstName, "la personne")
        DailyDebrief.setFirstName("  Camille ")
        XCTAssertEqual(DailyDebrief.firstName, "Camille")
    }
}
