import XCTest
@testable import LoopV4Kit

final class MealPlannerTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// Lundi 2 novembre 2026 (jour travaillé), à hh:mm locale.
    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    /// Déjeuner habituel à 12 h 30 en semaine, 50 g, montée habituelle 60 mg/dL, historique suffisant.
    private func lunch(_ h: Int = 12, _ m: Int = 30, moment: MealMoment = .lunch,
                       insufficient: Bool = false) -> MealHabit {
        MealHabit(moment: moment, dayKind: .workday, usualStart: DateComponents(hour: h, minute: m),
                  estimatedCarbs: 50, usualRise: 60, knownMeals: insufficient ? 20 : 40,
                  insufficientHistory: insufficient)
    }

    /// Entrée à `now` : glycémie donnée par `curve` (minutes avant now → mg/dL) toutes les 5 min sur 3 h,
    /// prévision constante `predictedMin` sur 6 h, ratio 5, sensibilité 20.
    private func input(_ now: Date, predictedMin: Double = 200, meals: [MealRecord] = [],
                       activity: Bool = false, curve: (Double) -> Double) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map {
            GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: curve($0))
        }
        return input(now, glucose: past, predictedMin: predictedMin, meals: meals, activity: activity)
    }

    private func input(_ now: Date, glucose: [GlucosePoint], predictedMin: Double = 200,
                       meals: [MealRecord] = [], activity: Bool = false) -> GhostInput {
        let future = stride(from: 5.0, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: $0 == 120 ? predictedMin : max(predictedMin, 200))
        }
        return GhostInput(
            date: now, timeZone: paris, glucose: glucose, predicted: future,
            insulinOnBoard: 1, loopCorrectionUnits: 0, sensorReliable: true,
            pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: activity,
            lastAlcohol: nil, meals: meals,
            therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
            realBolusUnits: 0, predictedInsulinOnly: future)
    }

    /// Épisode du déjeuner de 12 h 30, bolus estimé 10 U.
    private func episode(given: Double, riseAt: Date? = nil) -> MealEpisode {
        MealEpisode(moment: .lunch, dayKind: .workday, expectedStart: at(12, 30), estimatedBolus: 10,
                    given: given, riseConfirmedAt: riseAt, stopped: false, insufficientHistory: false,
                    anticipated: true)
    }

    private func step(_ i: GhostInput, _ habits: [MealHabit], _ state: MealEpisode?,
                      previous: [(date: Date, units: Double)] = [], unforecast: Double = 0,
                      requireFull: Bool = true)
        -> (dose: Double, episode: MealEpisode?, alert: MealAlert?) {
        MealPlanner.step(input: i, habits: habits, state: state, previousMealDoses: previous,
                         unforecastDoses: unforecast, requireFullHistory: requireFull)
    }

    /// Glycémie à 130 jusqu'à 12 h 30 puis +2 mg/dL/min (`now` = 12 h 45 → 160).
    private func rising(_ minutesBefore: Double) -> Double {
        let sinceStart = 15 - minutesBefore
        return sinceStart <= 0 ? 130 : 130 + 2 * sinceStart
    }

    func testPreBolusAt1215() {
        let i = input(at(12, 15), predictedMin: 160) { _ in 160 }
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0), 3, accuracy: 1e-9)
        let r = step(i, [lunch()], nil)
        XCTAssertEqual(r.dose, 2, accuracy: 1e-9)
        XCTAssertNil(r.alert)
        XCTAssertEqual(r.episode?.expectedStart, at(12, 30))
        XCTAssertEqual(r.episode?.estimatedBolus ?? 0, 10, accuracy: 1e-9)
        XCTAssertEqual(r.episode?.given ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(r.episode?.stopped, false)
        // Hors de la fenêtre [12 h 15 ; 12 h 30[ : pas de pré-bolus.
        XCTAssertEqual(step(input(at(12, 10), predictedMin: 160) { _ in 160 }, [lunch()], nil).dose, 0)
        XCTAssertEqual(step(input(at(12, 30), predictedMin: 160) { _ in 160 }, [lunch()], nil).dose, 0)
        // Une seule fois par épisode : l'épisode en cours n'en redonne pas.
        let again = step(input(at(12, 20), predictedMin: 160) { _ in 160 }, [lunch()], r.episode)
        XCTAssertEqual(again.dose, 0)
    }

    // MARK: Repas sauté ou différé par l'utilisateur

    private func changed(_ i: GhostInput, _ kind: MealDayChange.Kind, minutes: Int? = nil,
                         day: String = "2026-11-02", moment: MealMoment = .lunch) -> GhostInput {
        var i = i
        i.mealChanges = [MealDayChange(day: day, moment: moment, kind: kind, minutes: minutes)]
        return i
    }

    func testSkippedMealGetsNoPreBolus() {
        let i = input(at(12, 15), predictedMin: 160) { _ in 160 }
        XCTAssertEqual(step(i, [lunch()], nil).dose, 2, accuracy: 1e-9)
        let r = step(changed(i, .skipped), [lunch()], nil)
        XCTAssertEqual(r.dose, 0)
        XCTAssertNil(r.episode)
        XCTAssertNil(r.alert)
        // Un autre jour ou un autre repas sauté ne change rien.
        XCTAssertEqual(step(changed(i, .skipped, day: "2026-11-03"), [lunch()], nil).dose, 2, accuracy: 1e-9)
        XCTAssertEqual(step(changed(i, .skipped, moment: .dinner), [lunch()], nil).dose, 2, accuracy: 1e-9)
    }

    func testSkippingStopsAnEpisodeAlreadyOpen() {
        // Pré-bolus fait à 12 h 15, repas sauté ensuite : plus aucune dose, même si la glycémie monte, et pas
        // d'alerte « pas de montée ».
        let i = changed(input(at(12, 45), predictedMin: 200, curve: rising), .skipped)
        let r = step(i, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.episode?.stopped, true)
        XCTAssertNil(r.alert)
        let late = changed(input(at(13, 0), predictedMin: 200) { _ in 160 }, .skipped)
        XCTAssertNil(step(late, [lunch()], r.episode).alert)
    }

    func testDeferredMealMovesThePreBolus() {
        // Déjeuner différé à 13 h 30 : rien à 12 h 15, pré-bolus à 13 h 15.
        let early = changed(input(at(12, 15), predictedMin: 160) { _ in 160 }, .deferred, minutes: 13 * 60 + 30)
        XCTAssertEqual(step(early, [lunch()], nil).dose, 0)
        XCTAssertNil(step(early, [lunch()], nil).episode)
        let later = changed(input(at(13, 15), predictedMin: 160) { _ in 160 }, .deferred, minutes: 13 * 60 + 30)
        let r = step(later, [lunch()], nil)
        XCTAssertEqual(r.dose, 2, accuracy: 1e-9)
        XCTAssertEqual(r.episode?.expectedStart, at(13, 30))
        // L'épisode ouvert à la nouvelle heure continue normalement.
        XCTAssertEqual(step(changed(input(at(13, 20), predictedMin: 160) { _ in 160 }, .deferred, minutes: 13 * 60 + 30),
                            [lunch()], r.episode).episode?.stopped, false)
    }

    func testDeferringAfterThePreBolusStopsTheOldEpisode() {
        let i = changed(input(at(12, 45), predictedMin: 200, curve: rising), .deferred, minutes: 13 * 60 + 30)
        let r = step(i, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.episode?.stopped, true)
        // Pas de second pré-bolus à la nouvelle heure tant que l'ancien épisode n'est pas fini.
        let later = changed(input(at(13, 15), predictedMin: 160) { _ in 160 }, .deferred, minutes: 13 * 60 + 30)
        XCTAssertEqual(step(later, [lunch()], r.episode).dose, 0)
    }

    func testDeferredWithoutValidTimeIsTreatedAsSkipped() {
        let i = changed(input(at(12, 15), predictedMin: 160) { _ in 160 }, .deferred, minutes: 5000)
        XCTAssertEqual(step(i, [lunch()], nil).dose, 0)
        XCTAssertNil(step(i, [lunch()], nil).episode)
    }

    func testPreBolusLimitedByNoMealFloor() {
        let i = input(at(12, 15), predictedMin: 110) { _ in 160 }
        XCTAssertEqual(step(i, [lunch()], nil).dose, 0.5, accuracy: 1e-9)
        XCTAssertEqual(step(input(at(12, 15), predictedMin: 160) { _ in 99 }, [lunch()], nil).dose, 0)
        // Prévision qui descend sous 100 : rien.
        XCTAssertEqual(step(input(at(12, 15), predictedMin: 95) { _ in 160 }, [lunch()], nil).dose, 0)
    }

    func testPreBolusNeedsNonFallingGlucose() {
        // −0,5 mg/dL/min : pas de verrou V3 mais glycémie en baisse → pas de pré-bolus.
        let i = input(at(12, 15), predictedMin: 160) { 160 + 0.5 * $0 }
        let r = step(i, [lunch()], nil)
        XCTAssertEqual(r.dose, 0)
        XCTAssertNil(r.episode)
    }

    func testPreBolusSkippedAfterRecentMeal() {
        let meal = MealRecord(date: at(11, 0), carbs: 40, moment: .lunch)
        let i = input(at(12, 15), predictedMin: 160, meals: [meal]) { _ in 160 }
        XCTAssertEqual(step(i, [lunch()], nil).dose, 0)
        let older = MealRecord(date: at(10, 44), carbs: 40, moment: .morningSnack)
        XCTAssertEqual(step(input(at(12, 15), predictedMin: 160, meals: [older]) { _ in 160 }, [lunch()], nil).dose, 2)
    }

    func testInsufficientHistoryNoDose() {
        let i = input(at(12, 15), predictedMin: 160) { _ in 160 }
        XCTAssertEqual(step(i, [lunch(insufficient: true)], nil).dose, 0)
    }

    func testNoRiseAlert() {
        let before = step(input(at(12, 50)) { _ in 160 }, [lunch()], episode(given: 2))
        XCTAssertEqual(before.dose, 0)
        XCTAssertNil(before.alert)
        XCTAssertEqual(before.episode?.stopped, false)

        let r = step(input(at(12, 55)) { _ in 160 }, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .noRiseAtUsualTime)
        XCTAssertEqual(r.episode?.stopped, true)
        // Épisode arrêté : plus aucune dose, même si la glycémie monte ensuite.
        let later = step(input(at(13, 0)) { self.rising($0 + 15) }, [lunch()], r.episode)
        XCTAssertEqual(later.dose, 0)
    }

    func testFractionsUpTo80Percent() {
        let i = input(at(12, 45), curve: rising)
        let first = step(i, [lunch()], episode(given: 2))
        XCTAssertEqual(first.dose, 2, accuracy: 1e-9)
        XCTAssertEqual(first.episode?.riseConfirmedAt, at(12, 45))
        XCTAssertEqual(first.episode?.given ?? 0, 4, accuracy: 1e-9)
        XCTAssertNil(first.alert)

        let nearly = step(i, [lunch()], episode(given: 7.9))
        XCTAssertLessThanOrEqual(nearly.dose, 0.1 + 1e-9)
        XCTAssertGreaterThan(nearly.dose, 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 8)).dose, 0)
    }

    func testFractionLimitedByNoMealFloor() {
        // Prévision minimum 130 → (130 − 100) / 20 = 1,5 U au plus.
        let i = input(at(12, 45), predictedMin: 130, curve: rising)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2)).dose, 1.5, accuracy: 1e-9)
    }

    func testHourlyMealCap() {
        let i = input(at(12, 45), curve: rising)
        let full: [(date: Date, units: Double)] = [(at(11, 45), 3), (at(12, 15), 3)]   // borne incluse
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), previous: full).dose, 0)
        let five: [(date: Date, units: Double)] = [(at(11, 44), 3), (at(12, 0), 2), (at(12, 15), 3)]
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), previous: five).dose, 1, accuracy: 1e-9)
        // Historique incohérent : rien.
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), previous: [(at(12, 0), .nan)]).dose, 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), previous: [(at(12, 0), -1)]).dose, 0)
    }

    func testFallingAfterDoseAlerts() {
        // Montée jusqu'à 170 à 12 h 40, puis −0,8 mg/dL/min.
        let i = input(at(12, 50)) { m in m >= 10 ? max(130, 170 - 3 * (m - 10)) : 170 - 0.8 * (10 - m) }
        let r = step(i, [lunch()], episode(given: 2, riseAt: at(12, 40)))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .falling)
        XCTAssertEqual(r.episode?.stopped, true)
    }

    func testRiseTooStrongAndStalled() {
        // Montée de 100 mg/dL (> 1,5 × 60) depuis 12 h 15.
        let strong = input(at(12, 50)) { m in m >= 35 ? 120 : 120 + 100 * (35 - m) / 35 }
        let r = step(strong, [lunch()], episode(given: 2, riseAt: at(12, 40)))
        XCTAssertEqual(r.alert, .riseTooStrong)
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.episode?.stopped, true)

        // Montée de 20 mg/dL (< 30) puis plateau sur 10 min.
        let stalled = input(at(12, 55)) { m in m >= 25 ? 130 : (m <= 10 ? 150 : 130 + 20 * (25 - m) / 15) }
        let s = step(stalled, [lunch()], episode(given: 2, riseAt: at(12, 40)))
        XCTAssertEqual(s.alert, .riseStalled)
        XCTAssertEqual(s.dose, 0)
    }

    func testSparseGlucose() {
        let points = [GlucosePoint(date: at(12, 40), mgdl: 150), GlucosePoint(date: at(12, 55), mgdl: 190)]
        let r = step(input(at(12, 55), glucose: points), [lunch()], episode(given: 2))
        XCTAssertEqual(r.episode?.riseConfirmedAt, at(12, 55))
        XCTAssertNotEqual(r.alert, .noRiseAtUsualTime)
        XCTAssertGreaterThan(r.dose, 0)
    }

    func testDetectedRiseInWindowStartsFractions() {
        // Pas de pré-bolus (glycémie trop basse à 12 h 15) : montée de 1,6 mg/dL/min à 12 h 40, sous 140.
        let i = input(at(12, 40)) { m in m >= 15 ? 110 : 110 + 1.6 * (15 - m) }
        let r = step(i, [lunch()], nil)
        XCTAssertEqual(r.episode?.riseConfirmedAt, at(12, 40))
        XCTAssertEqual(r.episode?.expectedStart, at(12, 30))
        XCTAssertNil(r.alert)
        XCTAssertEqual(r.dose, 2, accuracy: 1e-9)
    }

    func testUnusualTimeAlert() {
        // Montée de 2,5 mg/dL/min à 16 h, glycémie 180 : aucune habitude à cette heure.
        let i = input(at(16, 0)) { m in m >= 15 ? 142 : 142 + 2.5 * (15 - m) }
        let r = step(i, [lunch()], nil)
        XCTAssertEqual(r.alert, .unusualTime)
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.episode?.stopped, true)
        // Hors fenêtre et glycémie ≤ 140 : pas de montée retenue.
        let low = input(at(16, 0)) { m in m >= 15 ? 100 : 100 + 2.5 * (15 - m) }
        XCTAssertNil(step(low, [lunch()], nil).alert)
    }

    func testLocksBlock() {
        let i = input(at(12, 45), activity: true, curve: rising)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2)).dose, 0)
    }

    func testNightNoDose() {
        let snack = lunch(0, 30, moment: .eveningSnack)
        let r = step(input(at(0, 15), predictedMin: 200) { _ in 180 }, [snack], nil)
        XCTAssertEqual(r.dose, 0)
        XCTAssertNil(r.episode)
    }

    func testNoPredictionFailsClosed() {
        var i = input(at(12, 15), predictedMin: 160) { _ in 160 }
        i.predictedInsulinOnly = []
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0), 0)
        XCTAssertEqual(step(i, [lunch()], nil).dose, 0)
        var bad = input(at(12, 15), predictedMin: 160) { _ in 160 }
        bad.therapy.carbRatio = 0
        XCTAssertEqual(step(bad, [lunch()], nil).dose, 0)
    }

    // MARK: - Reprise de la revue (tâche 4, correctifs)

    /// A. L'alerte « aucune montée » part même sous verrou (une alerte n'est pas une dose).
    func testNoRiseAlertEvenUnderLock() {
        let i = input(at(12, 55), activity: true) { _ in 160 }
        XCTAssertFalse(SafetyLocks.active(for: i).isEmpty)
        let r = step(i, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .noRiseAtUsualTime)
        XCTAssertEqual(r.episode?.stopped, true)
    }

    /// A. Cycle de 12 h 55 sauté : une montée vue après l'échéance ne rouvre rien.
    func testNoRiseDeadlineSurvivesSkippedCycle() {
        let late = input(at(13, 10)) { m in m >= 15 ? 130 : 130 + 3 * (15 - m) }
        let r = step(late, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .noRiseAtUsualTime)
        XCTAssertEqual(r.episode?.stopped, true)
        XCTAssertNil(r.episode?.riseConfirmedAt)
        // Même résultat plus tard, hors fenêtre.
        let later = input(at(13, 20)) { m in m >= 15 ? 150 : 150 + 3 * (15 - m) }
        let r2 = step(later, [lunch()], episode(given: 2))
        XCTAssertEqual(r2.dose, 0)
        XCTAssertEqual(r2.alert, .noRiseAtUsualTime)
        // Montée confirmée à l'échéance exacte (12 h 55) : l'épisode continue.
        let onTime = input(at(12, 55)) { m in m >= 15 ? 130 : 130 + 3 * (15 - m) }
        let ok = step(onTime, [lunch()], episode(given: 2))
        XCTAssertNil(ok.alert)
        XCTAssertEqual(ok.episode?.riseConfirmedAt, at(12, 55))
    }

    /// B. Baisse juste après le pré-bolus, montée pas encore confirmée : alerte immédiate.
    func testFallingRightAfterPreBolusAlerts() {
        let i = input(at(12, 25)) { 160 + 0.8 * $0 }
        let r = step(i, [lunch()], episode(given: 2))
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .falling)
        XCTAssertEqual(r.episode?.stopped, true)
        // Sans dose donnée ni montée confirmée : pas d'anomalie contrôlée.
        let none = step(i, [lunch()], episode(given: 0))
        XCTAssertNil(none.alert)
        // Montée confirmée sans dose donnée : la baisse est contrôlée aussi.
        let rise = step(i, [lunch()], episode(given: 0, riseAt: at(12, 20)))
        XCTAssertEqual(rise.alert, .falling)
        XCTAssertEqual(rise.dose, 0)
    }

    /// B. Pente invérifiable (aucune mesure récente) après une dose : rien.
    func testNoSlopeAfterDoseNoDose() {
        let lone = [GlucosePoint(date: at(12, 45), mgdl: 170)]
        let r = step(input(at(12, 45), glucose: lone), [lunch()], episode(given: 2, riseAt: at(12, 40)))
        XCTAssertEqual(r.dose, 0)
    }

    /// C. Garantie cumulative : les doses non encore dans la prévision sont retranchées.
    func testNoMealGuaranteeIsCumulative() {
        let i = input(at(12, 45), predictedMin: 130, curve: rising)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0), 1.5, accuracy: 1e-9)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 2), 0)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: .nan), 0)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: -1), 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), unforecast: 1).dose, 0.5, accuracy: 1e-9)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), unforecast: 1.5).dose, 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), unforecast: .nan).dose, 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), unforecast: -1).dose, 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2), unforecast: .infinity).dose, 0)
    }

    /// C. Seule la prévision « insuline seule » compte, pas la prévision de Loop (qui intègre la montée).
    func testNoMealUsesInsulinOnlyForecast() {
        var i = input(at(12, 45), predictedMin: 300, curve: rising)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2)).dose, 2, accuracy: 1e-9)
        i.predictedInsulinOnly = i.predictedInsulinOnly.map { GlucosePoint(date: $0.date, mgdl: 95) }
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0), 0)
        XCTAssertEqual(step(i, [lunch()], episode(given: 2)).dose, 0)
    }

    /// D. Horizon complet : dernier point ≥ 4 h − 10 min, aucun trou > 15 min, tout fini.
    func testForecastHorizonMustBeComplete() {
        let base = input(at(12, 15), predictedMin: 160) { _ in 160 }
        func safe(_ keep: (GlucosePoint) -> Bool) -> Double {
            var i = base
            i.predictedInsulinOnly = base.predictedInsulinOnly.filter(keep)
            return MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0)
        }
        let now = at(12, 15)
        func minutes(_ p: GlucosePoint) -> Double { p.date.timeIntervalSince(now) / 60 }
        XCTAssertEqual(safe { _ in true }, 3, accuracy: 1e-9)
        // Prévision coupée à 3 h.
        XCTAssertEqual(safe { minutes($0) <= 180 }, 0)
        // Dernier point à 4 h − 10 min : accepté ; 4 h − 15 min : refusé.
        XCTAssertEqual(safe { minutes($0) <= 230 }, 3, accuracy: 1e-9)
        XCTAssertEqual(safe { minutes($0) <= 225 }, 0)
        // Trou de 20 min au milieu : refusé ; de 15 min : accepté.
        XCTAssertEqual(safe { !(minutes($0) > 60 && minutes($0) < 80) }, 0)
        XCTAssertEqual(safe { !(minutes($0) > 60 && minutes($0) < 75) }, 3, accuracy: 1e-9)
        // Premier point à 20 min de « maintenant » : refusé ; à 15 min : accepté.
        XCTAssertEqual(safe { minutes($0) >= 20 }, 0)
        XCTAssertEqual(safe { minutes($0) >= 15 }, 3, accuracy: 1e-9)
        // Valeur non finie : refusé.
        var bad = base
        bad.predictedInsulinOnly[10] = GlucosePoint(date: bad.predictedInsulinOnly[10].date, mgdl: .nan)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: bad, pendingUnits: 0), 0)
        var inf = base
        inf.predictedInsulinOnly[10] = GlucosePoint(date: inf.predictedInsulinOnly[10].date, mgdl: .infinity)
        XCTAssertEqual(MealPlanner.noMealSafeUnits(input: inf, pendingUnits: 0), 0)
        // Un seul point au début : horizon incomplet.
        XCTAssertEqual(safe { minutes($0) <= 5 }, 0)
    }

    /// E. Le plafond de 30 % du bolus estimé est celui qui lie : 20 g, ratio 5 → 4 U, 30 % = 1,2 U.
    func testPreBolusThirtyPercentCap() {
        var habit = lunch()
        habit.estimatedCarbs = 20
        let i = input(at(12, 15), predictedMin: 300) { _ in 160 }
        XCTAssertGreaterThanOrEqual(MealPlanner.noMealSafeUnits(input: i, pendingUnits: 0), 3)
        let r = step(i, [habit], nil)
        XCTAssertEqual(r.dose, 1.2, accuracy: 1e-9)
        XCTAssertEqual(r.episode?.given ?? 0, 1.2, accuracy: 1e-9)
        // Ensuite, le total plafonné à 80 % (3,2 U) reste distinct du plafond de 30 %.
        let more = step(input(at(12, 45), predictedMin: 300, curve: rising), [habit], r.episode)
        XCTAssertEqual(more.dose, 2, accuracy: 1e-9)
    }

    /// F. `requireFullHistory` : moins de 30 repas connus → aucune dose si vrai, calcul normal si faux.
    func testRequireFullHistory() {
        let habit = lunch(insufficient: true)
        let pre = input(at(12, 15), predictedMin: 160) { _ in 160 }
        XCTAssertEqual(step(pre, [habit], nil, requireFull: true).dose, 0)
        XCTAssertNil(step(pre, [habit], nil, requireFull: true).episode)
        let open = step(pre, [habit], nil, requireFull: false)
        XCTAssertEqual(open.dose, 2, accuracy: 1e-9)
        XCTAssertEqual(open.episode?.insufficientHistory, true)
        // Historique complet : même résultat avec les deux valeurs, drapeau à faux.
        let full = step(pre, [lunch()], nil, requireFull: true)
        XCTAssertEqual(full.dose, 2, accuracy: 1e-9)
        XCTAssertEqual(full.episode?.insufficientHistory, false)
        XCTAssertEqual(step(pre, [lunch()], nil, requireFull: false).dose, 2, accuracy: 1e-9)
        // Fractions pendant un épisode.
        let rise = input(at(12, 45), curve: rising)
        XCTAssertEqual(step(rise, [habit], open.episode, requireFull: true).dose, 0)
        XCTAssertEqual(step(rise, [habit], open.episode, requireFull: false).dose, 2, accuracy: 1e-9)
    }
}
