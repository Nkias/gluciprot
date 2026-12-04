import XCTest
@testable import LoopV4Kit

/// Bouton « Alertes » (04/12/2026) : tout est coupé pour la durée choisie, sauf les alertes d'hypo.
final class AlertsMuteTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = paris
        return c
    }

    private func store() -> AlertsMuteStore {
        let suite = "AlertsMuteTests." + UUID().uuidString
        return AlertsMuteStore(defaults: UserDefaults(suiteName: suite))
    }

    func testDurations() {
        XCTAssertEqual(AlertsMuteDuration.oneHour.end(from: date(4, 22), calendar: calendar), date(4, 23))
        XCTAssertEqual(AlertsMuteDuration.untilMorning.end(from: date(4, 22), calendar: calendar), date(5, 7))
        XCTAssertEqual(AlertsMuteDuration.untilMorning.end(from: date(4, 2), calendar: calendar), date(4, 7))
        XCTAssertEqual(AlertsMuteDuration.untilReactivated.end(from: date(4, 2)), .distantFuture)
    }

    func testOnlyHypoKeptWhileMuted() {
        let s = store()
        let now = date(4, 22)
        XCTAssertTrue(s.shouldDeliver(identifier: "loopv4.bolusProposal", fireDate: nil, now: now))
        s.mute(.oneHour, now: now, calendar: calendar)
        XCTAssertFalse(s.shouldDeliver(identifier: "loopv4.bolusProposal", fireDate: nil, now: now))
        XCTAssertFalse(s.shouldDeliver(identifier: "loopNotRunning1200.0", fireDate: now.addingTimeInterval(20 * 60), now: now))
        XCTAssertTrue(s.shouldDeliver(identifier: "loopv4.hypoGuard", fireDate: nil, now: now))
        XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.hypo", fireDate: nil, now: now))
        // Prévue après la fin de la coupure : part normalement.
        XCTAssertTrue(s.shouldDeliver(identifier: "loopNotRunning7200.0", fireDate: now.addingTimeInterval(2 * 3600), now: now))
        // Coupure finie : tout repart.
        XCTAssertTrue(s.shouldDeliver(identifier: "loopv4.bolusProposal", fireDate: nil, now: now.addingTimeInterval(3601)))
        XCTAssertNil(s.mutedUntil(now: now.addingTimeInterval(3601)))
    }

    func testUnmute() {
        let s = store()
        s.mute(.untilReactivated, now: date(4, 22))
        XCTAssertTrue(s.isMuted(now: date(20, 22)))
        XCTAssertEqual(AlertsMuteStore.statusText(until: s.mutedUntil(now: date(4, 22))!, now: date(4, 22), timeZone: paris),
                       "Coupées jusqu'à réactivation")
        s.unmute()
        XCTAssertFalse(s.isMuted(now: date(4, 22)))
        XCTAssertEqual(AlertsMuteStore.statusText(until: date(4, 23), now: date(4, 22), timeZone: paris), "Coupées jusqu'à 23:00")
    }
}
