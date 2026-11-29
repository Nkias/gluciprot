import XCTest
@testable import LoopV4Kit

final class GhostEngineTests: XCTestCase {
    // Tests écrits pour les plafonds du cahier du 1er novembre : rejoués avec eux (ceux en vigueur ont changé
    // le 15/11/2026, voir `DoseLimitsTests`).
    override func setUp() { super.setUp(); DoseLimits.current = .spec }
    override func tearDown() { DoseLimits.current = .november15; super.tearDown() }

    private let paris = TimeZone(identifier: "Europe/Paris")!
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhostEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("ghost-journal.json") }

    /// Lundi 2 novembre 2026 (jour travaillé), à hh:mm locale.
    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    /// 40 déjeuners de 50 g à 12 h 30 locales les 40 jours précédents (changement d'heure compris) :
    /// habitude 12 h 30, estimation basse 25 g.
    private var lunchHistory: [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).map {
            MealRecord(date: cal.date(byAdding: .day, value: -$0, to: at(12, 30))!, carbs: 50, moment: .lunch)
        }
    }

    /// Entrée à `now` : glycémie constante, prévisions constantes sur 6 h, ratio 5, sensibilité 20.
    private func input(_ now: Date, glucose: Double = 200, predicted: Double = 200, insulinOnly: Double = 200,
                       loopCorrection: Double = 0, meals: [MealRecord]? = nil, realBolus: Double = 0) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map {
            GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: glucose)
        }
        let future = stride(from: 5.0, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: predicted)
        }
        let alone = stride(from: 5.0, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: insulinOnly)
        }
        return GhostInput(
            date: now, timeZone: paris, glucose: past, predicted: future,
            insulinOnBoard: 1, loopCorrectionUnits: loopCorrection, sensorReliable: true,
            pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: false,
            lastAlcohol: nil, meals: meals ?? lunchHistory,
            therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
            realBolusUnits: realBolus, predictedInsulinOnly: alone)
    }

    private func decision(_ date: Date, correction: Double = 0, meal: Double = 0, real: Double = 0,
                          locks: [SafetyLock] = [], detected: DetectedMeal? = nil,
                          entered: [MealRecord] = []) -> GhostDecision {
        GhostDecision(date: date, correctionUnits: correction, mealUnits: meal, locks: locks,
                      detectedMeal: detected, reason: "test", realBolusUnits: real, glucose: 150,
                      insulinOnBoard: 1, enteredMeals: entered)
    }

    // MARK: - Moteur

    func testDecisionCombinesCorrectionAndMeal() {
        let journal = GhostJournal(fileURL: fileURL)
        // 12 h 15 : pré-bolus du déjeuner (30 % de 5 U = 1,5 U) + correction (40 % de 1 U = 0,4 U).
        let d = GhostEngine.decide(input(at(12, 15), loopCorrection: 1), journal: journal)
        XCTAssertEqual(d.correctionUnits, 0.4, accuracy: 1e-9)
        XCTAssertEqual(d.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertEqual(d.totalUnits, 1.9, accuracy: 1e-9)
        XCTAssertTrue(d.locks.isEmpty)
        XCTAssertEqual(d.episode?.anticipated, true)
        XCTAssertEqual(d.episode?.given ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertEqual(d.detectedMeal?.start, at(12, 15))
        XCTAssertEqual(d.detectedMeal?.estimatedCarbs ?? 0, 25, accuracy: 1e-9)
        XCTAssertEqual(d.insufficientHistory, false)
        XCTAssertEqual(d.algorithmVersion, "v4-2")
        XCTAssertFalse(d.needsValidation)
    }

    func testCombinedDoseClampedTo2UMealReducedFirst() {
        let journal = GhostJournal(fileURL: fileURL)
        // Correction 1 U (40 % de 2,5 U) + pré-bolus 1,5 U = 2,5 U → repas réduit à 1 U.
        let d = GhostEngine.decide(input(at(12, 15), loopCorrection: 2.5), journal: journal)
        XCTAssertEqual(d.correctionUnits, 1, accuracy: 1e-9)
        XCTAssertEqual(d.mealUnits, 1, accuracy: 1e-9)
        XCTAssertEqual(d.totalUnits, 2, accuracy: 1e-9)
        // L'épisode ne compte que ce qui a vraiment été (simulé) donné.
        XCTAssertEqual(d.episode?.given ?? 0, 1, accuracy: 1e-9)
    }

    func testNightGivesZeroWithReason() {
        let journal = GhostJournal(fileURL: fileURL)
        let d = GhostEngine.decide(input(at(3, 0), glucose: 250, predicted: 250, loopCorrection: 3), journal: journal)
        XCTAssertEqual(d.totalUnits, 0)
        XCTAssertTrue(d.locks.contains(.night))
        XCTAssertTrue(d.reason.contains("nuit"), d.reason)
    }

    func testConnectorNotesEndTheReasonAndSurviveEncoding() throws {
        var entry = input(at(3, 0))
        entry.notes = ["pompe simulée", "repas illisibles"]
        let d = GhostEngine.decide(entry, journal: .inMemory())
        XCTAssertTrue(d.reason.hasSuffix("pompe simulée ; repas illisibles"), d.reason)
        // Entrée sans remarques : raison inchangée.
        XCTAssertFalse(GhostEngine.decide(input(at(3, 0)), journal: .inMemory()).reason.contains("pompe simulée"))
        // Une entrée enregistrée avant ce champ se relit (champ absent).
        let data = try JSONEncoder().encode(input(at(3, 0)))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "notes")
        let old = try JSONDecoder().decode(GhostInput.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.notes)
        XCTAssertEqual(try JSONDecoder().decode(GhostInput.self, from: JSONEncoder().encode(entry)).notes,
                       entry.notes)
    }

    func testCorrectionNeedingValidationIsRecorded() {
        let journal = GhostJournal(fileURL: fileURL)
        let d = GhostEngine.decide(input(at(16, 0), loopCorrection: 6), journal: journal)
        XCTAssertEqual(d.correctionUnits, 0)
        XCTAssertTrue(d.needsValidation)
    }

    func testGhostDosesReduceLoopCorrection() {
        // Loop ignore la correction simulée de 12 h 00 : sa correction de 2,5 U est ramenée à 1,5 U.
        let journal = GhostJournal(fileURL: fileURL)
        journal.append(decision(at(12, 0), correction: 1))
        let d = GhostEngine.decide(input(at(12, 15), loopCorrection: 2.5), journal: journal)
        XCTAssertEqual(d.correctionUnits, 0.6, accuracy: 1e-9)
        // Repas : 1,5 U ramenés à 1,4 U (plafond de 2 U par boucle).
        XCTAssertEqual(d.mealUnits, 1.4, accuracy: 1e-9)
    }

    func testGhostDosesCountAsUnforecastForMeal() {
        // Scénario sans repas à 160 : 3 U possibles sans passer sous 100 ; 2 U simulés à 10 h → 1 U.
        let journal = GhostJournal(fileURL: fileURL)
        journal.append(decision(at(10, 0), correction: 1, meal: 1))
        let d = GhostEngine.decide(input(at(12, 15), insulinOnly: 160), journal: journal)
        XCTAssertEqual(d.correctionUnits, 0)
        XCTAssertEqual(d.mealUnits, 1, accuracy: 1e-9)
        // Doses de plus de 6 h : déjà dans la prévision, plus comptées.
        let old = GhostJournal(fileURL: directory.appendingPathComponent("old.json"))
        old.append(decision(at(6, 0), correction: 1, meal: 1))
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15), insulinOnly: 160), journal: old).mealUnits, 1.5,
                       accuracy: 1e-9)
    }

    func testEpisodePersistsAcrossLoops() {
        let journal = GhostJournal(fileURL: fileURL)
        let first = GhostEngine.run(input(at(12, 15)), journal: journal)
        XCTAssertEqual(first.mealUnits, 1.5, accuracy: 1e-9)
        // Relu depuis le disque : l'épisode en cours empêche un second pré-bolus à 12 h 20.
        let reopened = GhostJournal(fileURL: fileURL)
        let second = GhostEngine.decide(input(at(12, 20)), journal: reopened)
        XCTAssertEqual(second.mealUnits, 0)
        XCTAssertEqual(second.episode?.given ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertNil(second.detectedMeal, "même épisode : pas de nouvelle détection")
    }

    func testInsufficientHistoryStillComputedAndFlagged() {
        let journal = GhostJournal(fileURL: fileURL)
        let few = Array(lunchHistory.prefix(20))
        let d = GhostEngine.decide(input(at(12, 15), meals: few), journal: journal)
        XCTAssertEqual(d.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertTrue(d.insufficientHistory)
        XCTAssertEqual(d.episode?.insufficientHistory, true)
    }

    func testHabitsCacheRecomputesOnlyWhenNeeded() {
        let cache = HabitsCache()
        _ = cache.habits(for: input(at(12, 0)))
        _ = cache.habits(for: input(at(12, 5)))
        XCTAssertEqual(cache.computations, 1)
        _ = cache.habits(for: input(at(12, 10), meals: Array(lunchHistory.prefix(39))))
        XCTAssertEqual(cache.computations, 2)
        _ = cache.habits(for: input(at(12, 10, day: 3), meals: Array(lunchHistory.prefix(39))))
        XCTAssertEqual(cache.computations, 3)
    }

    // MARK: - Journal

    func testJournalRoundTrip() {
        let journal = GhostJournal(fileURL: fileURL)
        let d = GhostEngine.decide(input(at(12, 15), loopCorrection: 1, realBolus: 0.5), journal: journal)
        journal.append(d)
        let reopened = GhostJournal(fileURL: fileURL)
        XCTAssertEqual(reopened.decisions, [d])
        XCTAssertNil(reopened.unreadableSince)
        XCTAssertEqual(reopened.decisions.first?.realBolusUnits ?? 0, 0.5, accuracy: 1e-9)
    }

    func testOldJournalWithoutNewFieldsDecodes() throws {
        let old = #"{"decisions":[{"date":815000000,"correctionUnits":0.5,"mealUnits":0,"locks":["V9"],"#
            + #""reason":"ancien","realBolusUnits":0.2,"insulinOnBoard":1}]}"#
        try Data(old.utf8).write(to: fileURL)
        let journal = GhostJournal(fileURL: fileURL)
        XCTAssertNil(journal.unreadableSince)
        XCTAssertEqual(journal.decisions.count, 1)
        let d = try XCTUnwrap(journal.decisions.first)
        XCTAssertEqual(d.correctionUnits, 0.5)
        XCTAssertEqual(d.locks, [.night])
        XCTAssertFalse(d.needsValidation)
        XCTAssertNil(d.episode)
        XCTAssertNil(d.alert)
        XCTAssertEqual(d.enteredMeals, [])
    }

    func testCorruptJournalStartsEmpty() throws {
        try Data("{pas du json".utf8).write(to: fileURL)
        let now = at(10, 0)
        let journal = GhostJournal(fileURL: fileURL, now: now)
        XCTAssertTrue(journal.decisions.isEmpty)
        XCTAssertEqual(journal.unreadableSince, now)
        // Le fichier illisible est mis de côté, pas écrasé.
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let aside = names.filter { $0.hasPrefix("ghost-journal.corrupt-") && $0.hasSuffix(".json") }
        XCTAssertEqual(aside.count, 1, "\(names)")
        let kept = try Data(contentsOf: directory.appendingPathComponent(aside[0]))
        XCTAssertEqual(String(decoding: kept, as: UTF8.self), "{pas du json")
        // Le nouveau journal garde la trace de l'illisibilité, même après relecture.
        XCTAssertEqual(GhostJournal(fileURL: fileURL, now: at(11, 0)).unreadableSince, now)
    }

    func testCorruptJournalBlocksMealDosesFor6Hours() throws {
        try Data("illisible".utf8).write(to: fileURL)
        // Illisible depuis 6 h 20 : à 12 h 15 (5 h 55 plus tard), aucune dose de repas (un pré-bolus a peut-être
        // déjà été donné), mais la correction reste permise.
        let journal = GhostJournal(fileURL: fileURL, now: at(6, 20))
        let d = GhostEngine.decide(input(at(12, 15), loopCorrection: 1), journal: journal)
        XCTAssertEqual(d.mealUnits, 0)
        XCTAssertNil(d.episode)
        XCTAssertEqual(d.correctionUnits, 0.4, accuracy: 1e-9)
        XCTAssertTrue(d.reason.contains("journal illisible"), d.reason)
        // Après redémarrage, le blocage tient toujours.
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15)), journal: GhostJournal(fileURL: fileURL)).mealUnits, 0)

        // Illisible depuis 6 h 15 : repas de nouveau calculés.
        try Data("illisible".utf8).write(to: fileURL)
        let later = GhostJournal(fileURL: fileURL, now: at(6, 0))
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15)), journal: later).mealUnits, 1.5, accuracy: 1e-9)
    }

    func testRetention120DaysAndOldDaysSummarized() throws {
        let journal = GhostJournal(fileURL: fileURL)
        let now = at(12, 0)
        let old = now.addingTimeInterval(-119 * 86400)
        journal.append(decision(now.addingTimeInterval(-121 * 86400), correction: 1), now: now, timeZone: paris)
        let lunch = MealRecord(date: old.addingTimeInterval(-1800), carbs: 40, moment: .lunch, id: "a")
        var withGlucose = decision(old, correction: 0.5, real: 2, locks: [.lowGlucose],
                                   detected: DetectedMeal(start: old, estimatedCarbs: 30, insufficientHistory: false,
                                                          knownMeals: 40),
                                   entered: [lunch])
        withGlucose.glucose = 65
        journal.append(withGlucose, now: now, timeZone: paris)
        journal.append(decision(now, meal: 1), now: now, timeZone: paris)
        // Fichier vivant : aujourd'hui seulement ; le jour de plus de 30 jours est résumé, celui de plus de 120 jours
        // a disparu.
        XCTAssertEqual(journal.decisions.map(\.date), [now])
        XCTAssertEqual(GhostJournal(fileURL: fileURL).decisions.count, 1)
        let summaries = journal.summaries
        XCTAssertEqual(summaries.map(\.day), [GhostInputStore.dayName(old, timeZone: paris)])
        let s = try XCTUnwrap(summaries.first)
        XCTAssertEqual(s.decisions, 1)
        XCTAssertEqual(s.realUnits, 2, accuracy: 1e-9)
        XCTAssertEqual(s.ghostUnits, 0.5, accuracy: 1e-9)
        XCTAssertEqual(s.glucoseBelow70, 1)
        XCTAssertEqual(s.lockCounts, ["V1": 1])
        XCTAssertEqual(s.enteredMeals, [lunch])
        XCTAssertEqual(s.detections.count, 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("ghost-decisions-") }, "\(names)")
        // La comparaison du jour résumé vient du résumé.
        let c = journal.comparison(on: old, timeZone: paris)
        XCTAssertEqual(c.mealsEntered, 1)
        XCTAssertEqual(c.mealsDetected, 1)
        XCTAssertEqual(c.realUnits, 2, accuracy: 1e-9)
        XCTAssertEqual(c.lockCounts[.lowGlucose], 1)
    }

    func testLiveFileKeepsYesterdayAndTodayOlderDaysInDayFiles() throws {
        let journal = GhostJournal(fileURL: fileURL)
        var dates: [Date] = []
        for day in 1...12 {
            for hour in [8, 20] { dates.append(at(hour, 0, day: day)) }
        }
        for date in dates { journal.append(decision(date, correction: 0.1), now: date, timeZone: paris) }
        // 12 novembre : seuls le 11 et le 12 restent dans le fichier vivant.
        XCTAssertEqual(journal.decisions.map(\.date), dates.suffix(4))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.filter { $0.hasPrefix("ghost-decisions-") }.count, 10)
        // Lecture par période : fichier vivant et archives réunis, dans l'ordre, sans doublon.
        let all = journal.decisions(from: at(0, 0, day: 1), to: at(0, 0, day: 13), timeZone: paris)
        XCTAssertEqual(all.map(\.date), dates)
        XCTAssertEqual(Set(all.map(\.sequence)).count, dates.count)
        XCTAssertEqual(journal.comparison(on: at(12, 0, day: 3), timeZone: paris).ghostUnits, 0.2, accuracy: 1e-9)
        // L'onglet lit aussi les archives, sans rien écrire.
        let (reader, readable) = GhostJournal.readOnly(fileURL: fileURL)
        XCTAssertTrue(readable)
        XCTAssertEqual(reader.decisions(from: at(0, 0, day: 1), to: at(0, 0, day: 13), timeZone: paris).count, 24)
        // Une décision recopiée dans le fichier vivant et dans l'archive (arrêt entre les deux écritures) ne
        // compte qu'une fois.
        let reopened = GhostJournal(fileURL: fileURL)
        XCTAssertEqual(reopened.decisions(from: at(0, 0, day: 1), to: at(0, 0, day: 13), timeZone: paris).count, 24)
    }

    func testDayFileUnreadableKeepsDecisionsLiveAtMostSevenDays() throws {
        let journal = GhostJournal(fileURL: fileURL)
        journal.append(decision(at(8, 0, day: 1), correction: 0.1), now: at(8, 0, day: 1), timeZone: paris)
        let blocked = directory.appendingPathComponent("ghost-decisions-2026-11-01.json")
        try Data("x".utf8).write(to: blocked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: blocked.path) }
        journal.append(decision(at(8, 0, day: 3)), now: at(8, 0, day: 3), timeZone: paris)
        XCTAssertEqual(journal.decisions.count, 2, "archive inaccessible : gardée dans le fichier vivant")
        journal.append(decision(at(8, 0, day: 9)), now: at(8, 0, day: 9), timeZone: paris)
        XCTAssertEqual(journal.decisions.map(\.date), [at(8, 0, day: 9)], "au-delà de 7 jours : retirée quand même")
        XCTAssertNil(journal.lastSaveError)
    }

    func testJournalURL() {
        XCTAssertTrue(GhostJournal.journalURL.path.hasSuffix("Library/Application Support/LoopV4/ghost-journal.json"),
                      GhostJournal.journalURL.path)
    }

    // MARK: - Robustesse du journal (revue)

    func testNonFiniteValuesAreSanitizedAndSaved() throws {
        let journal = GhostJournal(fileURL: fileURL)
        let bad = MealRecord(date: at(12, 0), carbs: .nan, moment: .lunch, id: "x")
        var d = GhostDecision(date: at(12, 15), correctionUnits: 0.4, mealUnits: 1, locks: [],
                              detectedMeal: nil, reason: "test", realBolusUnits: .infinity, glucose: .nan,
                              insulinOnBoard: .nan, enteredMeals: [bad])
        let saved = journal.append(d)
        XCTAssertNil(journal.lastSaveError)
        XCTAssertEqual(saved.insulinOnBoard, 0)
        XCTAssertEqual(saved.realBolusUnits, 0)
        XCTAssertNil(saved.glucose)
        XCTAssertEqual(saved.enteredMeals.first?.carbs, 0)
        // Données informatives seulement : les doses sont gardées.
        XCTAssertEqual(saved.totalUnits, 1.4, accuracy: 1e-9)
        let reopened = GhostJournal(fileURL: fileURL)
        XCTAssertEqual(reopened.decisions.count, 1)
        XCTAssertNil(reopened.unreadableSince)

        // Dose non finie : doses à 0, « donnée incohérente ».
        d.date = at(12, 20)
        d.mealUnits = .nan
        let zeroed = journal.append(d)
        XCTAssertEqual(zeroed.totalUnits, 0)
        XCTAssertTrue(zeroed.reason.contains("donnée incohérente"), zeroed.reason)
        // Épisode incohérent : arrêté, plus aucune dose possible.
        d.date = at(12, 25)
        d.mealUnits = 1
        d.episode = MealEpisode(moment: .lunch, dayKind: .workday, expectedStart: at(12, 30), estimatedBolus: .nan,
                                given: 1, riseConfirmedAt: nil, stopped: false, insufficientHistory: false,
                                anticipated: true)
        let stopped = journal.append(d)
        XCTAssertEqual(stopped.totalUnits, 0)
        XCTAssertEqual(stopped.episode?.stopped, true)
        XCTAssertEqual(GhostJournal(fileURL: fileURL).decisions.count, 3)
    }

    func testSaveFailureBlocksMealDosesFor6Hours() {
        let journal = GhostJournal(fileURL: fileURL)
        journal.encodeContent = { _ in throw CocoaError(.fileWriteUnknown) }
        let first = GhostEngine.run(input(at(12, 15)), journal: journal)
        XCTAssertEqual(first.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertNotNil(journal.lastSaveError)
        XCTAssertEqual(journal.unsavedSince, at(12, 15))
        // L'épisode reste en mémoire.
        XCTAssertEqual(journal.decisions.last?.episode?.given ?? 0, 1.5, accuracy: 1e-9)
        // Redémarrage pendant la panne : le marqueur à côté du journal garde le blocage.
        let restarted = GhostJournal(fileURL: fileURL)
        XCTAssertEqual(restarted.unsavedSince, at(12, 15))
        XCTAssertEqual(GhostEngine.decide(input(at(12, 20)), journal: restarted).mealUnits, 0)
        // Boucle suivante : aucune dose de repas, correction permise.
        // (Correction de Loop 2,5 U − 1,5 U simulés = 1 U → 0,4 U.)
        let next = GhostEngine.run(input(at(12, 20), loopCorrection: 2.5), journal: journal)
        XCTAssertEqual(next.mealUnits, 0)
        XCTAssertEqual(next.correctionUnits, 0.4, accuracy: 1e-9)
        XCTAssertTrue(next.reason.contains("journal non enregistré"), next.reason)
        // L'écriture revient : tout est enregistré, le blocage de 6 h aussi.
        journal.encodeContent = { try JSONEncoder().encode($0) }
        _ = GhostEngine.run(input(at(12, 25)), journal: journal)
        XCTAssertNil(journal.lastSaveError)
        let reopened = GhostJournal(fileURL: fileURL)
        XCTAssertEqual(reopened.decisions.count, 3)
        XCTAssertEqual(reopened.unsavedSince, at(12, 20))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ghost-journal.unsaved").path))
        // Après 6 h : de nouveau des doses de repas (dîner simulé ici par l'habitude de midi le lendemain).
        XCTAssertEqual(GhostEngine.decide(input(at(12, 15, day: 3)), journal: reopened).mealUnits, 1.5, accuracy: 1e-9)
    }

    func testUnreadableFileIsNotMovedAsideNorOverwritten() throws {
        let original = GhostJournal(fileURL: fileURL)
        original.append(decision(at(11, 0), correction: 0.5))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path) }
        let journal = GhostJournal(fileURL: fileURL, now: at(12, 0))
        XCTAssertEqual(journal.unreadableSince, at(12, 0))
        journal.append(decision(at(12, 5)))
        XCTAssertNotNil(journal.lastSaveError)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains { $0.contains("corrupt") }, "\(names)")
        // Fichier de nouveau lisible : l'historique est fusionné, rien n'est perdu.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        journal.append(decision(at(12, 10)))
        XCTAssertNil(journal.lastSaveError)
        XCTAssertEqual(GhostJournal(fileURL: fileURL).decisions.map(\.date), [at(11, 0), at(12, 5), at(12, 10)])
    }

    func testEpisodeFollowsAppendOrderWhenClockGoesBack() {
        let journal = GhostJournal(fileURL: fileURL)
        let e = MealEpisode(moment: .lunch, dayKind: .workday, expectedStart: at(12, 30), estimatedBolus: 5,
                            given: 1.5, riseConfirmedAt: nil, stopped: false, insufficientHistory: false,
                            anticipated: true)
        var first = decision(at(12, 20))
        first.episode = e
        journal.append(first)
        // L'horloge recule de 15 min ; entre-temps l'épisode a été arrêté.
        var stopped = e
        stopped.stopped = true
        var second = decision(at(12, 5))
        second.episode = stopped
        journal.append(second)
        XCTAssertEqual(journal.decisions.map(\.sequence), [0, 1])
        let d = GhostEngine.decide(input(at(12, 10)), journal: journal)
        XCTAssertEqual(d.mealUnits, 0)
        XCTAssertEqual(d.episode?.stopped, true)
        // L'ordre d'ajout survit à la relecture.
        XCTAssertEqual(GhostJournal(fileURL: fileURL).decisions.map(\.date), [at(12, 20), at(12, 5)])
    }

    func testFarFutureDecisionIgnoredForEpisodeAndPurge() {
        let journal = GhostJournal(fileURL: fileURL)
        GhostEngine.run(input(at(12, 15)), journal: journal)
        // Décision datée par erreur de 200 jours plus tard, sans épisode.
        journal.append(decision(at(12, 16).addingTimeInterval(200 * 86400)), now: at(12, 16))
        // Elle ne purge pas l'historique…
        XCTAssertEqual(journal.decisions.count, 2)
        // … et ne remplace pas l'épisode en cours : pas de second pré-bolus.
        let d = GhostEngine.decide(input(at(12, 20)), journal: journal)
        XCTAssertEqual(d.mealUnits, 0)
        XCTAssertEqual(d.episode?.given ?? 0, 1.5, accuracy: 1e-9)
        // Purge relative à l'heure donnée par l'appelant.
        journal.append(decision(at(12, 25)), now: at(12, 25).addingTimeInterval(121 * 86400))
        XCTAssertEqual(journal.decisions.map(\.date), [at(12, 16).addingTimeInterval(200 * 86400)],
                       "seule la décision datée après l'heure donnée reste")
    }

    func testCorrectedMealTimeCountsOnce() {
        let journal = GhostJournal(fileURL: fileURL)
        journal.append(decision(at(12, 35), entered: [MealRecord(date: at(12, 30), carbs: 55, moment: .lunch, id: "a")]))
        journal.append(decision(at(13, 5), entered: [MealRecord(date: at(13, 0), carbs: 60, moment: .lunch, id: "a")]))
        let c = journal.comparison(on: at(8, 0), timeZone: paris)
        XCTAssertEqual(c.mealsEntered, 1)
        XCTAssertEqual(c.detections.first?.entered.date, at(13, 0))
        XCTAssertEqual(c.detections.first?.entered.carbs, 60)
    }

    func testDeletedMealNotCounted() {
        let journal = GhostJournal(fileURL: fileURL)
        let kept = MealRecord(date: at(8, 0), carbs: 30, moment: .breakfast, id: "k")
        let deleted = MealRecord(date: at(12, 30), carbs: 55, moment: .lunch, id: "b")
        journal.append(decision(at(12, 35), entered: [kept, deleted]))
        // Instantané plus récent couvrant 12 h 30 sans « b » : supprimé. « k » (8 h) est hors de sa fenêtre
        // de 6 h : il reste.
        journal.append(decision(at(14, 30), entered: []))
        let c = journal.comparison(on: at(8, 0), timeZone: paris)
        XCTAssertEqual(c.mealsEntered, 1)
        XCTAssertEqual(c.detections.map(\.entered), [kept])
    }

    func testComparisonCountsValidationRequests() {
        let journal = GhostJournal(fileURL: fileURL)
        var d = decision(at(16, 0))
        d.needsValidation = true
        journal.append(d)
        XCTAssertEqual(journal.comparison(on: at(8, 0), timeZone: paris).validationsRequested, 1)
    }

    // MARK: - Comparaison du jour

    func testComparisonMatchesMeals() {
        let journal = GhostJournal(fileURL: fileURL)
        let lunch = MealRecord(date: at(12, 30), carbs: 55, moment: .lunch)
        journal.append(decision(at(12, 30), real: 4, locks: [.falling], entered: [lunch]))
        journal.append(decision(at(12, 45), meal: 1.5, locks: [.falling],
                                detected: DetectedMeal(start: at(12, 45), estimatedCarbs: 40,
                                                       insufficientHistory: false, knownMeals: 40),
                                entered: [lunch]))
        // Même épisode à 13 h 10 (moins de 90 min) : pas une seconde détection.
        journal.append(decision(at(13, 10), meal: 1,
                                detected: DetectedMeal(start: at(13, 10), estimatedCarbs: 40,
                                                       insufficientHistory: false, knownMeals: 40),
                                entered: [lunch]))
        // Détection à 16 h 30, aucun repas saisi dans ± 60 min.
        journal.append(decision(at(16, 30), correction: 0.5,
                                detected: DetectedMeal(start: at(16, 30), estimatedCarbs: 20,
                                                       insufficientHistory: false, knownMeals: 40)))
        // Dîner saisi, jamais détecté.
        let dinner = MealRecord(date: at(19, 30), carbs: 60, moment: .dinner)
        journal.append(decision(at(19, 35), real: 6, entered: [dinner]))
        // Un autre jour : ignoré.
        journal.append(decision(at(12, 0, day: 3), correction: 1, real: 9))

        let c = journal.comparison(on: at(8, 0), timeZone: paris)
        XCTAssertEqual(c.realUnits, 10, accuracy: 1e-9)
        XCTAssertEqual(c.ghostUnits, 3, accuracy: 1e-9)
        XCTAssertEqual(c.mealsEntered, 2)
        XCTAssertEqual(c.mealsDetected, 1)
        XCTAssertEqual(c.falseDetections, 1)
        XCTAssertEqual(c.lockCounts[.falling], 2)
        XCTAssertEqual(c.detections.count, 2)
        let matched = c.detections.first { $0.entered == lunch }
        XCTAssertEqual(matched?.delayMinutes ?? .nan, 15, accuracy: 1e-9)
        XCTAssertEqual(matched?.carbError ?? .nan, -15, accuracy: 1e-9)
        let missed = c.detections.first { $0.entered == dinner }
        XCTAssertNotNil(missed)
        XCTAssertNil(missed?.delayMinutes)
        XCTAssertNil(missed?.carbError)
    }
}
