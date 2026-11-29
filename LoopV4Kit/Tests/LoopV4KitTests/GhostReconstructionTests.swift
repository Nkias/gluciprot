import XCTest
@testable import LoopV4Kit
#if canImport(Darwin)
import Darwin
#endif

/// Reconstitution des 14 jours d'avant la première décision en direct.
final class GhostReconstructionTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconstitution-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: - Données de test

    /// Installation le 2 novembre 2026 à 0 h 35 (heure de Paris), comme chez André.
    private var anchor: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 0, minute: 35))!
    }

    private let therapy = TherapyValues(sensitivity: 40, carbRatio: 10, target: 110, suspendThreshold: 80, maxBolus: 6)

    /// 16 jours : trois repas par jour (heures et glucides qui varient), glycémie qui monte après chaque repas,
    /// bolus de Gluciprote ; Loop n'a que les 7 derniers jours (doses, basales temporaires, glucides).
    private func history(days: Int = 16) -> ReconstructionHistory {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let start = cal.startOfDay(for: anchor.addingTimeInterval(-Double(days) * 86400))
        var meals: [MealRecord] = []
        var boluses: [PlannedDose] = []
        for day in 0...days {
            let d = cal.date(byAdding: .day, value: day, to: start)!
            let weekend = DayKind.of(d.addingTimeInterval(12 * 3600), timeZone: paris) == .weekend
            let jitter = Double((day * 7) % 25) - 12
            for (hour, minute, carbs, moment) in [(weekend ? 9 : 7, 30, 45.0, MealMoment.breakfast),
                                                  (12, 30, 65.0, .lunch), (19, 45, 75.0, .dinner)] {
                let date = cal.date(bySettingHour: hour, minute: minute, second: 0, of: d)!
                    .addingTimeInterval(jitter * 60)
                let grams = carbs + Double((day * 13) % 20) - 10
                meals.append(MealRecord(date: date, carbs: grams, moment: moment, id: "repas-\(day)-\(moment.rawValue)"))
                boluses.append(PlannedDose(date: date, units: grams / 10))
            }
        }
        meals = meals.filter { $0.date < anchor }
        boluses = boluses.filter { $0.date < anchor }
        // Glycémie : 115 + montée de chaque repas (pic vers +75 min, retour en 4 h) + petite oscillation.
        var glucose: [GlucosePoint] = []
        var t = start
        while t < anchor {
            var g = 150 + 15 * sin(t.timeIntervalSinceReferenceDate / 9000)
            for m in meals {
                let minutes = t.timeIntervalSince(m.date) / 60
                if minutes > 0 && minutes < 240 { g += m.carbs * 1.3 * sin(Double.pi * minutes / 240) }
            }
            glucose.append(GlucosePoint(date: t, mgdl: g))
            t = t.addingTimeInterval(300)
        }
        // Loop ne garde que 7 jours : doses de pompe (bolus + basales temporaires) et glucides.
        let loopStart = anchor.addingTimeInterval(-7 * 86400)
        var insulin = boluses.filter { $0.date >= loopStart }
            .map { PastInsulinDelivery(start: $0.date, end: $0.date, units: $0.units, isBolus: true) }
        var b = loopStart
        while b < anchor {
            insulin.append(PastInsulinDelivery(start: b, end: b.addingTimeInterval(1800), units: -0.25, isBolus: false))
            b = b.addingTimeInterval(4 * 3600)
        }
        let loopCarbs = meals.filter { $0.date >= loopStart }.map { CarbIntake(date: $0.date, grams: $0.carbs) }
        let schedule = TherapySchedule.sampling(timeZone: paris, day: anchor) { _ in therapy }
        return ReconstructionHistory(
            glucose: ReconstructionHistory.mergeGlucose(loop: glucose.filter { $0.date >= loopStart },
                                                        gluciprote: glucose),
            insulin: ReconstructionHistory.mergeInsulin(loop: insulin, gluciproteBoluses: boluses),
            carbs: ReconstructionHistory.mergeCarbs(loop: loopCarbs, meals: meals),
            meals: meals, alcohol: [], therapy: schedule, vacations: [], timeZone: paris,
            doseCoverageStart: loopStart, insulinCurves: .recordedBeforeV42)
    }

    /// Journal sur le disque avec la première décision en direct à l'ancrage (l'installation).
    private func liveJournal() -> GhostJournal {
        let journal = GhostJournal(fileURL: directory.appendingPathComponent("ghost-journal.json"), now: anchor)
        journal.append(GhostDecision(date: anchor, correctionUnits: 0, mealUnits: 0, locks: [.night],
                                     detectedMeal: nil, reason: "première boucle en direct", realBolusUnits: 0,
                                     glucose: 120, insulinOnBoard: 0),
                       now: anchor, timeZone: paris)
        return journal
    }

    /// Fantôme continu : les mêmes pas, un seul journal en mémoire, du début à la fin.
    private func continuousRun(_ builder: ReconstructionInputBuilder) -> [GhostDecision] {
        let journal = GhostJournal.inMemory()
        var all: [GhostDecision] = []
        let steps = GhostReconstruction.days * GhostReconstruction.stepsPerDay
        for k in stride(from: steps, through: 1, by: -1) {
            let date = anchor.addingTimeInterval(-Double(k) * 300)
            let previous = journal.decisions.last.map(\.date).flatMap { $0 < date ? $0 : nil }
            guard let input = builder.input(at: date, previous: previous) else { continue }
            all.append(GhostEngine.run(input, journal: journal, settings: .default, mode: .ghost))
        }
        return all
    }

    private func normalized(_ decisions: [GhostDecision]) -> [GhostDecision] {
        decisions.map { d in
            var copy = d
            copy.sequence = 0
            copy.reconstructed = false
            return copy
        }
    }

    private func reconstructed(_ journal: GhostJournal) -> [GhostDecision] {
        journal.decisions(from: anchor.addingTimeInterval(-15 * 86400), to: anchor, timeZone: paris)
            .filter(\.reconstructed)
    }

    // MARK: - Tests

    func testRebuildMatchesContinuousGhostEvenWhenInterrupted() throws {
        let builder = ReconstructionInputBuilder(history())
        let expected = continuousRun(builder)
        XCTAssertGreaterThan(expected.count, 4000)
        XCTAssertGreaterThan(expected.filter { $0.totalUnits > 0 }.count, 10, "le fantôme dose")
        XCTAssertGreaterThan(expected.filter { $0.detectedMeal != nil }.count, 3, "le fantôme repère des repas")

        let journal = liveJournal()
        // Première session : 5 jours, puis l'app est tuée.
        let first = GhostReconstruction(journal: journal)
        XCTAssertNotNil(first.prepare(now: anchor, timeZone: paris))
        for _ in 0..<5 { first.runNextDay(builder: builder, settings: { _ in .default }, now: anchor) }
        XCTAssertEqual(first.state?.completedDays, 5)
        XCTAssertEqual(first.state?.progressText, "Reconstitution : 5/14 jours")
        // Relance : nouvel objet, nouveau journal ouvert sur le même dossier ; reprise au jour 6.
        let reopened = GhostJournal(fileURL: journal.fileURL, now: anchor)
        let second = GhostReconstruction(journal: reopened)
        XCTAssertEqual(second.prepare(now: anchor, timeZone: paris)?.completedDays, 5)
        while let s = second.runNextDay(builder: builder, settings: { _ in .default }, now: anchor), !s.finished {}
        XCTAssertEqual(second.state?.finished, true)

        let rebuilt = reconstructed(reopened)
        XCTAssertEqual(rebuilt.count, expected.count)
        XCTAssertEqual(normalized(rebuilt), normalized(expected), "mêmes décisions qu'un fantôme continu")
    }

    func testReconstructedDecisionsAreFlaggedNumberedAndOutOfTheLiveFile() throws {
        let journal = liveJournal()
        let builder = ReconstructionInputBuilder(history())
        let r = GhostReconstruction(journal: journal)
        XCTAssertNotNil(r.prepare(now: anchor, timeZone: paris))
        while let s = r.runNextDay(builder: builder, settings: { _ in .default }, now: anchor), !s.finished {}

        let rebuilt = reconstructed(journal)
        XCTAssertTrue(rebuilt.allSatisfy { $0.sequence < 0 }, "numéros négatifs, jamais ceux du direct")
        XCTAssertEqual(Set(rebuilt.map(\.sequence)).count, rebuilt.count)
        XCTAssertEqual(rebuilt.map(\.sequence), rebuilt.map(\.sequence).sorted(), "ordre chronologique")
        XCTAssertEqual(rebuilt.first?.date, anchor.addingTimeInterval(-14 * 86400))
        XCTAssertEqual(rebuilt.last?.date, anchor.addingTimeInterval(-300))
        XCTAssertTrue(rebuilt.allSatisfy { $0.reason.contains(ReconstructionInputBuilder.note) })
        // Nuit 0 h – 6 h : verrou V9, jamais de dose (mêmes verrous qu'en direct).
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let night = rebuilt.filter { cal.component(.hour, from: $0.date) < 6 }
        XCTAssertFalse(night.isEmpty)
        XCTAssertTrue(night.allSatisfy { $0.locks.contains(.night) && $0.totalUnits == 0 })
        // Le fichier vivant ne contient que la décision en direct.
        let live = try JSONDecoder().decode(GhostJournal.FileContent.self,
                                            from: Data(contentsOf: journal.fileURL))
        XCTAssertEqual(live.decisions.count, 1)
        XCTAssertFalse(live.decisions[0].reconstructed)
        XCTAssertFalse(String(decoding: try Data(contentsOf: journal.fileURL), as: UTF8.self).contains("reconstructed"),
                       "drapeau absent des décisions prises en direct")
        // Rien d'autre n'est écrit : ni proposition de basale, ni débrief, ni entrée de boucle.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for name in files {
            XCTAssertTrue(name == "ghost-journal.json" || name == GhostReconstruction.fileName
                          || (name.hasPrefix("ghost-decisions-") && name.hasSuffix(".json")), name)
        }
        // Taille des fichiers par jour : dans la limite d'un jour archivé (environ 150 Ko, 400 Ko au plus).
        for name in files where name.hasPrefix("ghost-decisions-") {
            let size = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size] as? Int ?? 0
            XCTAssertLessThan(size, 400_000, name)
        }
        // Onglet et débrief : le jour est marqué, ses statistiques le disent.
        let (readOnly, _) = GhostJournal.readOnly(fileURL: journal.fileURL)
        let day = anchor.addingTimeInterval(-3 * 86400)
        let report = GhostDayReport.build(journal: readOnly, proposals: [], day: day, timeZone: paris)
        XCTAssertEqual(report.reconstructionLabel, "Reconstitué")
        XCTAssertEqual(GhostDayReport.build(journal: readOnly, proposals: [], day: anchor, timeZone: paris)
            .reconstructionLabel, "Reconstitué en partie", "jour de l'installation : 0 h – 0 h 35 reconstitué")
        let request = GhostDebriefService(directory: directory).request(day: day, timeZone: paris, journal: readOnly)
        XCTAssertTrue(request.user.contains("Boucles reconstituées après coup"), request.user.prefix(800).description)
        let export = GhostDebriefService(directory: directory).exportMarkdown(day: day, timeZone: paris,
                                                                              journal: readOnly, proposals: [])
        XCTAssertTrue(export.contains("\"reconstructedLoops\""))
        XCTAssertTrue(GhostDebriefService(directory: directory).debriefs.records.isEmpty, "aucun débrief envoyé")
    }

    func testLiveGhostIgnoresReconstructedDecisions() throws {
        let journal = liveJournal()
        let h = history()
        let builder = ReconstructionInputBuilder(h)
        let r = GhostReconstruction(journal: journal)
        XCTAssertNotNil(r.prepare(now: anchor, timeZone: paris))
        while let s = r.runNextDay(builder: builder, settings: { _ in .default }, now: anchor), !s.finished {}

        // Boucle en direct juste après l'installation, puis à l'heure d'un repas : même décision qu'avec un
        // journal vide (le direct repart de zéro).
        let empty = liveJournalCopyWithoutReconstruction()
        for offset in [5.0, 60 * 7.0 + 25] {
            let date = anchor.addingTimeInterval(offset * 60)
            guard var input = ReconstructionInputBuilder(extended(h, until: date)).input(at: date, previous: nil) else {
                return XCTFail("entrée")
            }
            input.notes = nil
            XCTAssertEqual(GhostEngine.decide(input, journal: journal, mode: .ghost),
                           GhostEngine.decide(input, journal: empty, mode: .ghost))
        }
        // Même si une décision reconstituée avec un pré-bolus et un épisode se trouvait dans le journal lu par le
        // moteur, elle ne compterait pas : ni insuline active, ni règle des 6 h, ni épisode.
        let poisoned = GhostJournal.inMemory()
        var fake = GhostDecision(date: anchor.addingTimeInterval(-600), correctionUnits: 1.5, mealUnits: 2,
                                 locks: [], detectedMeal: nil, reason: "reconstitué", realBolusUnits: 0,
                                 glucose: 150, insulinOnBoard: 0,
                                 episode: MealEpisode(moment: .lunch, dayKind: .workday, expectedStart: anchor,
                                                      estimatedBolus: 6, given: 2, riseConfirmedAt: nil,
                                                      stopped: false, insufficientHistory: false,
                                                      anticipated: true))
        fake.reconstructed = true
        poisoned.load(GhostJournal.FileContent(nextSequence: 1, decisions: [fake]))
        guard let input = builder.input(at: anchor.addingTimeInterval(-300), previous: nil) else { return XCTFail() }
        XCTAssertEqual(GhostEngine.decide(input, journal: poisoned, mode: .ghost),
                       GhostEngine.decide(input, journal: GhostJournal.inMemory(), mode: .ghost))
        XCTAssertEqual(GhostEngine.decide(input, journal: poisoned, mode: .live),
                       GhostEngine.decide(input, journal: GhostJournal.inMemory(), mode: .live))
    }

    /// Journal du direct sans aucune reconstitution (autre dossier).
    private func liveJournalCopyWithoutReconstruction() -> GhostJournal {
        let other = directory.appendingPathComponent("sans", isDirectory: true)
        let journal = GhostJournal(fileURL: other.appendingPathComponent("ghost-journal.json"), now: anchor)
        journal.append(GhostDecision(date: anchor, correctionUnits: 0, mealUnits: 0, locks: [.night],
                                     detectedMeal: nil, reason: "première boucle en direct", realBolusUnits: 0,
                                     glucose: 120, insulinOnBoard: 0),
                       now: anchor, timeZone: paris)
        return journal
    }

    /// Glycémies prolongées après l'ancrage (boucles en direct du test).
    private func extended(_ h: ReconstructionHistory, until end: Date) -> ReconstructionHistory {
        var copy = h
        var t = anchor
        while t <= end {
            copy.glucose.append(GlucosePoint(date: t, mgdl: 130))
            t = t.addingTimeInterval(300)
        }
        return copy
    }

    func testResumesAndRedoesAMissingDay() throws {
        let journal = liveJournal()
        let builder = ReconstructionInputBuilder(history())
        let r = GhostReconstruction(journal: journal)
        XCTAssertNil(GhostReconstruction(journal: GhostJournal(
            fileURL: directory.appendingPathComponent("vide/ghost-journal.json"), now: anchor))
            .prepare(now: anchor, timeZone: paris), "rien avant la première boucle en direct")
        XCTAssertNotNil(r.prepare(now: anchor, timeZone: paris))
        while let s = r.runNextDay(builder: builder, settings: { _ in .default }, now: anchor), !s.finished {}
        let before = reconstructed(journal)
        // Terminé : rien à refaire.
        XCTAssertEqual(r.prepare(now: anchor, timeZone: paris)?.finished, true)
        XCTAssertNil(r.runNextDay(builder: builder, settings: { _ in .default }, now: anchor).flatMap { $0.finished ? nil : $0 })

        // Un fichier de jour disparaît : la reconstitution rouvre à ce jour et refait la suite sans doublon.
        let missing = GhostInputStore.dayName(anchor.addingTimeInterval(-6 * 86400), timeZone: paris)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("ghost-decisions-\(missing).json"))
        let reopened = GhostReconstruction(journal: GhostJournal(fileURL: journal.fileURL, now: anchor))
        let state = try XCTUnwrap(reopened.prepare(now: anchor, timeZone: paris))
        XCTAssertFalse(state.finished)
        XCTAssertLessThan(state.completedDays, 14)
        while let s = reopened.runNextDay(builder: builder, settings: { _ in .default }, now: anchor), !s.finished {}
        let after = reconstructed(GhostJournal(fileURL: journal.fileURL, now: anchor))
        XCTAssertEqual(normalized(after), normalized(before))
        XCTAssertEqual(after.map(\.sequence), before.map(\.sequence))
    }

    func testSummaryKeepsTheReconstructedCount() {
        var d = GhostDecision(date: anchor, correctionUnits: 0, mealUnits: 0, locks: [], detectedMeal: nil,
                              reason: "", realBolusUnits: 0, glucose: 100, insulinOnBoard: 0)
        d.reconstructed = true
        let live = GhostDecision(date: anchor.addingTimeInterval(300), correctionUnits: 0, mealUnits: 0, locks: [],
                                 detectedMeal: nil, reason: "", realBolusUnits: 0, glucose: 100, insulinOnBoard: 0)
        let s = GhostDaySummary.make(day: "2026-11-02", ofDay: [d, live], neighbours: [d, live],
                                     start: anchor.addingTimeInterval(-3600), end: anchor.addingTimeInterval(86400))
        XCTAssertEqual(s.reconstructedDecisions, 1)
        XCTAssertNil(GhostDaySummary.make(day: "2026-11-02", ofDay: [live], neighbours: [live], start: anchor,
                                          end: anchor.addingTimeInterval(86400)).reconstructedDecisions)
    }

    func testOldDecisionsDecodeAsLive() throws {
        let json = #"{"date":0,"correctionUnits":0,"mealUnits":0,"locks":[],"reason":"","realBolusUnits":0,"insulinOnBoard":0}"#
        let d = try JSONDecoder().decode(GhostDecision.self, from: Data(json.utf8))
        XCTAssertFalse(d.reconstructed)
        var flagged = d
        flagged.reconstructed = true
        let back = try JSONDecoder().decode(GhostDecision.self, from: JSONEncoder().encode(flagged))
        XCTAssertTrue(back.reconstructed)
    }

    func testMergesDoNotDoubleCount() {
        let t = anchor
        let glucose = ReconstructionHistory.mergeGlucose(
            loop: [GlucosePoint(date: t, mgdl: 100)],
            gluciprote: [GlucosePoint(date: t.addingTimeInterval(120), mgdl: 101),
                         GlucosePoint(date: t.addingTimeInterval(-3600), mgdl: 90)])
        XCTAssertEqual(glucose.map(\.mgdl), [90, 100])
        let insulin = ReconstructionHistory.mergeInsulin(
            loop: [PastInsulinDelivery(start: t, end: t, units: 3, isBolus: true)],
            gluciproteBoluses: [PlannedDose(date: t, units: 3), PlannedDose(date: t.addingTimeInterval(-86400), units: 2)])
        XCTAssertEqual(insulin.map(\.units), [2, 3], "bolus de Gluciprote seulement avant les doses de Loop")
        let carbs = ReconstructionHistory.mergeCarbs(
            loop: [CarbIntake(date: t, grams: 60)],
            meals: [MealRecord(date: t.addingTimeInterval(600), carbs: 55, moment: .lunch),
                    MealRecord(date: t.addingTimeInterval(4 * 3600), carbs: 20, moment: .afternoonSnack)])
        XCTAssertEqual(carbs.map(\.grams), [60, 20])
    }

    func testSettingsInForceAtEachStep() {
        let url = directory.appendingPathComponent("algorithm-settings.json")
        let store = AlgorithmSettingsStore(fileURL: url)
        let timeline = store.settingsTimeline()
        XCTAssertEqual(timeline(anchor), .default, "aucune version adoptée : réglages d'origine")
    }

    func testDebriefPrintsExactSettings() {
        let settings = AlgorithmSettings(version: 2, preBolusShare: 0.35, carbPercentile: 0.275)
        let stats = DebriefStats(day: anchor, timeZone: paris,
                                 today: DailyDebrief.local(day: anchor, journal: .inMemory(), reviews: [],
                                                           timeZone: paris).today,
                                 week: DailyDebrief.local(day: anchor, journal: .inMemory(), reviews: [],
                                                          timeZone: paris).week, decisions: [])
        let report = DailyDebrief.claudeRequest(stats: stats, reviews: [], settings: settings,
                                                history: [.default, settings]).user
        XCTAssertTrue(report.contains("- preBolusShare = 0,35 "), report)
        XCTAssertFalse(report.contains("- preBolusShare = 0,4 "))
        XCTAssertTrue(report.contains("- carbPercentile = 0,275 "))
        XCTAssertTrue(report.contains("version 2 : preBolusShare = 0,35, carbPercentile = 0,275"))
        XCTAssertEqual(DailyDebrief.exact(15), "15")
        XCTAssertEqual(DailyDebrief.exact(1.5), "1,5")
        XCTAssertEqual(DailyDebrief.exact(-12.5), "-12,5")
        // « from » recopié depuis le rapport : accepté par les bornes (0,35 exact).
        let (_, rejected) = AlgorithmSettings.applying(
            [SettingChange(parameter: "preBolusShare", from: 0.35, to: 0.4, reason: "")], to: settings)
        XCTAssertTrue(rejected.isEmpty)
    }

    /// Mesure : 14 jours sur Mac (build de débogage), temps et mémoire.
    func testMeasuresFourteenDays() throws {
        let journal = liveJournal()
        let builder = ReconstructionInputBuilder(history())
        let r = GhostReconstruction(journal: journal)
        XCTAssertNotNil(r.prepare(now: anchor, timeZone: paris))
        let startMemory = residentMegabytes()
        var peak = startMemory
        var slowest = 0.0
        let start = Date()
        while true {
            let dayStart = Date()
            guard let s = r.runNextDay(builder: builder, settings: { _ in .default }, now: anchor) else { break }
            slowest = max(slowest, Date().timeIntervalSince(dayStart))
            peak = max(peak, residentMegabytes())
            if s.finished { break }
        }
        let total = Date().timeIntervalSince(start)
        print("RECONSTITUTION : 14 jours en \(String(format: "%.2f", total)) s (jour le plus long "
              + "\(String(format: "%.2f", slowest)) s), mémoire résidente \(String(format: "%.0f", startMemory)) → "
              + "pic \(String(format: "%.0f", peak)) Mo")
        XCTAssertEqual(r.state?.finished, true)
        XCTAssertLessThan(peak - startMemory, 200, "mémoire bornée")
        let sizes = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("ghost-decisions-") }
            .map { (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent($0).path)[.size] as? Int) ?? 0 }
        print("RECONSTITUTION : \(sizes.count) fichiers de jour, le plus gros \((sizes.max() ?? 0) / 1024) Ko")
    }

    private func residentMegabytes() -> Double {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
        #else
        return 0
        #endif
    }
}
