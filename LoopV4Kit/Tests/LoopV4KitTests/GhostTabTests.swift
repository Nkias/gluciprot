import XCTest
@testable import LoopV4Kit

/// Onglet Fantôme (tâche 8) : heure de la notification du soir, envoi automatique à Claude, réglages enregistrés
/// (corrections et retour arrière toujours bornés), données du jour.
final class GhostTabTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, day: Int = 2, month: Int = 11) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ghost-tab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Notification de 22 h

    func testNextFireDateIsTwentyTwoLocal() {
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(21, 59), timeZone: paris), at(22, 0))
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(8, 0), timeZone: paris), at(22, 0))
        // À 22 h pile ou après : le lendemain.
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(22, 0), timeZone: paris), at(22, 0, day: 3))
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(23, 30), timeZone: paris), at(22, 0, day: 3))
        // Changement d'heure (dimanche 25 octobre 2026) : toujours 22 h locale.
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(1, 0, day: 25, month: 10), timeZone: paris),
                       at(22, 0, day: 25, month: 10))
        XCTAssertEqual(DebriefSchedule.nextFireDate(after: at(22, 30, day: 24, month: 10), timeZone: paris),
                       at(22, 0, day: 25, month: 10))
    }

    func testRefreshEveryThirtyMinutes() {
        XCTAssertTrue(DebriefSchedule.shouldRefresh(lastRefresh: nil, now: at(10, 0)))
        XCTAssertFalse(DebriefSchedule.shouldRefresh(lastRefresh: at(10, 0), now: at(10, 29)))
        XCTAssertTrue(DebriefSchedule.shouldRefresh(lastRefresh: at(10, 0), now: at(10, 30)))
        // Horloge reculée : on recalcule.
        XCTAssertTrue(DebriefSchedule.shouldRefresh(lastRefresh: at(11, 0), now: at(10, 0)))
    }

    func testAutomaticClaudeOnlyAfterTenPmOncePerDay() {
        let day = "2026-11-02"
        func failure(_ date: Date) -> DebriefRecord {
            DebriefRecord(day: day, createdAt: date, source: .automatic, text: "", proposals: [], error: "réseau")
        }
        XCTAssertFalse(DebriefSchedule.shouldSendToClaude(now: at(21, 59), timeZone: paris, records: []))
        XCTAssertTrue(DebriefSchedule.shouldSendToClaude(now: at(22, 0), timeZone: paris, records: []))
        let done = DebriefRecord(day: day, createdAt: at(22, 1), source: .automatic, text: "ok", proposals: [])
        XCTAssertFalse(DebriefSchedule.shouldSendToClaude(now: at(23, 0), timeZone: paris, records: [done]))
        // Un débrief de la veille ne compte pas.
        let yesterday = DebriefRecord(day: "2026-11-01", createdAt: at(22, 1, day: 1), source: .automatic,
                                      text: "ok", proposals: [])
        XCTAssertTrue(DebriefSchedule.shouldSendToClaude(now: at(22, 5), timeZone: paris, records: [yesterday]))
        // Échec il y a 30 min : on attend ; il y a plus d'1 h : on réessaie ; 3 échecs : on arrête.
        XCTAssertFalse(DebriefSchedule.shouldSendToClaude(now: at(22, 35), timeZone: paris, records: [failure(at(22, 5))]))
        XCTAssertTrue(DebriefSchedule.shouldSendToClaude(now: at(23, 10), timeZone: paris, records: [failure(at(22, 5))]))
        XCTAssertFalse(DebriefSchedule.shouldSendToClaude(
            now: at(23, 59), timeZone: paris, records: [failure(at(22, 0)), failure(at(22, 20)), failure(at(22, 40))]))
    }

    func testNotificationBodyIsLocalSummary() {
        let p = PeriodStats(loops: 288, timeInRange: 0.72, lows: 0, highs: 30, meanGlucose: 150, peak: 245, alerts: 1,
                            realUnits: 30.5, ghostUnits: 26, mealsEntered: 3, mealsDetected: 2, missedMeals: 1,
                            falseDetections: 0, meanAbsPeakError: 40, meanAbsCarbError: 10)
        let stats = DebriefStats(day: at(0, 0), timeZone: paris, today: p, week: p, decisions: [])
        XCTAssertEqual(DebriefSchedule.body(stats),
                       "Lundi 2 novembre : 72 % dans la cible ; pic 245 ; aucune glycémie sous 70 ; "
                       + "repas : 2 repérés sur 3 saisis ; insuline réelle 30,5 U, fantôme 26 U.")
    }

    func testClaudeKeyRecognised() {
        XCTAssertTrue(ClaudeDebriefClient.isClaudeKey("sk-ant-api03-abc"))
        XCTAssertFalse(ClaudeDebriefClient.isClaudeKey("sk-ant-oat01-abc"), "jeton de connexion, pas une clé d'API")
        XCTAssertFalse(ClaudeDebriefClient.isClaudeKey("sk-or-abc"))
        // Fournisseur reconnu au début de la clé.
        XCTAssertEqual(ClaudeDebriefClient.provider(for: "sk-ant-api03-abc"), .claude)
        XCTAssertEqual(ClaudeDebriefClient.provider(for: "sk-proj-abc"), .openAI)
        XCTAssertNil(ClaudeDebriefClient.provider(for: "sk-ant-oat01-abc"))
        XCTAssertNil(ClaudeDebriefClient.provider(for: "sk-or-abc"))
        XCTAssertNil(ClaudeDebriefClient.provider(for: "abc"))
    }

    // MARK: Réglages enregistrés

    /// Entrées plates sans repas : un changement de pente de montée ne change aucune décision (rejeu accepté).
    private func flatInputs() -> [GhostInput] {
        stride(from: 0.0, through: 180, by: 15).map { minutes in
            let now = at(12, 0).addingTimeInterval(minutes * 60)
            let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 120) }
            let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 120) }
            return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 0,
                              loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                              bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                              therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                     maxBolus: 10),
                              realBolusUnits: 0, predictedInsulinOnly: future)
        }
    }

    func testMissingSettingsFileGivesDefaults() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        XCTAssertEqual(store.current, .default)
        XCTAssertEqual(store.versions, [.default])
        XCTAssertTrue(store.history.isEmpty)
    }

    func testProposalAcceptedByReplayIsAppliedToGhostOnly() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        let records = store.propose([SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "test")],
                                    inputs: flatInputs(), now: at(22, 5))
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(records[0].accepted, records[0].verdict)
        XCTAssertTrue(records[0].appliedToGhostOnly)
        XCTAssertEqual(store.current.version, 2)
        XCTAssertEqual(store.current.riseSlope, 2.5)
        XCTAssertEqual(store.versions.map(\.version), [1, 2])
    }

    func testFrozenOrOutOfBoundsProposalsAreRejectedAndNotApplied() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        let records = store.propose([
            SettingChange(parameter: "maxPerDose", from: 1, to: 3, reason: "sécurité"),
            SettingChange(parameter: "noMealFloor", from: 100, to: 80, reason: "sécurité"),
            SettingChange(parameter: "totalShare", from: 0.8, to: 0.95, reason: "hors bornes"),
            SettingChange(parameter: "preBolusShare", from: 0.25, to: 0.35, reason: "ancienne valeur fausse"),
        ], inputs: flatInputs(), now: at(22, 5))
        XCTAssertEqual(records.count, 4)
        XCTAssertTrue(records.allSatisfy { !$0.accepted && $0.rejected.count == 1 })
        XCTAssertEqual(store.current, .default)
        XCTAssertEqual(store.history.count, 4, "chaque refus reste visible dans l'historique")
    }

    func testRollbackCreatesNewVersionThroughApplying() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        store.propose([SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "a")], inputs: flatInputs())
        store.propose([SettingChange(parameter: "riseSlopeInWindow", from: 1.5, to: 2, reason: "b")], inputs: flatInputs())
        XCTAssertEqual(store.current.version, 3)

        let record = try XCTUnwrap(store.rollback(to: 1, now: at(23, 0)))
        XCTAssertTrue(record.accepted)
        XCTAssertEqual(record.origin, .rollback)
        XCTAssertEqual(record.rollbackTarget, 1)
        XCTAssertEqual(record.fromVersion, 3)
        // Nouvelle version (numéro suivant), avec les valeurs de la version 1.
        XCTAssertEqual(store.current.version, 4)
        XCTAssertEqual(store.current.riseSlope, AlgorithmSettings.default.riseSlope)
        XCTAssertEqual(store.current.riseSlopeInWindow, AlgorithmSettings.default.riseSlopeInWindow)
        XCTAssertEqual(Set(record.changes.map(\.parameter)), ["riseSlope", "riseSlopeInWindow"])
        XCTAssertTrue(record.changes.allSatisfy { AlgorithmSettings.bounds[$0.parameter] != nil },
                      "seuls des paramètres réglables, jamais une sécurité")
        // On peut revenir à la version 3 ensuite.
        XCTAssertEqual(store.rollback(to: 3)?.settings.riseSlopeInWindow, 2)
        XCTAssertEqual(store.current.version, 5)
    }

    func testRollbackToCurrentOrUnknownVersionDoesNothing() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        XCTAssertNil(store.rollback(to: 1), "déjà en vigueur")
        XCTAssertNil(store.rollback(to: 7), "version inconnue")
        XCTAssertEqual(store.current.version, 1)
    }

    func testRollbackRefusedVersionIsNotOffered() throws {
        let store = AlgorithmSettingsStore(fileURL: try temporaryDirectory().appendingPathComponent("a.json"))
        store.propose([SettingChange(parameter: "maxPerHour", from: 3, to: 6, reason: "sécurité")], inputs: flatInputs())
        XCTAssertEqual(store.versions.map(\.version), [1], "une proposition refusée n'est pas une version")
    }

    func testRollbackChangesAreOnlyDifferences() {
        let (target, _) = AlgorithmSettings.applying(
            [SettingChange(parameter: "usualStartOffset.lunch", from: 0, to: -20, reason: "")], to: .default)
        let changes = AlgorithmSettingsStore.rollbackChanges(from: .default, to: target)
        XCTAssertEqual(changes.map(\.parameter), ["usualStartOffset.lunch"])
        XCTAssertEqual(changes.first?.from, 0)
        XCTAssertEqual(changes.first?.to, -20)
    }

    func testUnreadableSettingsFileIsSetAsideNotOverwritten() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("a.json")
        try Data("pas du json".utf8).write(to: url)
        let store = AlgorithmSettingsStore(fileURL: url)
        XCTAssertEqual(store.current, .default)
        store.propose([SettingChange(parameter: "riseSlope", from: 2, to: 2.5, reason: "a")], inputs: flatInputs())
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.contains("illisible") }, "\(names)")
        XCTAssertEqual(store.current.version, 2)
    }

    // MARK: Débrief enregistré

    func testRecordResponseRunsChangesThroughReplay() throws {
        let dir = try temporaryDirectory()
        let service = GhostDebriefService(directory: dir)
        let store = GhostInputStore(directory: dir)
        for input in flatInputs() { store.append(input) }
        let response = """
        Ce qui va : rien à signaler.
        ```json
        {"changes":[{"parameter":"riseSlope","from":2,"to":2.5,"reason":"moins de fausses détections"},
                    {"parameter":"maxPerDose","from":1,"to":2,"reason":"interdit"}]}
        ```
        """
        let record = service.record(response: response, day: at(12, 0), timeZone: paris, source: .pasted, now: at(22, 10))
        XCTAssertEqual(record.day, "2026-11-02")
        XCTAssertEqual(record.text, "Ce qui va : rien à signaler.")
        XCTAssertEqual(record.proposals.map(\.accepted), [true, false])
        XCTAssertEqual(service.settings.current.version, 2)
        XCTAssertEqual(service.debriefs.latest(day: "2026-11-02")?.id, record.id)
    }

    // MARK: Données du jour

    private func decision(_ date: Date, glucose: Double, ghost: Double = 0, real: Double = 0,
                          entered: [MealRecord] = [], locks: [SafetyLock] = []) -> GhostDecision {
        GhostDecision(date: date, correctionUnits: 0, mealUnits: ghost, locks: locks, detectedMeal: nil, reason: "r",
                      realBolusUnits: real, glucose: glucose, insulinOnBoard: 0, enteredMeals: entered)
    }

    func testDayReportPairsForecastWithEnteredMealAndListsMissedMeal() {
        let journal = GhostJournal.inMemory()
        let lunch = MealRecord(date: at(12, 40), carbs: 60, moment: .lunch, id: "dejeuner")
        let snack = MealRecord(date: at(16, 30), carbs: 20, moment: .afternoonSnack, id: "gouter")
        journal.append(decision(at(8, 0), glucose: 110))
        var open = decision(at(12, 15), glucose: 120, ghost: 1.2)
        open.detectedMeal = DetectedMeal(start: at(12, 15), estimatedCarbs: 45, insufficientHistory: true, knownMeals: 12)
        open.insufficientHistory = true
        open.mealForecast = MealForecast(createdAt: at(12, 15), moment: .lunch, expectedStart: at(12, 30),
                                         estimatedCarbs: 45, plannedDoses: [PlannedDose(date: at(12, 15), units: 1.2)],
                                         expectedGlucose: [ExpectedGlucose(minutes: 60, mgdl: 180)], anticipated: true,
                                         algorithmVersion: 1, expectedIncludesMeal: true)
        journal.append(open)
        journal.append(decision(at(12, 45), glucose: 140, real: 8, entered: [lunch]))
        journal.append(decision(at(13, 15), glucose: 230, entered: [lunch]))
        journal.append(decision(at(16, 35), glucose: 150, real: 2, entered: [lunch, snack]))
        journal.append(decision(at(9, 0, day: 3), glucose: 100))

        let report = GhostDayReport.build(journal: journal, proposals: [], day: at(20, 0), timeZone: paris)
        XCTAssertEqual(report.decisions.count, 5, "le lendemain n'est pas compté")
        XCTAssertEqual(report.realDoses.map(\.units), [8, 2])
        XCTAssertEqual(report.ghostDoses.map(\.units), [1.2])
        XCTAssertEqual(report.meals.count, 2)
        let first = report.meals[0]
        XCTAssertEqual(first.entered?.id, "dejeuner")
        XCTAssertTrue(first.insufficientHistory)
        XCTAssertEqual(first.review?.enteredCarbs, 60)
        XCTAssertEqual(first.review?.checkpoints.first?.actual, 230)
        XCTAssertEqual(first.review?.peakError, 50)
        XCTAssertEqual(first.ghostDoses.map(\.units), [1.2], "doses données, pas le plan")
        XCTAssertNil(report.meals[1].forecast, "goûter saisi, ni prévu ni repéré")
        XCTAssertEqual(report.meals[1].entered?.id, "gouter")
        XCTAssertEqual(report.meals[1].realUnits, 2)
    }

    func testMissedMealDosesStopBeforeNextMeal() {
        let journal = GhostJournal.inMemory()
        let snack = MealRecord(date: at(17, 35), carbs: 16, moment: .afternoonSnack, id: "gouter")
        let dinner = MealRecord(date: at(20, 38), carbs: 128, moment: .dinner, id: "diner")
        journal.append(decision(at(17, 40), glucose: 120, real: 1, entered: [snack]))
        journal.append(decision(at(20, 40), glucose: 130, real: 23, entered: [snack, dinner]))
        let report = GhostDayReport.build(journal: journal, proposals: [], day: at(12, 0), timeZone: paris)
        XCTAssertEqual(report.meals.map(\.realUnits), [1, 23], "le bolus du dîner n'est pas compté pour le goûter")
    }

    func testMealRowShowsBlockingLocksAndOldForecastIsUnavailable() {
        let journal = GhostJournal.inMemory()
        let dinner = MealRecord(date: at(20, 0), carbs: 80, moment: .dinner, id: "diner")
        journal.append(decision(at(19, 30), glucose: 110, locks: [.lowGlucose, .alcohol]))
        journal.append(decision(at(20, 30), glucose: 180, real: 10, entered: [dinner], locks: [.alcohol, .highIOB]))
        journal.append(decision(at(22, 0), glucose: 150, entered: [dinner], locks: [.alcohol]))
        var old = decision(at(12, 15), glucose: 130, ghost: 1)
        old.mealForecast = MealForecast(createdAt: at(12, 15), moment: .lunch, expectedStart: at(12, 30), estimatedCarbs: 40,
                                        plannedDoses: [], expectedGlucose: [ExpectedGlucose(minutes: 60, mgdl: 130)],
                                        anticipated: true, algorithmVersion: 1)
        journal.append(old)
        let report = GhostDayReport.build(journal: journal, proposals: [], day: at(12, 0), timeZone: paris)
        XCTAssertEqual(report.meals.count, 2)
        XCTAssertTrue(report.meals[0].forecast?.expectedGlucose.isEmpty == true, "ancienne courbe sans repas : indisponible")
        XCTAssertEqual(report.meals[1].blockers, ["V1 glycémie < 120", "V4 insuline active > 8 U", "V10 alcool"])
    }

    func testNotableDecisionsKeepDosesAndLockChanges() {
        let journal = GhostJournal.inMemory()
        journal.append(decision(at(1, 0), glucose: 110, locks: [.night]))
        journal.append(decision(at(1, 5), glucose: 110, locks: [.night]))
        journal.append(decision(at(6, 0), glucose: 110))
        journal.append(decision(at(6, 5), glucose: 110))
        journal.append(decision(at(7, 0), glucose: 190, ghost: 0.5))
        let report = GhostDayReport.build(journal: journal, proposals: [], day: at(12, 0), timeZone: paris)
        XCTAssertEqual(report.notableDecisions.map(\.date), [at(6, 0), at(7, 0)], "la nuit, les verrous ne comptent pas")
    }

    func testProposalRowsKeepLastOutcome() {
        let p1 = TempBasalProposal(date: at(14, 0), rate: 0.4, scheduled: 0.9, glucose: 85, trend: "en baisse")
        let p2 = TempBasalProposal(date: at(18, 0), rate: 0, scheduled: 0.9, glucose: 72, trend: "en baisse")
        let old = TempBasalProposal(date: at(23, 0, day: 1), rate: 0, scheduled: 0.9, glucose: 70, trend: nil)
        let events = [
            ProposalEvent(date: at(23, 0, day: 1), kind: .proposed, proposal: old),
            ProposalEvent(date: at(14, 0), kind: .proposed, proposal: p1),
            ProposalEvent(date: at(14, 2), kind: .accepted, proposal: p1),
            ProposalEvent(date: at(14, 2), kind: .applied, proposal: p1, detail: "30 min"),
            ProposalEvent(date: at(18, 0), kind: .proposed, proposal: p2),
            ProposalEvent(date: at(18, 10), kind: .expired, proposal: p2),
        ]
        let rows = GhostDayReport.proposalRows(events, from: at(0, 0), to: at(0, 0, day: 3))
        XCTAssertEqual(rows.map(\.outcome), [.applied, .expired])
        XCTAssertEqual(rows.first?.detail, "30 min")
        XCTAssertEqual(rows.map(\.outcomeText), ["appliquée", "expirée"])
    }

    func testReadOnlyJournalNeverWrites() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("ghost-journal.json")
        try Data("corrompu".utf8).write(to: url)
        let (journal, readable) = GhostJournal.readOnly(fileURL: url)
        XCTAssertFalse(readable)
        XCTAssertTrue(journal.decisions.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["ghost-journal.json"],
                       "aucune copie de côté ni réécriture depuis l'onglet")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "corrompu")

        let written = GhostJournal(fileURL: dir.appendingPathComponent("autre.json"))
        written.append(decision(at(8, 0), glucose: 110))
        let reread = GhostJournal.readOnly(fileURL: written.fileURL)
        XCTAssertTrue(reread.readable)
        XCTAssertEqual(reread.journal.decisions.count, 1)
        reread.journal.append(decision(at(9, 0), glucose: 120))
        XCTAssertEqual(GhostJournal.readOnly(fileURL: written.fileURL).journal.decisions.count, 1,
                       "un journal lu ne réécrit jamais le fichier")
    }

    func testLectureDeLaReponseClaudeEtOpenAI() throws {
        let claude = Data(#"{"content":[{"type":"text","text":"Bonne journée."}],"stop_reason":"end_turn"}"#.utf8)
        XCTAssertEqual(try ClaudeDebriefClient.parse(claude, provider: .claude).get(), "Bonne journée.")
        let claudeCoupee = Data(#"{"content":[{"type":"text","text":"Bon"}],"stop_reason":"max_tokens"}"#.utf8)
        XCTAssertThrowsError(try ClaudeDebriefClient.parse(claudeCoupee, provider: .claude).get())

        let openAI = Data(#"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"Bonne journée."}]}]}"#.utf8)
        XCTAssertEqual(try ClaudeDebriefClient.parse(openAI, provider: .openAI).get(), "Bonne journée.")
        let openAICoupee = Data(#"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"type":"message","content":[{"type":"output_text","text":"Bon"}]}]}"#.utf8)
        XCTAssertThrowsError(try ClaudeDebriefClient.parse(openAICoupee, provider: .openAI).get())
        let refus = Data(#"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"non"}]}]}"#.utf8)
        XCTAssertThrowsError(try ClaudeDebriefClient.parse(refus, provider: .openAI).get())
    }
}
