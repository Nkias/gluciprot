import XCTest
@testable import LoopV4Kit

/// Fantôme seul face au réel (`EngineMode.ghost`) contre semi-fermé / fermé (`.live`), petit-déjeuner manuel le
/// week-end et en vacances, nettoyage des petits-déjeuners pour les habitudes.
final class GhostModeTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// Lundi 2 novembre 2026 par défaut (samedi 31 octobre = `day: 31, month: 10`, dimanche = `day: 1`).
    private func at(_ h: Int, _ m: Int, day: Int = 2, month: Int = 11) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
    }

    /// 40 déjeuners à 12 h 30 et 40 petits-déjeuners à 8 h 00 (50 g), les jours précédents.
    private func history(before date: Date) -> [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).flatMap { d -> [MealRecord] in
            let day = cal.date(byAdding: .day, value: -d, to: date)!
            return [MealRecord(date: cal.date(bySettingHour: 12, minute: 30, second: 0, of: day)!, carbs: 50,
                               moment: .lunch, id: "l\(d)"),
                    MealRecord(date: cal.date(bySettingHour: 8, minute: 0, second: 0, of: day)!, carbs: 50,
                               moment: .breakfast, id: "b\(d)")]
        }
    }

    private func input(_ now: Date, iob: Double = 1, extraMeals: [MealRecord] = [],
                       vacations: [VacationPeriod]? = nil) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 200) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 200) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: iob,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil,
                          meals: history(before: now) + extraMeals,
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future, vacations: vacations)
    }

    // MARK: Insuline active

    func testLiveUsesRealInsulinOnBoardGhostOnlyItsOwnDoses() {
        // Bolus réel d'André : 10 U actives. Le semi-fermé / fermé voit V4 et ne donne rien.
        let live = GhostEngine.decide(input(at(12, 15), iob: 10), journal: .inMemory(), mode: .live)
        XCTAssertTrue(live.locks.contains(.highIOB))
        XCTAssertEqual(live.mealUnits, 0)
        // Le fantôme, seul, n'a rien donné : pas de V4, pré-bolus.
        let ghost = GhostEngine.decide(input(at(12, 15), iob: 10), journal: .inMemory(), mode: .ghost)
        XCTAssertFalse(ghost.locks.contains(.highIOB))
        XCTAssertEqual(ghost.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertEqual(ghost.insulinOnBoard, 0, accuracy: 1e-9)
    }

    func testGhostInsulinOnBoardCountsOnlyGhostDoses() {
        let journal = GhostJournal.inMemory()
        for i in 0..<5 {
            journal.append(GhostDecision(date: at(10, 0).addingTimeInterval(Double(i) * 300), correctionUnits: 0,
                                         mealUnits: 2, locks: [], detectedMeal: nil, reason: "", realBolusUnits: 0,
                                         glucose: 200, insulinOnBoard: 0))
        }
        let ghost = GhostEngine.decide(input(at(10, 30), iob: 0), journal: journal, mode: .ghost)
        XCTAssertGreaterThan(ghost.insulinOnBoard, 8, "10 U du fantôme données il y a moins de 30 min")
        XCTAssertTrue(ghost.locks.contains(.highIOB))
    }

    // MARK: Repas saisis

    func testEnteredMealStopsLiveNotGhost() {
        let entered = MealRecord(date: at(12, 0), carbs: 60, moment: .lunch, id: "saisi")
        let live = GhostEngine.decide(input(at(12, 15), extraMeals: [entered]), journal: .inMemory(), mode: .live)
        XCTAssertEqual(live.mealUnits, 0, "semi-fermé / fermé : la saisie prend le relais")
        let ghost = GhostEngine.decide(input(at(12, 15), extraMeals: [entered]), journal: .inMemory(), mode: .ghost)
        XCTAssertGreaterThan(ghost.mealUnits, 0, "le fantôme ignore la saisie (elle compte seulement dans les habitudes)")
        XCTAssertEqual(ghost.enteredMeals.map(\.id), ["saisi"], "gardée pour la comparaison")
    }

    func testFutureEnteredMealIgnoredByLive() {
        let later = MealRecord(date: at(12, 45), carbs: 60, moment: .lunch, id: "plus-tard")
        let live = GhostEngine.decide(input(at(12, 15), extraMeals: [later]), journal: .inMemory(), mode: .live)
        XCTAssertEqual(live.mealUnits, 1.5, accuracy: 1e-9, "un repas daté du futur n'annule pas le pré-bolus")
    }

    // MARK: Petit-déjeuner manuel

    func testBreakfastAutomaticOnWeekday() {
        let d = GhostEngine.decide(input(at(7, 50)), journal: .inMemory(), mode: .ghost)
        XCTAssertGreaterThan(d.mealUnits, 0)
    }

    func testBreakfastManualOnSaturdayAndSunday() {
        for (day, month) in [(31, 10), (1, 11)] {
            let journal = GhostJournal.inMemory()
            for live in [EngineMode.ghost, .live] {
                let d = GhostEngine.decide(input(at(7, 50, day: day, month: month)), journal: journal, mode: live)
                XCTAssertEqual(d.mealUnits, 0)
                XCTAssertNil(d.episode)
                XCTAssertTrue(d.reason.contains("petit-déjeuner manuel le week-end"), d.reason)
            }
            // Même une montée dans la fenêtre : aucune dose, aucune alerte.
            var rising = input(at(8, 10, day: day, month: month))
            rising.glucose = stride(from: 180.0, through: 0, by: -5).map {
                GlucosePoint(date: rising.date.addingTimeInterval(-$0 * 60), mgdl: 200 - $0 / 5 * 2)
            }
            let d = GhostEngine.decide(rising, journal: journal, mode: .ghost)
            XCTAssertEqual(d.mealUnits, 0)
            XCTAssertNil(d.alert)
        }
    }

    func testLunchOnSundayStillAutomatic() {
        let d = GhostEngine.decide(input(at(12, 15, day: 1)), journal: .inMemory(), mode: .ghost)
        XCTAssertEqual(d.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertFalse(d.reason.contains("manuel"))
    }

    func testBreakfastManualDuringVacation() {
        let vacation = VacationPeriod(start: "2026-11-02", end: "2026-11-06")
        let d = GhostEngine.decide(input(at(7, 50), vacations: [vacation]), journal: .inMemory(), mode: .live)
        XCTAssertEqual(d.mealUnits, 0)
        XCTAssertTrue(d.reason.contains("vacances : petit-déjeuner manuel"), d.reason)
        // Le lendemain des vacances : automatique.
        let after = GhostEngine.decide(input(at(7, 50, day: 9), vacations: [vacation]), journal: .inMemory(), mode: .live)
        XCTAssertGreaterThan(after.mealUnits, 0)
        // Déjeuner pendant les vacances : automatique.
        let lunch = GhostEngine.decide(input(at(12, 15), vacations: [vacation]), journal: .inMemory(), mode: .live)
        XCTAssertEqual(lunch.mealUnits, 1.5, accuracy: 1e-9)
    }

    func testManualBreakfastReason() {
        XCTAssertEqual(MealPlanner.manualBreakfastReason(at(8, 0, day: 31, month: 10), timeZone: paris, vacations: []),
                       "petit-déjeuner manuel le week-end")
        XCTAssertNil(MealPlanner.manualBreakfastReason(at(8, 0), timeZone: paris, vacations: []))
        // Jour férié en semaine (11 novembre, mercredi) : pas concerné (samedi et dimanche seulement).
        XCTAssertNil(MealPlanner.manualBreakfastReason(at(8, 0, day: 11), timeZone: paris, vacations: []))
        XCTAssertEqual(MealPlanner.manualBreakfastReason(at(8, 0, day: 4), timeZone: paris,
                                                         vacations: [VacationPeriod(start: "2026-11-04", end: "2026-11-04")]),
                       "vacances : petit-déjeuner manuel")
    }

    // MARK: Habitudes du petit-déjeuner

    func testBreakfastHabitsIgnoreMislabelledAndMergeDuplicates() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let meals = [
            MealRecord(date: at(8, 8, day: 26, month: 10), carbs: 20, moment: .breakfast),
            MealRecord(date: at(8, 28, day: 26, month: 10), carbs: 10, moment: .breakfast),   // même repas
            MealRecord(date: at(23, 28, day: 23, month: 10), carbs: 40, moment: .breakfast),  // mal étiqueté
            MealRecord(date: at(4, 50, day: 24, month: 10), carbs: 40, moment: .breakfast),   // trop tôt
            MealRecord(date: at(9, 0, day: 27, month: 10), carbs: 30, moment: .breakfast),
            MealRecord(date: at(12, 30, day: 27, month: 10), carbs: 50, moment: .lunch),
        ]
        let cleaned = MealHabits.cleanedBreakfasts(meals, calendar: cal)
        let breakfasts = cleaned.filter { $0.moment == .breakfast }.sorted { $0.date < $1.date }
        XCTAssertEqual(breakfasts.map(\.date), [at(8, 8, day: 26, month: 10), at(9, 0, day: 27, month: 10)])
        XCTAssertEqual(breakfasts.map(\.carbs), [30, 30])
        XCTAssertEqual(cleaned.filter { $0.moment == .lunch }.count, 1)
    }
}

final class VacationStoreTests: XCTestCase {
    private func store() throws -> VacationStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vac-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return VacationStore(fileURL: dir.appendingPathComponent("vacations.json"))
    }

    func testAddEditRemoveAndKeepPastPeriods() throws {
        let s = try store()
        XCTAssertTrue(s.periods.isEmpty)
        var winter = VacationPeriod(start: "2026-12-19", end: "2027-01-03")
        XCTAssertTrue(s.save(winter, today: "2026-11-02"))
        winter.end = "2027-01-04"
        XCTAssertTrue(s.save(winter, today: "2026-11-02"), "modifiable tant qu'elle n'est pas terminée")
        XCTAssertEqual(s.periods.map(\.end), ["2027-01-04"])
        XCTAssertFalse(s.save(VacationPeriod(start: "2026-11-10", end: "2026-11-05"), today: "2026-11-02"), "début après la fin")
        XCTAssertFalse(s.save(VacationPeriod(start: "2026-10-01", end: "2026-10-05"), today: "2026-11-02"), "déjà passée")
        XCTAssertFalse(s.save(VacationPeriod(start: "2026-13-01", end: "2026-13-05"), today: "2026-11-02"), "jour invalide")
        // Une fois passée : gardée, ni modifiable ni supprimable.
        winter.end = "2027-01-10"
        XCTAssertFalse(s.save(winter, today: "2027-02-01"))
        XCTAssertFalse(s.remove(id: winter.id, today: "2027-02-01"))
        XCTAssertEqual(s.periods.count, 1)
        XCTAssertTrue(s.remove(id: winter.id, today: "2026-11-02"))
        XCTAssertTrue(s.periods.isEmpty)
    }
}

/// Les propositions de basale réelles sont jugées sur l'insuline réelle, jamais sur les verrous du fantôme.
final class LiveLocksTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    func testRealInsulinOnBoardBlocksRaiseEvenWhenGhostSeesNoLock() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 15, minute: 0))!
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 200) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 200) }
        // Bolus réel d'André : 10 U actives.
        let input = GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 10,
                               loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                               bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                               therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                      maxBolus: 10),
                               realBolusUnits: 0, predictedInsulinOnly: future)
        let ghost = GhostEngine.run(input, journal: .inMemory(), mode: .ghost)
        XCTAssertTrue(ghost.locks.isEmpty, "le fantôme, seul, ne voit aucun verrou")

        let live = LiveLocks.evaluate(input)
        XCTAssertEqual(live.locks, [.highIOB])
        // Hausse refusée…
        XCTAssertFalse(ProposalPolicy.isAllowed(rate: 1.5, scheduled: 0.9, date: now, timeZone: paris, locks: live))
        // … proposition en attente retirée…
        let pending = TempBasalProposal(date: now.addingTimeInterval(-60), rate: 1.5, scheduled: 0.9, glucose: 200,
                                        trend: nil, current: 0.9)
        XCTAssertTrue(ProposalPolicy.shouldWithdraw(pending, recommended: 1.5, locks: live, now: now, timeZone: paris))
        // … hausse en cours arrêtée.
        XCTAssertTrue(ProposalPolicy.shouldCancelRunningRaise(locks: live))
        // Avec les verrous du fantôme (vides), tout serait passé : la séparation est nécessaire.
        let ghostLocks = LiveLocks(ghost.locks)
        XCTAssertTrue(ProposalPolicy.isAllowed(rate: 1.5, scheduled: 0.9, date: now, timeZone: paris, locks: ghostLocks))
        XCTAssertFalse(ProposalPolicy.shouldWithdraw(pending, recommended: 1.5, locks: ghostLocks, now: now, timeZone: paris))
        XCTAssertFalse(ProposalPolicy.shouldCancelRunningRaise(locks: ghostLocks))
    }

    // MARK: Au moment d'« Appliquer »

    private func loopInput(_ now: Date, iob: Double) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 200) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 200) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: iob,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    private func date(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    func testBolusGivenAfterProposalBlocksRaiseAtTap() {
        let loop = date(15, 0)
        let raise = TempBasalProposal(date: loop, rate: 1.5, scheduled: 0.9, glucose: 200, trend: nil, current: 0.9)
        let tap = loop.addingTimeInterval(4 * 60)
        let fresh = [GlucosePoint(date: loop.addingTimeInterval(180), mgdl: 205)]
        // Sans bolus depuis la boucle : appliquée.
        let calm = LiveLocks.refreshedInput(loopInput(loop, iob: 2), now: tap, bolusUnitsSince: 0, glucoseSince: fresh)
            .map(LiveLocks.evaluate)
        XCTAssertEqual(ProposalPolicy.applyVerdict(raise, latest: raise, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: calm), .allowed)
        // Bolus réel de 7 U donné après la proposition : V4 au moment d'« Appliquer », refusée.
        let afterBolus = LiveLocks.refreshedInput(loopInput(loop, iob: 2), now: tap, bolusUnitsSince: 7,
                                                  glucoseSince: fresh).map(LiveLocks.evaluate)
        XCTAssertEqual(afterBolus?.locks, [.highIOB])
        XCTAssertEqual(ProposalPolicy.applyVerdict(raise, latest: raise, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: afterBolus), .locked("insuline active élevée"))
        // Reprise au-dessus du débit en cours (après une coupure) : même contrôle.
        let resume = TempBasalProposal(date: loop, rate: 0.9, scheduled: 0.9, glucose: 200, trend: nil, current: 0)
        XCTAssertFalse(ProposalPolicy.canApply(resume, latest: resume, answered: false, now: tap, timeZone: paris,
                                               deliveringNow: 0, locks: afterBolus))
    }

    func testStaleOrUnreadableInputRefusesRaiseNotCut() {
        let loop = date(15, 0)
        let tap = loop.addingTimeInterval(11 * 60)
        let raise = TempBasalProposal(date: loop.addingTimeInterval(5 * 60), rate: 1.5, scheduled: 0.9, glucose: 200,
                                      trend: nil, current: 0.9)
        // Dernière boucle de plus de 10 min, lecture des bolus impossible, aucune entrée : nil.
        XCTAssertNil(LiveLocks.refreshedInput(loopInput(loop, iob: 0), now: tap, bolusUnitsSince: 0, glucoseSince: []))
        XCTAssertNil(LiveLocks.refreshedInput(loopInput(loop, iob: 0), now: loop.addingTimeInterval(60),
                                              bolusUnitsSince: nil, glucoseSince: []))
        XCTAssertNil(LiveLocks.refreshedInput(loopInput(loop, iob: 0), now: loop.addingTimeInterval(60),
                                              bolusUnitsSince: 0, glucoseSince: nil))
        XCTAssertNil(LiveLocks.refreshedInput(nil, now: tap, bolusUnitsSince: 0, glucoseSince: []))
        XCTAssertEqual(ProposalPolicy.applyVerdict(raise, latest: raise, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: nil), .locked(ProposalPolicy.unavailableLocksText))
        // Coupure : appliquée même sans données réelles et même sous verrou.
        let cut = TempBasalProposal(date: loop.addingTimeInterval(5 * 60), rate: 0, scheduled: 0.9, glucose: 100,
                                    trend: nil, current: 0.9)
        XCTAssertEqual(ProposalPolicy.applyVerdict(cut, latest: cut, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: nil), .allowed)
        XCTAssertEqual(ProposalPolicy.applyVerdict(cut, latest: cut, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: LiveLocks([.lowGlucose])), .allowed)
        // Glycémie sans nouvelle mesure depuis plus de 15 min, ramenée à l'heure d'« Appliquer » : V5.
        var old = loopInput(loop, iob: 0)
        old.glucose = old.glucose.filter { $0.date <= loop.addingTimeInterval(-10 * 60) }
        let stale = LiveLocks.refreshedInput(old, now: loop.addingTimeInterval(8 * 60), bolusUnitsSince: 0,
                                             glucoseSince: []).map(LiveLocks.evaluate)
        XCTAssertEqual(stale?.locks.contains(.staleGlucose), true)
    }

    func testDeliveryRateReadAtTapNotAtProposal() {
        let loop = date(15, 0)
        let tap = loop.addingTimeInterval(3 * 60)
        // Proposée à 0,9 U/h en cours : « baisser à 0,5 ». Pompe suspendue avant le tap : 0,5 est une hausse.
        let lower = TempBasalProposal(date: loop, rate: 0.5, scheduled: 0.9, glucose: 150, trend: nil, current: 0.9)
        XCTAssertFalse(ProposalPolicy.increasesDeliveryNow(lower, deliveringNow: 0.9))
        XCTAssertTrue(ProposalPolicy.increasesDeliveryNow(lower, deliveringNow: 0))
        XCTAssertEqual(ProposalPolicy.applyVerdict(lower, latest: lower, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0, locks: LiveLocks([.lowGlucose])),
                       .locked("glycémie sous 120"))
        XCTAssertEqual(ProposalPolicy.applyVerdict(lower, latest: lower, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0, locks: LiveLocks([])), .allowed)
        // Débit en cours illisible : 0,5 U/h exige des verrous réels frais et vides.
        XCTAssertEqual(ProposalPolicy.applyVerdict(lower, latest: lower, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: nil, locks: nil),
                       .locked(ProposalPolicy.unavailableLocksText))
        XCTAssertEqual(ProposalPolicy.applyVerdict(lower, latest: lower, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: nil, locks: LiveLocks([])), .allowed)
        // Coupure : toujours permise.
        let cut = TempBasalProposal(date: loop, rate: 0, scheduled: 0.9, glucose: 90, trend: nil, current: 0.9)
        for delivering in [nil, 0, 0.9] as [Double?] {
            XCTAssertEqual(ProposalPolicy.applyVerdict(cut, latest: cut, answered: false, now: tap, timeZone: paris,
                                                       deliveringNow: delivering, locks: nil), .allowed)
        }
    }

    func testNonFiniteGlucoseSinceLoopRefusesRaise() {
        let loop = date(15, 0)
        let tap = loop.addingTimeInterval(4 * 60)
        let refreshed = LiveLocks.refreshedInput(loopInput(loop, iob: 0), now: tap, bolusUnitsSince: 0,
                                                 glucoseSince: [GlucosePoint(date: loop.addingTimeInterval(120), mgdl: .nan)])
        XCTAssertNil(refreshed)
        let raise = TempBasalProposal(date: loop, rate: 1.5, scheduled: 0.9, glucose: 200, trend: nil, current: 0.9)
        XCTAssertEqual(ProposalPolicy.applyVerdict(raise, latest: raise, answered: false, now: tap, timeZone: paris,
                                                   deliveringNow: 0.9, locks: refreshed.map(LiveLocks.evaluate)),
                       .locked(ProposalPolicy.unavailableLocksText))
    }
}
