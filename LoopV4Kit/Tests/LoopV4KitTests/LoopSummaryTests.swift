import XCTest
@testable import LoopV4Kit

/// Écran Loop rangé par blocs (interface v5) : boucle, insuline, glucides, appareils.
final class LoopSummaryTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    /// 8 novembre 2026, 12:30 à Paris.
    private let now = Date(timeIntervalSince1970: 1_794_137_400)

    private func input(_ change: (inout LoopSummaryInput) -> Void = { _ in }) -> LoopSummaryInput {
        var input = LoopSummaryInput(pilot: .pdm, now: now,
                                     insulinStatus: InsulinStatus(basal: "Basale inconnue", lastBolus: "Aucun bolus noté"))
        change(&input)
        return input
    }

    private func row(_ summary: LoopSummary, _ block: String, _ label: String) -> LoopSummary.Row? {
        summary.blocks.first { $0.title == block }?.rows.first { $0.label == label }
    }

    func testBlocksInOrder() {
        let summary = LoopSummary.make(input(), timeZone: paris)
        XCTAssertEqual(summary.blocks.map(\.title), ["BOUCLE", "INSULINE", "GLUCIDES", "APPAREILS"])
        XCTAssertEqual(summary.blocks[0].rows.map(\.label), ["Pompe pilotée par", "Dernière boucle"])
        XCTAssertEqual(summary.blocks[1].rows.map(\.label), ["Insuline active", "Basale", "Dernier bolus", "Aujourd'hui"])
        XCTAssertEqual(summary.blocks[2].rows.map(\.label), ["Glucides actifs", "Dernier repas"])
        XCTAssertEqual(summary.blocks[3].rows.map(\.label), ["Capteur", "Réservoir", "Fin du patch"])
    }

    func testUnknownValuesShowDash() {
        let summary = LoopSummary.make(input(), timeZone: paris)
        for label in ["Dernière boucle", "Insuline active", "Basale", "Aujourd'hui", "Glucides actifs", "Dernier repas",
                      "Capteur", "Réservoir", "Fin du patch"] {
            let found = summary.blocks.flatMap(\.rows).first { $0.label == label }
            XCTAssertEqual(found?.value, "—", label)
        }
        XCTAssertEqual(row(summary, "INSULINE", "Dernier bolus")?.value, "Aucun bolus noté")
        XCTAssertEqual(row(summary, "BOUCLE", "Pompe pilotée par")?.value, "PDM ou app Medtrum")
    }

    func testOldLoopIsWarning() {
        let old = LoopSummary.make(input { $0.lastLoop = now.addingTimeInterval(-42 * 60) }, timeZone: paris)
        XCTAssertEqual(row(old, "BOUCLE", "Dernière boucle")?.value, "il y a 42 min")
        XCTAssertEqual(row(old, "BOUCLE", "Dernière boucle")?.isWarning, true)
        let fresh = LoopSummary.make(input { $0.lastLoop = now.addingTimeInterval(-5 * 60) }, timeZone: paris)
        XCTAssertEqual(row(fresh, "BOUCLE", "Dernière boucle")?.value, "il y a 5 min")
        XCTAssertEqual(row(fresh, "BOUCLE", "Dernière boucle")?.isWarning, false)
        let justNow = LoopSummary.make(input { $0.lastLoop = now.addingTimeInterval(-20) }, timeZone: paris)
        XCTAssertEqual(row(justNow, "BOUCLE", "Dernière boucle")?.value, "à l'instant")
    }

    func testOldSensorIsWarning() {
        let old = LoopSummary.make(input { $0.lastGlucose = now.addingTimeInterval(-20 * 60) }, timeZone: paris)
        XCTAssertEqual(row(old, "APPAREILS", "Capteur")?.value, "mesure il y a 20 min")
        XCTAssertEqual(row(old, "APPAREILS", "Capteur")?.isWarning, true)
    }

    func testInsulinRows() {
        let summary = LoopSummary.make(input {
            $0.insulinOnBoard = 1.234
            $0.todayBolus = 41
            $0.todayBasal = 5.9
            $0.insulinStatus = InsulinStatus(basal: "Basale 0,9 U/h (programmée)", lastBolus: "Dernier bolus 2 U à 20:23")
        }, timeZone: paris)
        XCTAssertEqual(row(summary, "INSULINE", "Insuline active")?.value, "1,23 U")
        XCTAssertEqual(row(summary, "INSULINE", "Aujourd'hui")?.value, "41 U bolus · 5,9 U basale")
        XCTAssertEqual(row(summary, "INSULINE", "Basale")?.value, "0,9 U/h (programmée)")
        XCTAssertEqual(row(summary, "INSULINE", "Dernier bolus")?.value, "2 U à 20:23")
    }

    func testCutBasalKeepsItsWording() {
        let summary = LoopSummary.make(input {
            $0.insulinStatus = InsulinStatus(basal: "Basale coupée jusqu'à 14:30", lastBolus: "Aucun bolus noté")
        }, timeZone: paris)
        XCTAssertEqual(row(summary, "INSULINE", "Basale")?.value, "coupée jusqu'à 14:30")
    }

    func testLastCarbs() {
        let summary = LoopSummary.make(input {
            $0.carbsOnBoard = 32.4
            $0.lastCarbsDate = now.addingTimeInterval(-25 * 60)   // 12:05
            $0.lastCarbsGrams = 60
        }, timeZone: paris)
        XCTAssertEqual(row(summary, "GLUCIDES", "Glucides actifs")?.value, "32 g")
        XCTAssertEqual(row(summary, "GLUCIDES", "Dernier repas")?.value, "12:05 · 60 g")
    }

    func testLastCarbsYesterdaySaysSo() {
        let summary = LoopSummary.make(input {
            $0.lastCarbsDate = now.addingTimeInterval(-(17 * 3600 + 9 * 60))   // la veille à 19:21
            $0.lastCarbsGrams = 20
        }, timeZone: paris)
        XCTAssertEqual(row(summary, "GLUCIDES", "Dernier repas")?.value, "hier 19:21 · 20 g")
    }

    func testDevices() {
        let summary = LoopSummary.make(input {
            $0.reservoir = 128.05
            $0.patchEnd = now.addingTimeInterval((2 * 24 + 3) * 3600 + 10 * 60)
        }, timeZone: paris)
        XCTAssertEqual(row(summary, "APPAREILS", "Réservoir")?.value, "128 U")
        XCTAssertEqual(row(summary, "APPAREILS", "Fin du patch")?.value, "dans 2 j 3 h")
        let soon = LoopSummary.make(input { $0.patchEnd = now.addingTimeInterval(5 * 3600 + 20 * 60) }, timeZone: paris)
        XCTAssertEqual(row(soon, "APPAREILS", "Fin du patch")?.value, "dans 5 h 20 min")
        XCTAssertEqual(row(soon, "APPAREILS", "Fin du patch")?.isWarning, true)
        let past = LoopSummary.make(input { $0.patchEnd = now.addingTimeInterval(-60) }, timeZone: paris)
        XCTAssertEqual(row(past, "APPAREILS", "Fin du patch")?.value, "dépassée")
    }
}
