import XCTest
@testable import LoopV4Kit

/// Correctifs de la revue finale : notifications espacées (I1), journaux bornés en taille (I2), conversions sûres.
final class FinalReviewFixTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalReviewFixTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func at(_ hour: Int, _ minute: Int, day: Int = 15) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    /// Basale programmée 0,9 U/h, rien de temporaire en cours.
    private func proposal(_ rate: Double, at date: Date, locks: [SafetyLock] = []) -> TempBasalProposal {
        TempBasalProposal(date: date, rate: rate, scheduled: 0.9, glucose: 120, trend: "stable", current: 0.9,
                          locks: locks)
    }

    // MARK: - I1 : notifications espacées

    func testFirstProposalIsNotified() {
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0.45, at: at(14, 0)), lastNotified: nil, now: at(14, 0)))
    }

    func testSmallSuccessiveLowersAreNotNotifiedEveryLoop() {
        // 0,45 → 0,3 → 0,15 → 0 toutes les 5 min : une seule notification (moins de 30 min).
        let first = proposal(0.45, at: at(14, 0))
        for (i, rate) in [0.3, 0.15, 0].enumerated() {
            let now = at(14, 5 * (i + 1))
            XCTAssertFalse(ProposalPolicy.shouldNotify(proposal(rate, at: now), lastNotified: first, now: now), "\(rate)")
        }
    }

    func testLowerAfterThirtyMinutesNeedsAtLeastPointThreeDifference() {
        let first = proposal(0.45, at: at(14, 0))
        let now = at(14, 31)
        XCTAssertFalse(ProposalPolicy.shouldNotify(proposal(0.25, at: now), lastNotified: first, now: now),
                       "0,2 U/h d'écart seulement")
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0.15, at: now), lastNotified: first, now: now))
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0, at: now), lastNotified: first, now: now))
    }

    func testDirectionChangeIsNotifiedAtOnce() {
        let lower = proposal(0.45, at: at(14, 0))
        let now = at(14, 5)
        // Plus d'insuline que le débit en cours (hausse) juste après une baisse notifiée : notifiée.
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(1.5, at: now), lastNotified: lower, now: now))
        let raise = proposal(1.5, at: at(14, 0))
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0.4, at: now), lastNotified: raise, now: now))
        // Même sens (hausse), 5 min plus tard : non.
        XCTAssertFalse(ProposalPolicy.shouldNotify(proposal(1.8, at: now), lastNotified: raise, now: now))
        // Hausse après 30 min : notifiée (silencieuse).
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(1.8, at: at(14, 30)), lastNotified: raise, now: at(14, 30)))
    }

    func testNewLockIsNotifiedAtOnce() {
        let first = proposal(0.45, at: at(14, 0), locks: [.lowPrediction])
        let now = at(14, 5)
        XCTAssertFalse(ProposalPolicy.shouldNotify(proposal(0.4, at: now, locks: [.lowPrediction]),
                                                   lastNotified: first, now: now), "même verrou")
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0.4, at: now, locks: [.lowPrediction, .falling]),
                                                  lastNotified: first, now: now), "V3 apparaît")
        // Ancienne entrée du journal sans verrous : un verrou actif maintenant est nouveau.
        var old = proposal(0.45, at: at(14, 0))
        old.locks = nil
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0.4, at: now, locks: [.lowGlucose]), lastNotified: old, now: now))
    }

    func testClockGoingBackDoesNotSilenceForever() {
        let future = proposal(0.45, at: at(15, 0))
        let now = at(14, 0)
        XCTAssertTrue(ProposalPolicy.shouldNotify(proposal(0, at: now), lastNotified: future, now: now))
    }

    func testSoundOnlyForLowersAtNightOrPredictedUnderEighty() {
        let day = at(14, 0)
        let night = at(3, 0)
        let lower = proposal(0.4, at: day)
        XCTAssertFalse(ProposalPolicy.notificationHasSound(lower, predictedMinimum: 95, now: day, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.notificationHasSound(lower, predictedMinimum: 79, now: day, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.notificationHasSound(lower, predictedMinimum: 150, now: night, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.notificationHasSound(proposal(0, at: day), predictedMinimum: nil, now: day,
                                                          timeZone: paris), "prévision inconnue : son, dans le doute")
        // Plus d'insuline : jamais de son.
        XCTAssertFalse(ProposalPolicy.notificationHasSound(proposal(1.5, at: day), predictedMinimum: 60, now: night,
                                                           timeZone: paris))
        XCTAssertEqual(ProposalPolicy.predictedMinimum([GlucosePoint(date: day, mgdl: 120),
                                                        GlucosePoint(date: day, mgdl: .nan),
                                                        GlucosePoint(date: day, mgdl: 78)]), 78)
        XCTAssertNil(ProposalPolicy.predictedMinimum([]))
    }

    // MARK: - I2 : tailles bornées

    func testProposalLogKeepsAtMostTwoThousandEventsAndThirtyDays() throws {
        let url = directory.appendingPathComponent("temp-basal-proposals.json")
        let start = at(0, 0, day: 1)
        // Ancien fichier trop long (120 jours gardés avant) : un événement de 31 jours, puis 2 050 récents.
        var events = [ProposalEvent(date: start.addingTimeInterval(-31 * 86400), kind: .proposed,
                                    proposal: proposal(0.4, at: start))]
        for i in 0..<(ProposalLog.maxEvents + 50) {
            let date = start.addingTimeInterval(Double(i) * 60)
            events.append(.init(date: date, kind: .proposed, proposal: proposal(0.4, at: date)))
        }
        try JSONEncoder().encode(events).write(to: url)
        let log = ProposalLog(fileURL: url)
        XCTAssertEqual(log.events.count, ProposalLog.maxEvents, "à la lecture : les derniers seulement")
        let last = start.addingTimeInterval(Double(ProposalLog.maxEvents + 50) * 60)
        log.append(.init(date: last, kind: .proposed, proposal: proposal(0.4, at: last)))
        XCTAssertEqual(log.events.count, ProposalLog.maxEvents)
        XCTAssertEqual(ProposalLog(fileURL: url).events.count, ProposalLog.maxEvents)
        XCTAssertEqual(log.events.first?.date, start.addingTimeInterval(51 * 60))
        XCTAssertEqual(log.events.last?.date, last)
        // 30 jours : un événement plus ancien que 30 jours avant le dernier ajout part.
        let later = last.addingTimeInterval(31 * 86400)
        log.append(.init(date: later, kind: .proposed, proposal: proposal(0.4, at: later)))
        XCTAssertEqual(log.events.map(\.date), [later])
    }

    func testDebriefStoreIsCapped() {
        let store = DebriefStore(fileURL: directory.appendingPathComponent("debriefs.json"))
        let start = at(22, 0, day: 1)
        for i in 0..<(DebriefStore.maxRecords + 5) {
            store.append(DebriefRecord(day: "x", createdAt: start.addingTimeInterval(Double(i) * 60), source: .automatic,
                                       text: "t", proposals: []))
        }
        XCTAssertEqual(store.records.count, DebriefStore.maxRecords)
    }

    func testReplayInputsShareTheMealsArray() {
        // 180 repas sur les 60 jours précédents : toutes les entrées voient les mêmes.
        let meals = (0..<180).map { MealRecord(date: at(12, 0, day: 1).addingTimeInterval(-Double($0) * 86400 / 3),
                                                carbs: 40, moment: .lunch, id: "\($0)") }
        let inputs = (0..<200).map { i -> GhostInput in
            GhostInput(date: at(13, 0, day: 1).addingTimeInterval(Double(i) * 300), timeZone: paris, glucose: [],
                       predicted: [], insulinOnBoard: 0, loopCorrectionUnits: 0, sensorReliable: true,
                       pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: false,
                       lastAlcohol: nil, meals: [],
                       therapy: TherapyValues(sensitivity: 40, carbRatio: 10, target: 100, suspendThreshold: 70,
                                              maxBolus: 5),
                       realBolusUnits: 0)
        }
        let full = GhostInputStore.withMeals(inputs, meals: meals)
        XCTAssertEqual(full.count, 200)
        XCTAssertEqual(full[0].meals.count, 180)
        XCTAssertEqual(full[199].meals.count, 180)
        XCTAssertEqual(full[0].meals, meals.filter { $0.date <= inputs[0].date
            && $0.date >= inputs[0].date.addingTimeInterval(-90 * 86400) }.sorted { $0.date < $1.date })
        // Même tableau en mémoire (copie à l'écriture), pas 200 copies.
        let first = full[0].meals.withUnsafeBufferPointer { $0.baseAddress }
        let last = full[199].meals.withUnsafeBufferPointer { $0.baseAddress }
        XCTAssertEqual(first, last)
    }

    func testInputLinesAreAppendedWithGlucoseDeltasAndRebuiltExactly() throws {
        let store = GhostInputStore(directory: directory)
        func input(_ now: Date, skip: Date? = nil) -> GhostInput {
            let glucose = stride(from: 180.0, through: 0, by: -1).map { m -> GlucosePoint in
                let t = now.addingTimeInterval(-m * 60)
                return GlucosePoint(date: t, mgdl: 100 + t.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 50))
            }.filter { $0.date != skip }
            return GhostInput(date: now, timeZone: paris, glucose: glucose, predicted: [], insulinOnBoard: 0,
                              loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                              bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                              therapy: TherapyValues(sensitivity: 40, carbRatio: 10, target: 100,
                                                     suspendThreshold: 70, maxBolus: 5),
                              realBolusUnits: 0)
        }
        let originals = [input(at(12, 0)), input(at(12, 5)), input(at(12, 10)),
                         // Une mesure ancienne a disparu : ligne complète.
                         input(at(12, 15), skip: at(11, 0)), input(at(12, 20), skip: at(11, 0))]
        for i in originals { store.append(i) }
        let url = directory.appendingPathComponent("ghost-inputs-2026-06-15.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 5)
        XCTAssertLessThan(lines[1].count * 10, lines[0].count, "seules les 5 nouvelles mesures sont écrites")
        XCTAssertGreaterThan(lines[3].count, lines[1].count * 10, "fenêtre différente : ligne complète")
        XCTAssertEqual(store.load().inputs.map(\.glucose), originals.map(\.glucose))
    }

    func testReplayJournalKeepsOnlyADay() {
        let journal = GhostJournal.inMemory(keepingHours: 24)
        for h in 0..<72 {
            let date = at(0, 0, day: 1).addingTimeInterval(Double(h) * 3600)
            journal.append(GhostDecision(date: date, correctionUnits: 0, mealUnits: 0, locks: [], detectedMeal: nil,
                                         reason: "", realBolusUnits: 0, glucose: 100, insulinOnBoard: 0))
        }
        XCTAssertEqual(journal.decisions.count, 25)
    }

    // MARK: - Mineur 1 : conversions sûres sur fichiers corrompus

    func testSafeNumbers() {
        XCTAssertNil(SafeNumbers.int(.infinity))
        XCTAssertNil(SafeNumbers.int(.nan))
        XCTAssertNil(SafeNumbers.int(1e300))
        XCTAssertEqual(SafeNumbers.int(-12.7), -12)
        XCTAssertEqual(SafeNumbers.rounded(12.5), 13)
        XCTAssertEqual(SafeNumbers.text(.infinity), "?")
        XCTAssertEqual(MealReview.number(.infinity), "?")
        XCTAssertEqual(MealReview.number(1e300), "?")
        XCTAssertEqual(MealReview.number(.nan), "?")
        XCTAssertEqual(MealReview.number(2.25), "2,3")
        XCTAssertEqual(MealReview.number(80), "80")
    }

    func testCorruptButDecodableProposalFileNeverCrashes() throws {
        // Glycémie et durée énormes, date très lointaine : décodables, jamais converties telles quelles.
        let id = UUID().uuidString
        let json = #"[{"date":1e300,"kind":"proposed","proposal":{"id":"\#(id)","date":1e300,"rate":0.4,"#
            + #""scheduled":0.9,"duration":1e300,"glucose":1e300,"trend":"stable"}}]"#
        let url = directory.appendingPathComponent("temp-basal-proposals.json")
        try Data(json.utf8).write(to: url)
        let log = ProposalLog(fileURL: url)
        let p = try XCTUnwrap(log.latestProposal)
        XCTAssertEqual(p.message, "Basale temporaire proposée : 0,4 U/h pendant ? min (glycémie inconnue, stable)")
        // Fichier illisible puis événement daté de très loin : la copie de côté ne plante pas non plus.
        try Data("{pas du json".utf8).write(to: url)
        let broken = ProposalLog(fileURL: url)
        broken.append(.init(date: Date(timeIntervalSinceReferenceDate: 1e300), kind: .proposed,
                            proposal: proposal(0.4, at: at(14, 0))))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("temp-basal-proposals.illisible-") }, "\(names)")
    }

    func testCorruptDebriefFileWithFarDateNeverCrashes() throws {
        let url = directory.appendingPathComponent("debriefs.json")
        try Data("{pas du json".utf8).write(to: url)
        let store = DebriefStore(fileURL: url)
        store.append(DebriefRecord(day: "2026-06-15", createdAt: Date(timeIntervalSinceReferenceDate: 1e300),
                                   source: .automatic, text: "t", proposals: []))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("debriefs.illisible-") }, "\(names)")
    }
}
