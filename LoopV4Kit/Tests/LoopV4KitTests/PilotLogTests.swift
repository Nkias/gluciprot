import XCTest
@testable import LoopV4Kit

final class PilotLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testPeriodsAreClippedToTheWindow() {
        let entries = [PilotLog.Entry(date: t0, label: "PDM"), PilotLog.Entry(date: t0.addingTimeInterval(3600), label: "Fermée · Trio")]
        let periods = PilotLog.periods(entries, start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(7200))
        XCTAssertEqual(periods, [
            .init(start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(3600), label: "PDM"),
            .init(start: t0.addingTimeInterval(3600), end: t0.addingTimeInterval(7200), label: "Fermée · Trio"),
        ])
        XCTAssertTrue(PilotLog.periods(entries, start: t0.addingTimeInterval(-7200), end: t0.addingTimeInterval(-3600)).isEmpty)
    }

    func testOnlyChangesAreWritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pilot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = PilotLog(url: url)
        log.note("PDM", now: t0)
        log.note("PDM", now: t0.addingTimeInterval(300))
        log.note("Fermée · sur mesure", now: t0.addingTimeInterval(600))
        let reread = PilotLog(url: url).periods(start: t0, end: t0.addingTimeInterval(900))
        XCTAssertEqual(reread.map(\.label), ["PDM", "Fermée · sur mesure"])
        XCTAssertEqual(reread.first?.end, t0.addingTimeInterval(600))
    }
}
