import XCTest
@testable import LoopV4Kit

final class MealReviewTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    /// Prévision : pré-bolus à 12 h 15, repas prévu à 12 h 30, 50 g, pic attendu 180.
    private var forecast: MealForecast {
        MealForecast(createdAt: at(12, 15), moment: .lunch, expectedStart: at(12, 30), estimatedCarbs: 50,
                     plannedDoses: [PlannedDose(date: at(12, 15), units: 1.5), PlannedDose(date: at(12, 30), units: 2.5)],
                     expectedGlucose: [ExpectedGlucose(minutes: 30, mgdl: 140), ExpectedGlucose(minutes: 60, mgdl: 180),
                                       ExpectedGlucose(minutes: 120, mgdl: 160), ExpectedGlucose(minutes: 180, mgdl: 130)],
                     anticipated: true, algorithmVersion: 1)
    }

    /// Glycémie réelle : 110 jusqu'à 12 h 45, montée jusqu'à 245 à 13 h 45, puis redescente.
    private var actual: [GlucosePoint] {
        stride(from: 0.0, through: 300, by: 5).map { minutes in
            let date = at(12, 0).addingTimeInterval(minutes * 60)
            let value: Double
            switch minutes {
            case ..<45: value = 110
            case ..<105: value = 110 + (minutes - 45) * 135 / 60
            default: value = max(120, 245 - (minutes - 105) * 1)
            }
            return GlucosePoint(date: date, mgdl: value)
        }
    }

    func testReviewGaps() {
        let r = MealReview.review(forecast: forecast, actual: actual,
                                  enteredMeal: MealRecord(date: at(12, 45), carbs: 65, moment: .lunch),
                                  realDoses: [(at(12, 45), 6.5)], ghostDoses: [(at(12, 15), 1.5), (at(13, 0), 2)])
        XCTAssertEqual(r.plannedStart, at(12, 30))
        XCTAssertEqual(r.actualStart, at(12, 45))
        XCTAssertEqual(r.startDelayMinutes ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(r.plannedCarbs, 50)
        XCTAssertEqual(r.enteredCarbs, 65)
        XCTAssertEqual(r.carbError ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(r.plannedPeak ?? 0, 180, accuracy: 1e-9)
        XCTAssertEqual(r.actualPeak ?? 0, 245, accuracy: 1e-9)
        XCTAssertEqual(r.peakError ?? 0, 65, accuracy: 1e-9)
        XCTAssertEqual(r.riseStart, at(12, 45))
        XCTAssertEqual(r.realUnits, 6.5, accuracy: 1e-9)
        XCTAssertEqual(r.ghostUnits, 3.5, accuracy: 1e-9)
        XCTAssertEqual(r.plannedUnits, 4.0, accuracy: 1e-9)
        // Échéances : +30 (12 h 45) réel 110, +60 (13 h 15) réel 177,5.
        XCTAssertEqual(r.checkpoints.map(\.minutes), [30, 60, 120, 180])
        XCTAssertEqual(r.checkpoints[0].actual ?? 0, 110, accuracy: 1e-9)
        XCTAssertEqual(r.checkpoints[0].error ?? 0, -30, accuracy: 1e-9)
        XCTAssertEqual(r.checkpoints[1].actual ?? 0, 177.5, accuracy: 1e-9)
        XCTAssertTrue(r.analysis.contains("pic à 245 au lieu de 180 prévus"), r.analysis)
        XCTAssertTrue(r.analysis.contains("65 g"), r.analysis)
        XCTAssertTrue(r.analysis.contains("15 min"), r.analysis)
    }

    func testReviewWithoutEnteredMealUsesRiseStart() {
        let r = MealReview.review(forecast: forecast, actual: actual, enteredMeal: nil, realDoses: [], ghostDoses: [])
        XCTAssertNil(r.enteredCarbs)
        XCTAssertNil(r.carbError)
        XCTAssertEqual(r.actualStart, at(12, 45))
        XCTAssertTrue(r.analysis.contains("pré-bolus trop faible : pic à 245 au lieu de 180 prévus"), r.analysis)
    }

    func testReviewAccurateForecast() {
        let flat = stride(from: 0.0, through: 300, by: 5).map {
            GlucosePoint(date: at(12, 0).addingTimeInterval($0 * 60), mgdl: $0 == 75 ? 185 : 150)
        }
        let r = MealReview.review(forecast: forecast, actual: flat,
                                  enteredMeal: MealRecord(date: at(12, 30), carbs: 50, moment: .lunch),
                                  realDoses: [], ghostDoses: [])
        XCTAssertEqual(r.actualPeak ?? 0, 185, accuracy: 1e-9)
        XCTAssertTrue(r.analysis.contains("prévision juste"), r.analysis)
    }

    func testReviewIgnoresNonFiniteGlucoseAndReportsLow() {
        var points = actual
        points.append(GlucosePoint(date: at(13, 0), mgdl: .nan))
        points.append(GlucosePoint(date: at(15, 30), mgdl: 62))
        let r = MealReview.review(forecast: forecast, actual: points, enteredMeal: nil, realDoses: [], ghostDoses: [])
        XCTAssertEqual(r.actualPeak ?? 0, 245, accuracy: 1e-9)
        XCTAssertEqual(r.lowestAfter ?? 0, 62, accuracy: 1e-9)
        XCTAssertTrue(r.analysis.contains("hypo"), r.analysis)
    }

    // MARK: - Prévision enregistrée par le moteur

    private var lunchHistory: [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).map {
            MealRecord(date: cal.date(byAdding: .day, value: -$0, to: at(12, 30))!, carbs: 50, moment: .lunch, id: "id-\($0)")
        }
    }

    private func input(_ now: Date) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 200) }
        let future = stride(from: 5.0, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 200 + $0 / 6)
        }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: lunchHistory,
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future.map { GlucosePoint(date: $0.date, mgdl: 200) })
    }

    func testEngineRecordsForecastAtEpisodeStart() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MealReviewTests-\(UUID().uuidString)").appendingPathComponent("j.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let journal = GhostJournal(fileURL: url)
        let first = GhostEngine.run(input(at(12, 15)), journal: journal)
        let f = try XCTUnwrap(first.mealForecast)
        XCTAssertEqual(f.createdAt, at(12, 15))
        XCTAssertEqual(f.expectedStart, at(12, 30))
        XCTAssertEqual(f.moment, .lunch)
        XCTAssertEqual(f.estimatedCarbs, 25, accuracy: 1e-9)
        XCTAssertEqual(f.anticipated, true)
        XCTAssertEqual(f.algorithmVersion, 1)
        XCTAssertEqual(f.expectedGlucose.map(\.minutes), [30, 60, 120, 180])
        // Courbe attendue AVEC le repas : insuline seule de Loop (200) + 25 g × 20 / 5 absorbés linéairement sur 3 h
        // depuis 12 h 30 − effet des doses prévues du fantôme (1,5 U à 12 h 15, 2,5 U à 12 h 30).
        XCTAssertEqual(f.expectedIncludesMeal, true)
        let expected = [30.0, 60, 120, 180].map { m -> Double in
            let absorbed = min(1, max(0, (m - 15) / 180))
            let curve = input(at(12, 30)).curves.curve(at: at(12, 15))
            let first: Double = 1.5 * 20 * curve.cumulativeEffect(minutes: m)
            let second: Double = 2.5 * 20 * curve.cumulativeEffect(minutes: m - 15)
            let doses = first + second
            return 200 + 100 * absorbed - doses
        }
        for (got, want) in zip(f.expectedGlucose.map(\.mgdl), expected) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        XCTAssertGreaterThan(f.expectedGlucose[3].mgdl, f.expectedGlucose[0].mgdl, "le repas fait monter la courbe")
        // Pré-bolus 1,5 U maintenant, puis le reste jusqu'à 80 % de 5 U.
        XCTAssertEqual(f.plannedDoses.first?.units ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertEqual(f.plannedDoses.reduce(0) { $0 + $1.units }, 4.0, accuracy: 1e-9)
        // Boucle suivante : même épisode, pas de nouvelle prévision.
        XCTAssertNil(GhostEngine.run(input(at(12, 20)), journal: journal).mealForecast)
        // Relu depuis le disque ; les entrées sont dans le fichier du jour, pas dans le journal.
        let reopened = GhostJournal(fileURL: url)
        XCTAssertEqual(reopened.forecasts, [f])
        let journalText = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(journalText.contains("\"inputs\""), "le journal des décisions ne contient plus les entrées")
        XCTAssertFalse(journalText.contains("predictedInsulinOnly"))
        let dayFile = url.deletingLastPathComponent().appendingPathComponent("ghost-inputs-2026-11-02.jsonl")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dayFile.path))
        let replay = reopened.replayInputs()
        XCTAssertEqual(replay.unreadableDays, [])
        XCTAssertEqual(replay.inputs.count, 2)
        XCTAssertEqual(replay.inputs[0].meals.count, 40)
        XCTAssertEqual(replay.inputs[0].glucose, input(at(12, 15)).glucose)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MealReviewTests-\(UUID().uuidString)")
    }

    private func dayFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("ghost-inputs-") }.sorted()
    }

    func testInputFilesRotateAndOlderThan14DaysDeleted() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GhostInputStore(directory: dir)
        for back in [20, 15, 14, 1] { store.append(input(at(12, 15).addingTimeInterval(-Double(back) * 86400))) }
        store.append(input(at(12, 15)))
        store.append(input(at(12, 20)))
        XCTAssertEqual(dayFiles(dir), ["ghost-inputs-2026-10-19.jsonl", "ghost-inputs-2026-10-19.meals.json",
                                       "ghost-inputs-2026-11-01.jsonl", "ghost-inputs-2026-11-01.meals.json",
                                       "ghost-inputs-2026-11-02.jsonl", "ghost-inputs-2026-11-02.meals.json"])
        XCTAssertEqual(store.load().inputs.count, 4)
        // Changement de jour suivant : le 19 octobre (J − 14 le 2 novembre) part le 3 novembre.
        store.append(input(at(12, 15, day: 3)))
        XCTAssertFalse(dayFiles(dir).contains { $0.hasPrefix("ghost-inputs-2026-10-19") })
        XCTAssertEqual(dayFiles(dir).count, 6)
    }

    func testNonFiniteInputSkipped() {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = GhostJournal(fileURL: dir.appendingPathComponent("ghost-journal.json"))
        var broken = input(at(12, 15))
        broken.insulinOnBoard = .nan
        GhostEngine.run(broken, journal: journal)
        XCTAssertEqual(journal.decisions.count, 1)
        XCTAssertNil(journal.lastSaveError)
        XCTAssertEqual(journal.replayInputs().inputs.count, 0)
        GhostEngine.run(input(at(12, 20)), journal: journal)
        XCTAssertEqual(journal.replayInputs().inputs.count, 1)
    }

    func testCorruptDayFileSkippedAndNeverBlocksEngine() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{pas du json".utf8).write(to: dir.appendingPathComponent("ghost-inputs-2026-11-01.json"))
        let journal = GhostJournal(fileURL: dir.appendingPathComponent("ghost-journal.json"))
        let d = GhostEngine.run(input(at(12, 15)), journal: journal)
        XCTAssertEqual(d.mealUnits, 1.5, accuracy: 1e-9, "le moteur n'est pas bloqué")
        let loaded = journal.replayInputs()
        XCTAssertEqual(loaded.unreadableDays, ["2026-11-01"])
        XCTAssertEqual(loaded.inputs.count, 1)
        // Ligne coupée en fin de fichier (arrêt brutal pendant l'écriture) : terminée puis sautée, la suivante
        // reste lisible et rien n'est réécrit.
        try Data("{\"date\":8155".utf8).write(to: dir.appendingPathComponent("ghost-inputs-2026-11-03.jsonl"))
        GhostEngine.run(input(at(12, 15, day: 3)), journal: journal)
        let reloaded = journal.replayInputs()
        XCTAssertEqual(reloaded.unreadableDays, ["2026-11-01"])
        XCTAssertEqual(reloaded.inputs.map(\.date), [at(12, 15), at(12, 15, day: 3)])
        let text = try String(contentsOf: dir.appendingPathComponent("ghost-inputs-2026-11-03.jsonl"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("{\"date\":8155\n{"), "ancienne ligne gardée, nouvelle ligne à part")
    }

    func testOldJournalWithoutForecastOrInputsDecodes() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MealReviewTests-\(UUID().uuidString)").appendingPathComponent("j.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"decisions":[{"date":0,"correctionUnits":0,"mealUnits":0,"locks":[],"reason":"x","realBolusUnits":0,"insulinOnBoard":0}]}"#
        try Data(json.utf8).write(to: url)
        let journal = GhostJournal(fileURL: url, now: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(journal.decisions.count, 1)
        XCTAssertNil(journal.decisions[0].mealForecast)
        XCTAssertNil(journal.unreadableSince)
    }
}
