import XCTest
@testable import LoopV4Kit

/// Décision du 26/11/2026 : aucun bolus automatique, dans aucun mode ; seuls les bolus validés par l'utilisateur.
/// Nuit (0 h – 6 h) : aucune hausse automatique de la basale.
final class NoAutomaticBolusTests: XCTestCase {
    func testAutomaticBolusForbiddenInTheApp() {
        XCTAssertFalse(AutomaticBolus.allowed)
        for mode in LoopMode.allCases { XCTAssertFalse(mode.usesAutomaticBolus, "\(mode)") }
        XCTAssertFalse(TrioPilot.microBolusAllowed(mode: .closed))
    }

    func testThreeModesStayAvailable() {
        XCTAssertEqual(LoopMode.allCases, [.open, .semiClosed, .closed])
    }

    func testClosedLoopProposesCorrectionsInstead() {
        let decision = GhostDecision(date: Date(), correctionUnits: 0, mealUnits: 0, locks: [], detectedMeal: nil,
                                     reason: "test", realBolusUnits: 0, glucose: 210, insulinOnBoard: 1,
                                     needsValidation: false, alert: nil)
        // Loop d'origine en fermée : sa correction est proposée à valider, comme en semi-fermée.
        XCTAssertEqual(BolusProposals.correctionToValidate(decision: decision, mode: .closed, algorithm: .loopOriginal,
                                                           loopCorrection: 2, trioCorrection: nil), 2)
        XCTAssertEqual(BolusProposals.correctionToValidate(decision: decision, mode: .closed, algorithm: .trio,
                                                           loopCorrection: 2, trioCorrection: 0.5), 0.5)
        XCTAssertNil(BolusProposals.correctionToValidate(decision: decision, mode: .open, algorithm: .loopOriginal,
                                                         loopCorrection: 2, trioCorrection: nil))
    }

    func testTextsNeverPromiseAutomaticBoluses() {
        for mode in [LoopMode.semiClosed, .closed] {
            for text in [mode.summary, mode.realSummary] + mode.details + mode.realDetails {
                XCTAssertFalse(text.contains("bolus automatiques") && !text.contains("Aucun bolus automatique"), text)
                XCTAssertFalse(text.contains("fait lui-même les bolus"), text)
            }
        }
        let confirmation = LoopModePolicy.confirmation(to: .closed, pumpSimulated: false, automaticDeliveryAllowed: true)
        XCTAssertTrue(confirmation.message.contains("Aucun bolus automatique"))
    }

    func testNightForbidsAutomaticBasalRaisesOnly() {
        XCTAssertFalse(NightAutomaticDosing.allowsTempBasal(rate: 1.2, duration: 1800, scheduled: 0.75))
        XCTAssertTrue(NightAutomaticDosing.allowsTempBasal(rate: 0.75, duration: 1800, scheduled: 0.75))
        XCTAssertTrue(NightAutomaticDosing.allowsTempBasal(rate: 0.3, duration: 1800, scheduled: 0.75))
        XCTAssertTrue(NightAutomaticDosing.allowsTempBasal(rate: 0, duration: 0, scheduled: nil), "retour au programme")
        XCTAssertFalse(NightAutomaticDosing.allowsTempBasal(rate: 0.3, duration: 1800, scheduled: nil))
        XCTAssertFalse(NightAutomaticDosing.allowsTempBasal(rate: .nan, duration: 1800, scheduled: 0.75))
    }
}
