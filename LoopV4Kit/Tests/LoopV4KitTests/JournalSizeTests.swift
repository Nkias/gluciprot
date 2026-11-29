import XCTest
@testable import LoopV4Kit

/// Mesure des fichiers de Loop v4 sur 120 jours simulés (revue finale, I2) : une boucle toutes les 5 min avec le
/// vrai moteur, glycémie à la minute, 6 repas par jour, une proposition de basale notifiée toutes les 30 min (le
/// maximum permis par I1). Ignoré sauf si `LOOPV4_MESURE_TAILLES` est défini (quelques minutes) ;
/// `LOOPV4_MESURE_JOURS` change la durée. Écrit le bilan dans la console.
final class JournalSizeTests: XCTestCase {
    func testMeasureFileSizesOver120Days() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LOOPV4_MESURE_TAILLES"] != nil else { throw XCTSkip("LOOPV4_MESURE_TAILLES non défini") }
        let days = Int(env["LOOPV4_MESURE_JOURS"] ?? "") ?? 120
        let paris = TimeZone(identifier: "Europe/Paris")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LoopV4-tailles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let journal = GhostJournal(fileURL: dir.appendingPathComponent("ghost-journal.json"))
        let proposals = ProposalLog(fileURL: dir.appendingPathComponent("temp-basal-proposals.json"))

        let start = cal.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 0, minute: 0))!
        let mealTimes: [(Int, Int, MealMoment, Double)] = [(7, 30, .breakfast, 45), (10, 30, .morningSnack, 15),
                                                           (12, 30, .lunch, 70), (16, 30, .afternoonSnack, 20),
                                                           (19, 45, .dinner, 75), (22, 0, .eveningSnack, 10)]
        var meals: [MealRecord] = []
        for d in -90..<days {
            let day = cal.date(byAdding: .day, value: d, to: start)!
            for (h, m, moment, carbs) in mealTimes {
                meals.append(MealRecord(date: cal.date(bySettingHour: h, minute: m, second: 0, of: day)!,
                                        carbs: carbs, moment: moment, id: UUID().uuidString))
            }
        }
        func glucose(at t: Date) -> Double {
            let minutes = t.timeIntervalSince(start) / 60
            return 140 + 50 * sin(minutes / 240) + 10 * sin(minutes / 17)
        }
        let therapy = TherapyValues(sensitivity: 40, carbRatio: 8, target: 110, suspendThreshold: 80, maxBolus: 8)
        var maxLive = 0, maxWrittenPerLoop = 0, maxProposals = 0
        var previousSizes: [String: Int] = [:]
        let clock = Date()
        let loops = days * 288
        for i in 0..<loops {
            let now = start.addingTimeInterval(Double(i) * 300)
            let past = stride(from: 180.0, through: 0, by: -1).map {
                GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: glucose(at: now.addingTimeInterval(-$0 * 60)))
            }
            let future = stride(from: 5.0, through: 360, by: 5).map {
                GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: glucose(at: now.addingTimeInterval($0 * 60)))
            }
            let input = GhostInput(
                date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1.5,
                loopCorrectionUnits: 0.3, sensorReliable: true, pumpReachable: true, reservoir: 100,
                bolusInProgress: false, activityActive: false, lastAlcohol: nil,
                meals: meals.filter { $0.date <= now && $0.date >= now.addingTimeInterval(-90 * 86400) },
                therapy: therapy, realBolusUnits: i % 36 == 0 ? 4 : 0, predictedInsulinOnly: future,
                notes: ["pompe simulée"], vacations: [])
            GhostEngine.run(input, journal: journal, mode: .ghost)
            if i % 6 == 0 {
                let p = TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: 120, trend: "stable",
                                          current: 0.9, locks: [])
                proposals.append(ProposalEvent(date: now, kind: .proposed, proposal: p))
                proposals.append(ProposalEvent(date: now.addingTimeInterval(600), kind: .expired, proposal: p,
                                               detail: "sans réponse"))
            }
            // Octets réécrits à cette boucle : fichiers dont la taille ou la date a changé (réécrits en entier),
            // sauf le fichier des entrées, auquel une ligne est ajoutée.
            let sizes = Self.sizes(dir)
            var written = 0
            for (name, size) in sizes where previousSizes[name] != size {
                written += name.hasSuffix(".jsonl") ? size - (previousSizes[name] ?? 0) : size
            }
            maxWrittenPerLoop = max(maxWrittenPerLoop, written)
            maxLive = max(maxLive, sizes["ghost-journal.json"] ?? 0)
            maxProposals = max(maxProposals, sizes["temp-basal-proposals.json"] ?? 0)
            previousSizes = sizes
        }
        let elapsed = Date().timeIntervalSince(clock)
        let sizes = Self.sizes(dir)
        func total(_ filter: (String) -> Bool) -> Int { sizes.filter { filter($0.key) }.map(\.value).reduce(0, +) }
        func mo(_ bytes: Int) -> String { String(format: "%.2f Mo", Double(bytes) / 1_000_000) }
        let replayClock = Date()
        let (inputs, unreadable) = journal.replayInputs()
        let verdict = DailyDebrief.replay(changes: [SettingChange(parameter: "carbPercentile", from: 0.25, to: 0.3,
                                                                  reason: "mesure")],
                                          settings: .default, journalInputs: inputs)
        let replaySeconds = Date().timeIntervalSince(replayClock)
        print("""
        MESURE \(days) jours, \(loops) boucles en \(Int(elapsed)) s :
        - ghost-journal.json (vivant) : fin \(mo(sizes["ghost-journal.json"] ?? 0)), max \(mo(maxLive))
        - ghost-decisions-*.json : \(sizes.keys.filter { $0.hasPrefix("ghost-decisions-") }.count) fichiers, \
        \(mo(total { $0.hasPrefix("ghost-decisions-") }))
        - ghost-summaries.json : \(mo(sizes["ghost-summaries.json"] ?? 0)), \(journal.summaries.count) jours
        - ghost-inputs-* : \(sizes.keys.filter { $0.hasPrefix("ghost-inputs-") }.count) fichiers, \
        \(mo(total { $0.hasPrefix("ghost-inputs-") }))
        - temp-basal-proposals.json : fin \(mo(sizes["temp-basal-proposals.json"] ?? 0)), max \(mo(maxProposals))
        - total dossier : \(mo(total { _ in true }))
        - réécrit au plus par boucle : \(mo(maxWrittenPerLoop))
        - rejeu de 22 h : \(inputs.count) entrées (\(unreadable.count) jours illisibles), \
        \(String(format: "%.1f", replaySeconds)) s, \(verdict.loops) boucles rejouées
        """)
        XCTAssertLessThan(maxLive, 1_000_000)
        XCTAssertLessThan(maxWrittenPerLoop, 2_000_000)
        XCTAssertLessThanOrEqual(sizes.keys.filter { $0.hasPrefix("ghost-decisions-") }.count, GhostArchive.detailDays + 1)
    }

    private static func sizes(_ dir: URL) -> [String: Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var result: [String: Int] = [:]
        for name in names {
            let attributes = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
            result[name] = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        }
        return result
    }
}
