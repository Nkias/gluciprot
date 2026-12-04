import XCTest
@testable import LoopV4Kit

final class DayReportTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour, minute: minute))!
    }

    private func bolus(_ units: Double, _ at: Date, auto: Bool = false, declared: Bool = false) -> InsulinLogEntry {
        InsulinLogEntry(id: UUID().uuidString, date: at, kind: .bolus, units: units, declared: declared, automatic: auto)
    }

    func testBasalAndBolusSplit() {
        let entries = [
            // Coupure de 0 h à 6 h, hausse à 2 U/h de 12 h à 13 h.
            InsulinLogEntry(id: "a", date: date(0), end: date(6), kind: .tempBasal, rate: 0, declared: false, automatic: true),
            InsulinLogEntry(id: "b", date: date(12), end: date(13), kind: .tempBasal, rate: 2, declared: false, automatic: true),
            bolus(5, date(19, 17), auto: true), bolus(5, date(19, 34), auto: true),
            bolus(7, date(19, 43)),
            // Même dose notée deux fois.
            bolus(6.2, date(6, 40), declared: true), bolus(6.2, date(6, 41)),
        ]
        let report = DayReportBuilder.build(dayStart: date(0), now: date(23, 59), timeZone: paris, entries: entries,
                                            scheduledRate: { _ in 1 }, glucose: [], autoMealSends: [date(19, 17), date(19, 34)])
        // Programmée : 1 U/h sur ~24 h ; délivrée : 6 h à 0, 1 h à 2.
        XCTAssertEqual(report.basalScheduled, 23 + 59.0 / 60, accuracy: 0.01)
        XCTAssertEqual(report.basalDelivered, report.basalScheduled - 6 + 1, accuracy: 0.01)
        XCTAssertEqual(report.appBolusUnits, 10, accuracy: 1e-9)
        XCTAssertEqual(report.userBolusUnits, 13.2, accuracy: 1e-9)
        XCTAssertEqual(report.userBolusCount, 2)
        XCTAssertEqual(report.nightLoweredShare ?? 0, 1, accuracy: 1e-9)
        XCTAssertTrue(report.bad.contains { $0.contains("noté deux fois") })
        XCTAssertTrue(report.bad.contains { $0.contains("double bolus") })
        XCTAssertTrue(report.advice.contains { $0.contains("basale de nuit") })
    }

    func testGlucoseVerdicts() {
        var points: [GlucosePoint] = []
        for minute in stride(from: 0, to: 600, by: 5) {
            let value: Double = minute < 120 ? 120 : (minute < 130 ? 65 : 150)
            points.append(GlucosePoint(date: date(8).addingTimeInterval(Double(minute) * 60), mgdl: value))
        }
        let report = DayReportBuilder.build(dayStart: date(0), now: date(18), timeZone: paris, entries: [],
                                            scheduledRate: { _ in nil }, glucose: points)
        XCTAssertEqual(report.lows.count, 1)
        XCTAssertTrue(report.bad.contains { $0.hasPrefix("Hypo à 10:00") })
        XCTAssertTrue(report.good.contains { $0.contains("dans la cible") })
        XCTAssertEqual(report.basalDelivered, 0)
    }
}
