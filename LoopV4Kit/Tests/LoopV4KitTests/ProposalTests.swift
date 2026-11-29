import XCTest
@testable import LoopV4Kit

final class ProposalTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    /// Date locale à Paris (15 juin 2026).
    private func parisDate(_ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: hour, minute: minute))!
    }

    private func proposal(rate: Double, scheduled: Double = 0.9, at date: Date) -> TempBasalProposal {
        TempBasalProposal(date: date, rate: rate, scheduled: scheduled, glucose: 85, trend: "en baisse")
    }

    // MARK: - Faut-il proposer ?

    func testSmallDifferenceWithCurrentBasalIsNotProposed() {
        let now = parisDate(14, 0)
        // Écart de 0,05 U/h avec la basale en cours : rien.
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: 0.45, recommended: 0.4, scheduled: 0.9,
                                                    lastProposal: nil, now: now))
        // Sans basale temporaire connue, la référence est la programmée.
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: nil, recommended: 0.95, scheduled: 0.9,
                                                    lastProposal: nil, now: now))
        // Écart d'au moins 0,1 U/h : proposition.
        XCTAssertTrue(ProposalPolicy.shouldPropose(current: 0.9, recommended: 0.4, scheduled: 0.9,
                                                   lastProposal: nil, now: now))
        XCTAssertTrue(ProposalPolicy.shouldPropose(current: nil, recommended: 0, scheduled: 0.9,
                                                   lastProposal: nil, now: now))
    }

    func testSameProposalIsNotRepeatedWithinFifteenMinutes() {
        let now = parisDate(14, 0)
        let recent = (date: now.addingTimeInterval(-14 * 60), rate: 0.4)
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: 0.9, recommended: 0.4, scheduled: 0.9,
                                                    lastProposal: recent, now: now))
        // Proposition différente (écart ≥ 0,1) : elle remplace la précédente.
        XCTAssertTrue(ProposalPolicy.shouldPropose(current: 0.9, recommended: 0, scheduled: 0.9,
                                                   lastProposal: recent, now: now))
        // Au-delà de 15 min, la même proposition peut revenir.
        let old = (date: now.addingTimeInterval(-15 * 60), rate: 0.4)
        XCTAssertTrue(ProposalPolicy.shouldPropose(current: 0.9, recommended: 0.4, scheduled: 0.9,
                                                   lastProposal: old, now: now))
    }

    func testIncoherentValuesAreNeverProposed() {
        let now = parisDate(14, 0)
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: 0.9, recommended: .nan, scheduled: 0.9,
                                                    lastProposal: nil, now: now))
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: 0.9, recommended: -0.5, scheduled: 0.9,
                                                    lastProposal: nil, now: now))
        XCTAssertFalse(ProposalPolicy.shouldPropose(current: 0.9, recommended: 0.4, scheduled: .infinity,
                                                    lastProposal: nil, now: now))
    }

    func testProposalExpiresAfterLifetime() {
        let created = parisDate(14, 0)
        XCTAssertEqual(ProposalPolicy.lifetime, 600)
        XCTAssertFalse(ProposalPolicy.isExpired(createdAt: created, now: created.addingTimeInterval(599)))
        XCTAssertTrue(ProposalPolicy.isExpired(createdAt: created, now: created.addingTimeInterval(600)))
        // Horloge revenue en arrière : dans le doute, expirée.
        XCTAssertTrue(ProposalPolicy.isExpired(createdAt: created, now: created.addingTimeInterval(-120)))
    }

    // MARK: - Nuit et verrous

    func testNightOnlyAllowsLowerOrCut() {
        XCTAssertTrue(ProposalPolicy.allowedAtNight(rate: 0, scheduled: 0.9))
        XCTAssertTrue(ProposalPolicy.allowedAtNight(rate: 0.4, scheduled: 0.9))
        XCTAssertTrue(ProposalPolicy.allowedAtNight(rate: 0.9, scheduled: 0.9))
        XCTAssertFalse(ProposalPolicy.allowedAtNight(rate: 1.5, scheduled: 0.9))

        XCTAssertFalse(ProposalPolicy.isAllowed(rate: 1.5, scheduled: 0.9, date: parisDate(3, 0),
                                                timeZone: paris, locks: LiveLocks([])))
        XCTAssertTrue(ProposalPolicy.isAllowed(rate: 0, scheduled: 0.9, date: parisDate(3, 0),
                                               timeZone: paris, locks: LiveLocks([.night, .lowGlucose])))
        XCTAssertTrue(ProposalPolicy.isAllowed(rate: 1.5, scheduled: 0.9, date: parisDate(6, 0),
                                               timeZone: paris, locks: LiveLocks([])))
        XCTAssertFalse(ProposalPolicy.isAllowed(rate: 1.5, scheduled: .nan, date: parisDate(14, 0),
                                                timeZone: paris, locks: LiveLocks([])))
    }

    func testLocksBlockRaiseButNeverLowering() {
        let day = parisDate(14, 0)
        for lock in SafetyLock.allCases {
            XCTAssertFalse(ProposalPolicy.isAllowed(rate: 1.5, scheduled: 0.9, date: day, timeZone: paris,
                                                    locks: LiveLocks([lock])), "\(lock.rawValue) doit bloquer la hausse")
            XCTAssertTrue(ProposalPolicy.isAllowed(rate: 0.4, scheduled: 0.9, date: day, timeZone: paris,
                                                   locks: LiveLocks([lock])), "\(lock.rawValue) ne bloque pas la baisse")
        }
    }

    // MARK: - Au moment d'« Appliquer »

    func testApplyChecksExpiryLatestAndNight() {
        let created = parisDate(14, 0)
        let lower = proposal(rate: 0.4, at: created)
        let now = created.addingTimeInterval(300)
        XCTAssertTrue(ProposalPolicy.canApply(lower, latest: lower, answered: false, now: now, timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
        // Expirée.
        XCTAssertFalse(ProposalPolicy.canApply(lower, latest: lower, answered: false,
                                               now: created.addingTimeInterval(600), timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
        // Remplacée par une proposition plus récente.
        let newer = proposal(rate: 0, at: created.addingTimeInterval(60))
        XCTAssertFalse(ProposalPolicy.canApply(lower, latest: newer, answered: false, now: now, timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
        // Dernière proposition inconnue (journal illisible) : rien.
        XCTAssertFalse(ProposalPolicy.canApply(lower, latest: nil, answered: false, now: now, timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
        // Déjà traitée.
        XCTAssertFalse(ProposalPolicy.canApply(lower, latest: lower, answered: true, now: now, timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))

        // Hausse proposée à 23 h 55, validée à 0 h 02 : la nuit a commencé, rien.
        let lateRaise = proposal(rate: 1.5, at: parisDate(23, 55))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let afterMidnight = cal.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 0, minute: 2))!
        XCTAssertFalse(ProposalPolicy.canApply(lateRaise, latest: lateRaise, answered: false,
                                               now: afterMidnight, timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
        // Baisse validée la nuit : oui.
        let nightLower = proposal(rate: 0, at: parisDate(3, 0))
        XCTAssertTrue(ProposalPolicy.canApply(nightLower, latest: nightLower, answered: false,
                                              now: parisDate(3, 5), timeZone: paris, deliveringNow: 0.9, locks: LiveLocks([])))
    }

    func testRaiseIsWithdrawnWhenNoLongerCurrent() {
        let created = parisDate(14, 0)
        let now = created.addingTimeInterval(300)
        let raise = proposal(rate: 1.5, at: created)
        XCTAssertFalse(ProposalPolicy.shouldWithdraw(raise, recommended: 1.5, locks: LiveLocks([]), now: now, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.shouldWithdraw(raise, recommended: nil, locks: LiveLocks([]), now: now, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.shouldWithdraw(raise, recommended: 1.2, locks: LiveLocks([]), now: now, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.shouldWithdraw(raise, recommended: 1.5, locks: LiveLocks([.falling]), now: now, timeZone: paris))
        // Une baisse reste valable jusqu'à son expiration.
        let lower = proposal(rate: 0.4, at: created)
        XCTAssertFalse(ProposalPolicy.shouldWithdraw(lower, recommended: nil, locks: LiveLocks([.lowGlucose]), now: now, timeZone: paris))
        XCTAssertTrue(ProposalPolicy.shouldWithdraw(lower, recommended: 0.4, locks: LiveLocks([]),
                                                    now: created.addingTimeInterval(600), timeZone: paris))
    }

    // MARK: - Texte

    func testMessage() {
        XCTAssertEqual(ProposalPolicy.message(rate: 0.4, duration: 1800, glucose: 85, trend: "en baisse"),
                       "Basale temporaire proposée : 0,4 U/h pendant 30 min (glycémie 85, en baisse)")
        XCTAssertEqual(ProposalPolicy.message(rate: 0, duration: 1800, glucose: nil, trend: nil),
                       "Basale temporaire proposée : 0 U/h pendant 30 min (glycémie inconnue)")
        XCTAssertEqual(ProposalPolicy.message(rate: 1.25, duration: 1800, glucose: 182.4, trend: nil),
                       "Basale temporaire proposée : 1,25 U/h pendant 30 min (glycémie 182)")
        XCTAssertEqual(ProposalPolicy.trend(slope: -1.2), "en baisse")
        XCTAssertEqual(ProposalPolicy.trend(slope: -2.5), "en baisse rapide")
        XCTAssertEqual(ProposalPolicy.trend(slope: 0.1), "stable")
        XCTAssertEqual(ProposalPolicy.trend(slope: 0.8), "en hausse")
        XCTAssertNil(ProposalPolicy.trend(slope: nil))
        XCTAssertNil(ProposalPolicy.trend(slope: .nan))
    }

    // MARK: - Journal des propositions

    func testLogKeepsEventsAndLatestProposal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("temp-basal-proposals.json")
        let now = parisDate(14, 0)
        let first = proposal(rate: 0.4, at: now)
        let second = proposal(rate: 0, at: now.addingTimeInterval(60))

        let log = ProposalLog(fileURL: url)
        log.append(.init(date: now, kind: .proposed, proposal: first))
        log.append(.init(date: now.addingTimeInterval(60), kind: .expired, proposal: first, detail: "remplacée"))
        log.append(.init(date: now.addingTimeInterval(60), kind: .proposed, proposal: second))
        log.append(.init(date: now.addingTimeInterval(90), kind: .refused, proposal: second))
        XCTAssertNil(log.lastSaveError)

        let reread = ProposalLog(fileURL: url)
        XCTAssertEqual(reread.events.count, 4)
        XCTAssertEqual(reread.latestProposal, second)
        XCTAssertTrue(reread.isAnswered(second.id))
        XCTAssertTrue(reread.isAnswered(first.id))
        XCTAssertEqual(reread.proposal(id: first.id), first)
    }

    func testUnreadableLogGivesNoProposal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("temp-basal-proposals.json")
        try Data("pas du json".utf8).write(to: url)
        let log = ProposalLog(fileURL: url)
        XCTAssertNil(log.latestProposal)
        XCTAssertTrue(log.events.isEmpty)
    }

    // MARK: - Correctif 1 : minuit, reprise, arrêt d'une hausse

    private func parisDate(day: Int, _ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    func testRaiseEndsAtMidnightAtTheLatest() {
        let raise = proposal(rate: 1.5, at: parisDate(23, 35))
        // 23 h 40 : 20 min jusqu'à minuit.
        XCTAssertEqual(ProposalPolicy.applyDuration(for: raise, now: parisDate(23, 40), timeZone: paris), 1200)
        // 23 h 55 : moins de 10 min, refusée.
        XCTAssertNil(ProposalPolicy.applyDuration(for: raise, now: parisDate(23, 55), timeZone: paris))
        // 23 h 50 pile : 10 min, acceptée.
        XCTAssertEqual(ProposalPolicy.applyDuration(for: raise, now: parisDate(23, 50), timeZone: paris), 600)
        // Secondes : arrondi à la minute inférieure, jamais après minuit.
        let duration = ProposalPolicy.applyDuration(for: raise, now: parisDate(23, 40).addingTimeInterval(30),
                                                    timeZone: paris)
        XCTAssertEqual(duration, 1140)
        // Journée : 30 min.
        XCTAssertEqual(ProposalPolicy.applyDuration(for: raise, now: parisDate(14, 0), timeZone: paris), 1800)
        // Nuit : rien.
        XCTAssertNil(ProposalPolicy.applyDuration(for: raise, now: parisDate(3, 0), timeZone: paris))
        // Baisse ou coupure à 23 h 55 : durée entière.
        let cut = proposal(rate: 0, at: parisDate(23, 55))
        XCTAssertEqual(ProposalPolicy.applyDuration(for: cut, now: parisDate(23, 55), timeZone: paris), 1800)
    }

    func testTitleComparesWithCurrentRate() {
        let now = parisDate(14, 0)
        // Reprise de la programmée après une coupure : plus d'insuline qu'en ce moment.
        let resume = TempBasalProposal(date: now, rate: 0.9, scheduled: 0.9, glucose: 110, trend: "en hausse", current: 0)
        XCTAssertEqual(resume.title, "Reprendre la basale ?")
        XCTAssertTrue(resume.increasesDelivery)
        XCTAssertFalse(resume.isRaise)
        // Reprise permise la nuit et sous verrou : c'est la basale programmée.
        XCTAssertTrue(ProposalPolicy.isAllowed(rate: resume.rate, scheduled: resume.scheduled, date: parisDate(3, 0),
                                               timeZone: paris, locks: LiveLocks([.night, .lowGlucose])))
        XCTAssertEqual(ProposalPolicy.applyDuration(for: resume, now: parisDate(23, 55), timeZone: paris), 1800)
        // Remontée partielle après une coupure.
        let partial = TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: 110, trend: nil, current: 0)
        XCTAssertEqual(partial.title, "Augmenter la basale ?")
        XCTAssertTrue(partial.increasesDelivery)
        // Baisse depuis la programmée.
        let lower = TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: 110, trend: nil, current: 0.9)
        XCTAssertEqual(lower.title, "Baisser la basale ?")
        XCTAssertFalse(lower.increasesDelivery)
        // Baisse d'une hausse en cours vers la programmée : pas une reprise.
        let back = TempBasalProposal(date: now, rate: 0.9, scheduled: 0.9, glucose: 110, trend: nil, current: 1.5)
        XCTAssertEqual(back.title, "Baisser la basale ?")
        XCTAssertEqual(TempBasalProposal(date: now, rate: 0, scheduled: 0.9, glucose: nil, trend: nil, current: 0.9).title,
                       "Couper la basale ?")
        let raise = TempBasalProposal(date: now, rate: 1.5, scheduled: 0.9, glucose: nil, trend: nil, current: 0.9)
        XCTAssertEqual(raise.title, "Augmenter la basale ?")
        XCTAssertTrue(raise.increasesDelivery)
        // Débit en cours inconnu : la programmée sert de référence.
        XCTAssertFalse(TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: nil, trend: nil).increasesDelivery)
        // Valeurs incohérentes : hausse.
        let broken = TempBasalProposal(date: now, rate: .nan, scheduled: 0.9, glucose: nil, trend: nil)
        XCTAssertTrue(broken.isRaise)
        XCTAssertTrue(broken.increasesDelivery)
        XCTAssertFalse(ProposalPolicy.allowedAtNight(rate: 0.4, scheduled: .nan))
    }

    func testRunningRaiseUntilCancelledOrOver() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ProposalLog(fileURL: dir.appendingPathComponent("p.json"))
        let start = parisDate(23, 30)
        var raise = proposal(rate: 1.5, at: start)
        log.append(.init(date: start, kind: .proposed, proposal: raise))
        XCTAssertNil(log.runningRaise(now: start))
        // Envoyée jusqu'à minuit : 25 min.
        raise.duration = 25 * 60
        log.append(.init(date: start.addingTimeInterval(300), kind: .applied, proposal: raise))
        XCTAssertEqual(log.runningRaise(now: parisDate(23, 50))?.id, raise.id)
        XCTAssertNil(log.runningRaise(now: parisDate(day: 16, 0, 0)))
        log.append(.init(date: parisDate(23, 50), kind: .cancelled, proposal: raise, detail: "verrou"))
        XCTAssertNil(log.runningRaise(now: parisDate(23, 51)))
        // Une baisse appliquée n'est jamais une hausse en cours.
        let lower = proposal(rate: 0.4, at: start)
        log.append(.init(date: parisDate(23, 52), kind: .applied, proposal: lower))
        XCTAssertNil(log.runningRaise(now: parisDate(23, 53)))
        XCTAssertEqual(ProposalPolicy.describe(LiveLocks([.falling, .night])), "glycémie en baisse rapide, nuit")
    }
}
