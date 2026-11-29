import XCTest
@testable import LoopV4Kit

final class InsulinLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 815_000_000)
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func bolus(_ id: String, _ minutes: Double, _ units: Double) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: t0.addingTimeInterval(minutes * 60), kind: .bolus, units: units, declared: true)
    }

    private func makeLog() -> (InsulinLog, LoopActionLog, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("insulin-\(UUID().uuidString).json")
        let actions = LoopActionLog(fileURL: nil)
        return (InsulinLog(fileURL: url, actions: actions), actions, url)
    }

    /// Ajout, mise à jour (fin d'une basale), relu depuis le fichier ; jamais de doublon.
    func testMergeAddsUpdatesAndPersists() {
        let (log, actions, url) = makeLog()
        defer { try? FileManager.default.removeItem(at: url) }
        var temp = InsulinLogEntry(id: "tb", date: t0, end: t0.addingTimeInterval(600), kind: .tempBasal, rate: 0.5,
                                   declared: false)
        XCTAssertTrue(log.merge([bolus("b1", 5, 2), temp], windowStart: t0.addingTimeInterval(-3600), now: t0.addingTimeInterval(600)))
        XCTAssertFalse(log.merge([bolus("b1", 5, 2), temp], windowStart: t0.addingTimeInterval(-3600), now: t0.addingTimeInterval(600)))
        temp.end = t0.addingTimeInterval(1800)
        XCTAssertTrue(log.merge([bolus("b1", 5, 2), temp], windowStart: t0.addingTimeInterval(-3600), now: t0.addingTimeInterval(1800)))
        let reread = InsulinLog(fileURL: url, actions: actions)
        XCTAssertEqual(reread.entries.map(\.id), ["tb", "b1"])
        XCTAssertEqual(reread.entries.first?.end, t0.addingTimeInterval(1800))
        XCTAssertEqual(reread.entries.first?.summary, "Basale temporaire 0,5 U/h pendant 30 min")
    }

    /// L'origine d'une dose est figée à la première recopie.
    func testOriginIsFrozen() {
        let (log, _, url) = makeLog()
        defer { try? FileManager.default.removeItem(at: url) }
        log.merge([bolus("b", 0, 1)], windowStart: t0, now: t0)
        var again = bolus("b", 0, 1)
        again.declared = false
        XCTAssertFalse(log.merge([again], windowStart: t0, now: t0.addingTimeInterval(60)))
        XCTAssertEqual(log.entries.first?.origin, "Déclaré")
        // Dose envoyée par Loop au simulateur de pompe : la marque peut apparaître après coup, jamais disparaître ;
        // elle n'est jamais le dernier bolus.
        let sent = InsulinLogEntry(id: "s", date: t0.addingTimeInterval(120), kind: .bolus, units: 0.5, declared: false)
        log.merge([bolus("b", 0, 1), sent], windowStart: t0, now: t0.addingTimeInterval(180))
        XCTAssertEqual(log.lastBolus(before: t0.addingTimeInterval(180))?.id, "s")
        var simulated = sent
        simulated.simulator = true
        XCTAssertTrue(log.merge([bolus("b", 0, 1), simulated], windowStart: t0, now: t0.addingTimeInterval(240)))
        XCTAssertFalse(log.merge([bolus("b", 0, 1), sent], windowStart: t0, now: t0.addingTimeInterval(300)))
        XCTAssertEqual(log.entries.last?.origin, "Simulateur (rien d'injecté)")
        XCTAssertEqual(log.lastBolus(before: t0.addingTimeInterval(300))?.id, "b")
    }

    /// Dose effacée dans Loop : gardée, marquée ; si elle revient, la marque tombe. Hors fenêtre lue : intouchée.
    func testDoseMissingFromLoopIsMarkedNotRemoved() {
        let (log, _, url) = makeLog()
        defer { try? FileManager.default.removeItem(at: url) }
        log.merge([bolus("old", -48 * 60, 1), bolus("b1", 5, 2)], windowStart: t0.addingTimeInterval(-72 * 3600), now: t0.addingTimeInterval(600))
        // Lecture de 24 h : « old » est hors fenêtre, « b1 » a disparu de Loop.
        log.merge([], windowStart: t0.addingTimeInterval(-24 * 3600), now: t0.addingTimeInterval(900))
        XCTAssertNil(log.entries.first { $0.id == "old" }?.removedFromLoop)
        XCTAssertEqual(log.entries.first { $0.id == "b1" }?.removedFromLoop, t0.addingTimeInterval(900))
        XCTAssertEqual(log.lastBolus(before: t0.addingTimeInterval(900))?.id, "old", "une dose effacée n'est pas le dernier bolus")
        log.merge([bolus("b1", 5, 2)], windowStart: t0.addingTimeInterval(-24 * 3600), now: t0.addingTimeInterval(1200))
        XCTAssertNil(log.entries.first { $0.id == "b1" }?.removedFromLoop)
        // Dose à cheval sur le début de la fenêtre, lue coupée : son vrai début est gardé.
        log.merge([bolus("b1", 10, 2)], windowStart: t0.addingTimeInterval(9 * 60), now: t0.addingTimeInterval(1500))
        XCTAssertEqual(log.entries.first { $0.id == "b1" }?.date, t0.addingTimeInterval(5 * 60))
    }

    /// Rien n'est supprimé sans un export qui le couvre ; ensuite, doses et actions d'avant la date partent.
    func testPurgeRequiresExport() throws {
        let (log, actions, url) = makeLog()
        defer { try? FileManager.default.removeItem(at: url) }
        log.merge([bolus("old", -400 * 24 * 60, 1), bolus("new", 0, 2)], windowStart: t0.addingTimeInterval(-500 * 86400), now: t0)
        actions.append([LoopAction(date: t0.addingTimeInterval(-400 * 86400), kind: .bolusRefused, mode: .semiClosed,
                                   simulated: true, units: 1, reason: "x")])
        let cutoff = t0.addingTimeInterval(-365 * 86400)
        XCTAssertThrowsError(try log.purge(before: cutoff)) { XCTAssertEqual($0 as? InsulinLog.PurgeError, .notExported) }
        log.markExported(through: t0.addingTimeInterval(-380 * 86400))
        XCTAssertThrowsError(try log.purge(before: cutoff), "date au-delà du dernier export")
        log.markExported(through: t0)
        XCTAssertEqual(try log.purge(before: cutoff), 2)
        XCTAssertEqual(log.entries.map(\.id), ["new"])
        XCTAssertTrue(actions.all.isEmpty)
        // Un export plus ancien ne recule jamais la date couverte.
        log.markExported(through: t0.addingTimeInterval(-86400))
        XCTAssertEqual(log.exportedThrough, t0)
    }

    /// Bolus noté en retard, daté d'avant le dernier export : la date couverte recule, il ne peut pas être supprimé.
    func testLateDoseIsNeverPurgedWithoutExport() throws {
        let (log, _, url) = makeLog()
        defer { try? FileManager.default.removeItem(at: url) }
        log.merge([bolus("a", -10, 1)], windowStart: t0.addingTimeInterval(-86400), now: t0)
        log.markExported(through: t0)
        log.merge([bolus("a", -10, 1), bolus("late", -5, 2)], windowStart: t0.addingTimeInterval(-86400), now: t0.addingTimeInterval(600))
        XCTAssertEqual(log.exportedThrough, t0.addingTimeInterval(-5 * 60 - 1))
        XCTAssertThrowsError(try log.purge(before: t0))
        XCTAssertEqual(try log.purge(before: t0.addingTimeInterval(-6 * 60)), 1)
        XCTAssertEqual(log.entries.map(\.id), ["late"])
    }

    /// Fichier illisible (version plus récente, fichier abîmé) : mis de côté, jamais écrasé.
    func testUnreadableFileIsSetAsideNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("illisible-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("insulin-log.json")
        let actionsURL = dir.appendingPathComponent("actions.json")
        try Data("{\"entries\":[{\"kind\":\"inconnu\"}]}".utf8).write(to: url)
        try Data("[{\"kind\":\"inconnu\"}]".utf8).write(to: actionsURL)
        let actions = LoopActionLog(fileURL: actionsURL)
        let log = InsulinLog(fileURL: url, actions: actions)
        log.merge([bolus("b", 0, 1)], windowStart: t0, now: t0)
        actions.append([LoopAction(date: t0, kind: .bolusRefused, mode: .semiClosed, simulated: true, units: 1, reason: "x")])
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.filter { $0.contains(".illisible-") }.count, 2, "\(names)")
        XCTAssertEqual(InsulinLog(fileURL: url, actions: actions).entries.map(\.id), ["b"])
        XCTAssertEqual(LoopActionLog(fileURL: actionsURL).all.count, 1)
    }

    func testCSVForFrenchSpreadsheets() {
        let rows = InsulinLogRow.make(
            entries: [bolus("b1", 0, 10)],
            actions: [LoopAction(date: t0.addingTimeInterval(60), kind: .bolusValidated, mode: .semiClosed, simulated: true,
                                 units: 1.5, glucose: 212.4, reason: "Validée ; « test »")],
            timeZone: paris)
        let csv = InsulinLogCSV.make(rows: rows, timeZone: paris)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}Date;Heure;Type;Origine;"))
        let lines = csv.dropFirst().components(separatedBy: "\r\n")
        XCTAssertEqual(lines[1], "29/10/2026;21:53;Bolus;Déclaré;Bolus de 10 U;10;;;;;non;")
        XCTAssertEqual(lines[2], "29/10/2026;21:54;Bolus;Simulation;Dose de 1,5 U validée (simulation, rien d'injecté);1,5;;;212;Semi-fermée;oui;\"Validée ; « test »\"")
    }

    func testMainScreenStatus() {
        let now = t0.addingTimeInterval(3600)
        let scheduled = InsulinStatus.make(scheduledRate: 0.9, cut: nil, running: nil, lastBolus: bolus("b1", 5, 10),
                                           now: now, timeZone: paris)
        XCTAssertEqual(scheduled.basal, "Basale 0,9 U/h (programmée)")
        XCTAssertEqual(scheduled.lastBolus, "Dernier bolus 10 U à 21:58")
        let temp = InsulinLogEntry(id: "tb", date: t0, end: t0.addingTimeInterval(7200), kind: .tempBasal, rate: 0.45,
                                   declared: false)
        XCTAssertEqual(InsulinStatus.make(scheduledRate: 0.9, cut: nil, running: temp, lastBolus: nil, now: now,
                                          timeZone: paris),
                       InsulinStatus(basal: "Basale 0,45 U/h (temporaire jusqu'à 23:53)", lastBolus: "Aucun bolus noté"))
        let yesterday = InsulinStatus.make(scheduledRate: nil, cut: nil, running: nil,
                                           lastBolus: bolus("b0", -23 * 60, 2), now: now, timeZone: paris)
        XCTAssertEqual(yesterday.lastBolus, "Dernier bolus 2 U hier à 22:53")
        XCTAssertEqual(yesterday.basal, "Basale inconnue")
    }

    /// Suppression d'un bolus : seulement s'il n'est pas entré dans le corps par la vraie pompe, et pendant 20 h.
    func testOnlyBolusesNotDeliveredByTheRealPumpCanBeDeleted() {
        let pen = bolus("stylo", 0, 4)
        let simulated = InsulinLogEntry(id: "simu", date: t0, kind: .bolus, units: 2, declared: false, simulator: true)
        let pump = InsulinLogEntry(id: "pompe", date: t0, kind: .bolus, units: 3, declared: false)
        let automatic = InsulinLogEntry(id: "auto", date: t0, kind: .bolus, units: 0.2, declared: false, automatic: true)
        var removed = bolus("efface", 0, 1)
        removed.removedFromLoop = t0
        let basal = InsulinLogEntry(id: "tb", date: t0, end: t0.addingTimeInterval(1800), kind: .tempBasal, rate: 0.5,
                                    declared: true)
        let rows = InsulinLogRow.make(entries: [pen, simulated, pump, automatic, removed, basal], actions: [])
        let soon = t0.addingTimeInterval(3600)
        let deletable = Set(rows.compactMap { $0.deletableBolusID(now: soon) })
        XCTAssertEqual(deletable, ["stylo", "simu"])
        XCTAssertNil(rows.first { $0.id == "dose-stylo" }?.deletableBolusID(now: t0.addingTimeInterval(20 * 3600)))
        XCTAssertNil(rows.first { $0.id == "dose-stylo" }?.deletableBolusID(now: t0.addingTimeInterval(-60)))
    }
}
