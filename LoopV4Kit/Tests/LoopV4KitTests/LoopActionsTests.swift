import XCTest
@testable import LoopV4Kit

/// Journal des actions : ce qui est annoncé et noté pour chaque décision, en semi-fermée et en fermée.
final class LoopActionsTests: XCTestCase {

    /// Tests écrits quand la boucle fermée faisait des bolus automatiques : règle levée (voir `NoAutomaticBolusTests`).
    override func invokeTest() {
        let saved = AutomaticBolus.allowed
        AutomaticBolus.allowed = true
        defer { AutomaticBolus.allowed = saved }
        super.invokeTest()
    }
    private let now = Date(timeIntervalSince1970: 1_793_000_000)

    private func decision(correction: Double = 0, meal: Double = 0, locks: [SafetyLock] = [],
                          at date: Date? = nil) -> GhostDecision {
        GhostDecision(date: date ?? now, correctionUnits: correction, mealUnits: meal, locks: locks, detectedMeal: nil,
                      reason: "raison", realBolusUnits: 0, glucose: 210, insulinOnBoard: 1.5)
    }

    func testOpenLoopRecordsNothing() {
        XCTAssertEqual(LoopActions.derive(decision(correction: 0.4), previous: nil, mode: .open, simulated: true), [])
    }

    func testCorrectionAndMealDoseAreRecordedWithReason() {
        let actions = LoopActions.derive(decision(correction: 0.4, meal: 1), previous: nil, mode: .closed, simulated: true)
        XCTAssertEqual(actions.map(\.kind), [.correction, .mealDose])
        XCTAssertEqual(actions[0].units, 0.4)
        XCTAssertEqual(actions[0].title, "Simulation · Correction de 0,4 U")
        XCTAssertTrue(actions[0].body(timeZone: TimeZone(identifier: "Europe/Paris")!).contains("Rien n'a été envoyé"))
        XCTAssertFalse(actions[0].hasSound)
    }

    func testRealInjectionRings() {
        let action = LoopActions.derive(decision(correction: 0.4), previous: nil, mode: .semiClosed, simulated: false)[0]
        XCTAssertEqual(action.title, "Correction de 0,4 U")
        XCTAssertTrue(action.hasSound)
    }

    func testProposedReducedAndValidation() {
        var d = decision()
        d.proposedMealUnits = 2
        d.cappedMealUnits = 0.5
        d.needsValidation = true
        let kinds = LoopActions.derive(d, previous: nil, mode: .semiClosed, simulated: true).map(\.kind)
        XCTAssertEqual(kinds, [.mealProposed, .mealReduced, .validationNeeded])
        // Validation déjà demandée à la boucle précédente : pas répétée.
        XCTAssertEqual(LoopActions.derive(d, previous: d, mode: .semiClosed, simulated: true).map(\.kind),
                       [.mealProposed, .mealReduced])
    }

    func testBlockedOnlyWhenACorrectionWasPreventedAndAtMostEvery30Minutes() {
        var d = decision(locks: [.night])
        XCTAssertEqual(LoopActions.derive(d, previous: nil, mode: .closed, simulated: true), [])
        d.blockedCorrectionUnits = 1.2
        let first = LoopActions.derive(d, previous: nil, mode: .closed, simulated: true)
        XCTAssertEqual(first.map(\.kind), [.blocked])
        XCTAssertEqual(first[0].summary, "Correction de 1,2 U bloquée")
        XCTAssertTrue(first[0].hasSound)
        var later = d
        later.date = now.addingTimeInterval(20 * 60)
        XCTAssertEqual(LoopActions.derive(later, previous: d, mode: .closed, simulated: true, recentActions: first), [])
        later.date = now.addingTimeInterval(31 * 60)
        XCTAssertEqual(LoopActions.derive(later, previous: d, mode: .closed, simulated: true, recentActions: first).count, 1)
    }

    /// Plus de rétention de 30 jours : tout est gardé, seule une suppression explicite retire (après export).
    func testLogKeepsEverythingAndFiltersByDay() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("actions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = LoopActionLog(fileURL: url)
        let old = LoopAction(date: now.addingTimeInterval(-31 * 86400), kind: .correction, mode: .closed, simulated: true,
                             units: 1, reason: "ancienne")
        let today = LoopAction(date: now, kind: .basalApplied, mode: .semiClosed, simulated: false, rate: 0,
                               duration: 1800, reason: "glycémie prévue sous 80")
        log.append([old, today], now: now)
        let reread = LoopActionLog(fileURL: url)
        XCTAssertEqual(reread.all.map(\.reason), ["ancienne", "glycémie prévue sous 80"])
        XCTAssertEqual(reread.actions(onDayOf: now).first?.summary, "Coupure de basale pendant 30 min appliquée")
        XCTAssertEqual(reread.remove(before: now.addingTimeInterval(-86400)), 1)
        XCTAssertEqual(LoopActionLog(fileURL: url).all.map(\.reason), ["glycémie prévue sous 80"])
    }

    func testDebriefReportListsTheDaysActions() {
        let paris = TimeZone(identifier: "Europe/Paris")!
        let action = LoopAction(date: now, kind: .correction, mode: .semiClosed, simulated: true, units: 0.4,
                                glucose: 212, reason: "Correction : glycémie 212, prévue 230 à 1 h")
        let yesterday = LoopAction(date: now.addingTimeInterval(-86400), kind: .correction, mode: .semiClosed,
                                   simulated: true, units: 9, reason: "hier")
        let journalURL = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: journalURL) }
        let stats = DailyDebrief.local(day: now, journal: GhostJournal(fileURL: journalURL), reviews: [], timeZone: paris,
                                       actions: [action, yesterday])
        XCTAssertEqual(stats.actions?.map(\.units), [0.4])
        let report = DailyDebrief.claudeRequest(stats: stats, reviews: [], settings: .default, history: []).user
        XCTAssertTrue(report.contains("## Actions automatiques du jour"))
        XCTAssertTrue(report.contains("Semi-fermée | simulée | Correction de 0,4 U | 212 mg/dL | Correction : glycémie 212"))
        XCTAssertFalse(report.contains("hier"))
    }

    func testBannerDescribesWhatEachModeDoes() {
        let semi = LoopModeBanner.make(mode: .semiClosed, pumpSimulated: true, automaticDeliveryAllowed: false, cut: nil, now: now)
        XCTAssertEqual(Array(semi.lines.prefix(LoopMode.semiClosed.details.count)), LoopMode.semiClosed.details)
        // Court : qui fait les bolus, et d'où tout se gère (PDM en ouverte, téléphone sinon).
        XCTAssertTrue(semi.lines.contains { $0.contains("te propose les doses de repas : c'est toi qui valides") }, "\(semi.lines)")
        XCTAssertTrue(LoopMode.closed.details.contains { $0.contains("Loop fait lui-même les bolus") && $0.contains("5 U sur 3 h") })
        XCTAssertEqual(LoopMode.open.details, ["Tu saisis tout toi-même : bolus et basale se gèrent depuis le PDM."])
        for mode in [LoopMode.semiClosed, .closed] {
            XCTAssertEqual(mode.details.last, "Tout se gère depuis le téléphone, dans Loop.")
        }
        XCTAssertTrue(LoopMode.allCases.allSatisfy { $0.details.count <= 2 })
    }
}
