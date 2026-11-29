import XCTest
@testable import LoopV4Kit

final class BolusProposalsTests: XCTestCase {

    /// Tests écrits quand la boucle fermée faisait des bolus automatiques : règle levée (voir `NoAutomaticBolusTests`).
    override func invokeTest() {
        let saved = AutomaticBolus.allowed
        AutomaticBolus.allowed = true
        defer { AutomaticBolus.allowed = saved }
        super.invokeTest()
    }
    private let t0 = Date(timeIntervalSinceReferenceDate: 815_000_000)

    private func decision(at minutes: Double, meal: Double = 0, validation: Double? = nil,
                          locks: [SafetyLock] = [], alert: MealAlert? = nil) -> GhostDecision {
        var d = GhostDecision(date: t0.addingTimeInterval(minutes * 60), correctionUnits: 0, mealUnits: 0, locks: locks,
                              detectedMeal: nil, reason: "test", realBolusUnits: 0, glucose: 210, insulinOnBoard: 1,
                              needsValidation: validation != nil, alert: alert)
        d.proposedMealUnits = meal
        d.validationUnits = validation
        return d
    }

    func testProposalFromDecision() throws {
        let meal = try XCTUnwrap(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .semiClosed, simulated: false))
        XCTAssertEqual(meal.kind, .meal)
        XCTAssertEqual(meal.units, 1.5)
        XCTAssertEqual(meal.title, "Dose de repas proposée : 1,5 U")
        XCTAssertEqual(meal.expires, t0.addingTimeInterval(600))
        let correction = try XCTUnwrap(BolusProposals.proposal(from: decision(at: 0, validation: 1), mode: .closed, simulated: false, correction: 1))
        XCTAssertEqual(correction.kind, .correction)
        XCTAssertEqual(correction.units, 1)
        // Jamais en boucle ouverte, avec un verrou, une alerte, ou sans dose.
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .open, simulated: false))
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0, meal: 1.5, locks: [.night]), mode: .semiClosed, simulated: false))
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0, meal: 1.5, alert: .falling), mode: .semiClosed, simulated: false))
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0), mode: .closed, simulated: false))
        var rebuilt = decision(at: 0, meal: 1.5)
        rebuilt.reconstructed = true
        XCTAssertNil(BolusProposals.proposal(from: rebuilt, mode: .semiClosed, simulated: false))
        XCTAssertEqual(BolusProposals.proposal(from: decision(at: 0, meal: 3.5), mode: .semiClosed, simulated: false)?.units, 2,
                       "plafond absolu dès la proposition")
    }

    /// Semi-fermée (19/11/2026) : toute correction de l'algorithme choisi est à valider, 5 U au plus.
    func testCorrectionToValidateFollowsTheChosenAlgorithm() throws {
        var d = decision(at: 0)
        d.correctionUnits = 1.2
        func units(_ mode: LoopMode, _ algorithm: AutomaticAlgorithm, loop: Double = 2.93, trio: Double? = 0.4,
                   _ decision: GhostDecision? = nil) -> Double? {
            BolusProposals.correctionToValidate(decision: decision ?? d, mode: mode, algorithm: algorithm,
                                                loopCorrection: loop, trioCorrection: trio)
        }
        XCTAssertEqual(try XCTUnwrap(units(.semiClosed, .loopOriginal)), 2.9, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(units(.semiClosed, .custom)), 1.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(units(.semiClosed, .trio)), 0.4, accuracy: 1e-9)
        XCTAssertNil(units(.semiClosed, .trio, trio: nil), "Trio ne pilote pas : rien")
        XCTAssertEqual(units(.semiClosed, .loopOriginal, loop: 8.4), 5, "plafond de 5 U")
        XCTAssertNil(units(.semiClosed, .loopOriginal, loop: 0))
        XCTAssertNil(units(.semiClosed, .loopOriginal, loop: .nan))
        XCTAssertNil(units(.semiClosed, .loopOriginal, loop: 0.03), "sous le pas de la pompe")
        // Sur mesure : la dose ordinaire quand il demande une validation.
        XCTAssertEqual(units(.semiClosed, .custom, decision(at: 0, validation: 1)), 1)
        // Fermée : seulement la validation du sur mesure ; ouverte : jamais.
        XCTAssertNil(units(.closed, .loopOriginal))
        XCTAssertNil(units(.closed, .loopOriginal, decision(at: 0, validation: 1)))
        XCTAssertEqual(units(.closed, .custom, decision(at: 0, validation: 1)), 1)
        XCTAssertNil(units(.open, .loopOriginal))

        // La proposition : correction, 5 U au plus, jamais sous verrou ; le repas passe avant.
        let p = try XCTUnwrap(BolusProposals.proposal(from: d, mode: .semiClosed, simulated: true, correction: 2.9,
                                                      source: "Algorithme d'origine de Loop"))
        XCTAssertEqual(p.kind, .correction)
        XCTAssertEqual(p.units, 2.9)
        XCTAssertTrue(p.reason.hasPrefix("Calcul : Algorithme d'origine de Loop. "))
        XCTAssertEqual(BolusProposals.proposal(from: d, mode: .semiClosed, simulated: true, correction: 9)?.units, 5)
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0, locks: [.night]), mode: .semiClosed, simulated: true, correction: 2))
        XCTAssertNil(BolusProposals.proposal(from: d, mode: .open, simulated: true, correction: 2))
        XCTAssertEqual(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .semiClosed, simulated: true, correction: 2)?.kind, .meal)

        // Revérification : baissée si la correction a baissé, retirée si elle a disparu, gardée si non recalculable.
        let now = t0.addingTimeInterval(6 * 60)
        XCTAssertEqual(BolusProposals.check(p, latest: decision(at: 5), latestCorrection: 1.5, now: now), .give(1.5))
        XCTAssertEqual(BolusProposals.check(p, latest: decision(at: 5), latestCorrection: 4, now: now), .give(2.9))
        XCTAssertEqual(BolusProposals.check(p, latest: decision(at: 5), latestCorrection: nil, now: now), .give(2.9))
        guard case .noLongerNeeded = BolusProposals.check(p, latest: decision(at: 5), latestCorrection: 0, now: now) else {
            return XCTFail("correction disparue")
        }
        var big = p
        big.units = 5.5
        guard case .noLongerNeeded = BolusProposals.check(big, latest: nil, now: t0) else { return XCTFail("plafond 5 U") }
    }

    /// Repas saisi ou estimé (19/11/2026) : proposé en semi-fermée et en fermée, même sous 120 mg/dL.
    func testEnteredMealProposal() throws {
        func make(_ units: Double, maxBolus: Double = 20, mode: LoopMode = .closed) -> BolusProposal? {
            BolusProposals.mealProposal(units: units, maxBolus: maxBolus, glucose: 110, reason: "Repas saisi", mode: mode,
                                        simulated: false, now: t0)
        }
        let p = try XCTUnwrap(make(8.57))
        XCTAssertEqual(p.kind, .enteredMeal)
        XCTAssertEqual(p.units, 8.55, accuracy: 1e-9)
        XCTAssertEqual(p.title, "Dose de repas proposée : 8,55 U")
        XCTAssertNotNil(make(3, mode: .semiClosed))
        XCTAssertNil(make(3, mode: .open))
        XCTAssertNil(make(0))
        XCTAssertNil(make(.nan))
        XCTAssertNil(make(3, maxBolus: .nan))
        XCTAssertEqual(make(30, maxBolus: 20)?.units, 20, "bolus maximal de Loop")
        XCTAssertEqual(make(30, maxBolus: 40)?.units, 25, "plafond absolu")
        // Seul le verrou de glycémie sous 120 est levé.
        XCTAssertEqual(BolusProposals.blocking([.lowGlucose, .falling], for: .enteredMeal), [.falling])
        XCTAssertEqual(BolusProposals.blocking([.lowGlucose], for: .correction), [.lowGlucose])
        XCTAssertEqual(BolusProposals.blocking([.lowGlucose], for: .meal), [.lowGlucose])
        let now = t0.addingTimeInterval(6 * 60)
        XCTAssertEqual(BolusProposals.check(p, latest: decision(at: 5, locks: [.lowGlucose]), now: now), .give(8.55))
        XCTAssertEqual(BolusProposals.check(p, latest: decision(at: 5, alert: .riseStalled), now: now), .give(8.55))
        guard case .noLongerNeeded = BolusProposals.check(p, latest: decision(at: 5, locks: [.lowGlucose, .falling]), now: now) else {
            return XCTFail("autre verrou")
        }
        // Dose de repas (29/11/2026) : valable jusqu'à 30 min après l'heure du repas (ici l'heure de la saisie).
        XCTAssertEqual(BolusProposals.check(p, latest: nil, now: t0.addingTimeInterval(600)), .give(8.55))
        XCTAssertEqual(BolusProposals.check(p, latest: nil, now: t0.addingTimeInterval(1800)), .expired)
        let later = BolusProposals.mealProposal(units: 6, maxBolus: 20, glucose: 150, reason: "", mode: .closed,
                                                simulated: false, now: t0, mealTime: t0.addingTimeInterval(20 * 60))
        XCTAssertEqual(later?.expires, t0.addingTimeInterval(50 * 60), "30 min après l'heure du repas")
        // Fermée : la correction à valider du sur mesure ne vaut que s'il est l'algorithme choisi ; ses doses de
        // repas « par habitude » aussi.
        XCTAssertNil(BolusProposals.correctionToValidate(decision: decision(at: 0, validation: 1), mode: .closed,
                                                         algorithm: .loopOriginal, loopCorrection: 3, trioCorrection: nil))
        XCTAssertNil(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .semiClosed, simulated: false, habitMeal: false))
    }

    /// À la validation : jamais plus que proposé, rien après un verrou, une alerte ou 10 min.
    func testCheckNeverRaisesTheDose() throws {
        let correction = try XCTUnwrap(BolusProposals.proposal(from: decision(at: 0, validation: 1), mode: .closed, simulated: false, correction: 1))
        let now = t0.addingTimeInterval(6 * 60)
        XCTAssertEqual(BolusProposals.check(correction, latest: decision(at: 0, validation: 1), latestCorrection: 1, now: now), .give(1))
        XCTAssertEqual(BolusProposals.check(correction, latest: nil, now: now), .give(1))
        XCTAssertEqual(BolusProposals.check(correction, latest: decision(at: 5, validation: 0.6), latestCorrection: 0.6, now: now), .give(0.6))
        XCTAssertEqual(BolusProposals.check(correction, latest: decision(at: 5, validation: 1.8), latestCorrection: 1.8, now: now), .give(1))
        guard case .noLongerNeeded = BolusProposals.check(correction, latest: decision(at: 5), latestCorrection: 0, now: now) else {
            return XCTFail("correction plus nécessaire")
        }
        guard case .noLongerNeeded(let why) = BolusProposals.check(correction, latest: decision(at: 5, validation: 1, locks: [.falling]), latestCorrection: 1, now: now) else {
            return XCTFail("verrou apparu")
        }
        XCTAssertTrue(why.contains("baisse"))
        XCTAssertEqual(BolusProposals.check(correction, latest: nil, now: t0.addingTimeInterval(600)), .expired)
        XCTAssertEqual(BolusProposals.check(correction, latest: nil, now: t0.addingTimeInterval(-300)), .expired)

        let meal = try XCTUnwrap(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .semiClosed, simulated: false))
        XCTAssertEqual(BolusProposals.check(meal, latest: decision(at: 5), now: now), .give(1.5))
        guard case .noLongerNeeded = BolusProposals.check(meal, latest: decision(at: 5, alert: .riseStalled), now: now) else {
            return XCTFail("alerte repas")
        }
    }

    /// Correction au-delà de 5 U : la dose à valider est la dose ordinaire (40 %, ≤ 1 U), jamais la complète.
    func testValidationUnitsAreTheOrdinaryDose() {
        let decision = CorrectionDecision(units: 0, needsValidation: true, reason: "x", validationUnits: 1)
        XCTAssertEqual(decision.validationUnits, 1)
        XCTAssertNil(CorrectionDecision(units: 0.4, needsValidation: false, reason: "x").validationUnits)
    }

    func testActionTexts() {
        let validated = LoopAction(date: t0, kind: .bolusValidated, mode: .semiClosed, simulated: false, units: 1.5,
                                   reason: "Envoyée par Loop")
        XCTAssertEqual(validated.summary, "Dose de 1,5 U validée et faite")
        XCTAssertFalse(validated.body(timeZone: TimeZone(identifier: "Europe/Paris")!).contains("Rien n'a été envoyé"))
        XCTAssertEqual(LoopAction(date: t0, kind: .bolusRefused, mode: .closed, simulated: true, units: 1,
                                  reason: "x").summary, "Dose de 1 U refusée")
        XCTAssertEqual(LoopAction(date: t0, kind: .bolusWithdrawn, mode: .closed, simulated: true, units: 1,
                                  reason: "x").summary, "Dose de 1 U retirée")
    }

    /// Pompe sur le PDM : la proposition est une simulation, et le reste (encodage compris).
    func testSimulatedProposal() throws {
        let p = try XCTUnwrap(BolusProposals.proposal(from: decision(at: 0, meal: 1.5), mode: .semiClosed, simulated: true))
        XCTAssertTrue(p.simulated)
        let decoded = try JSONDecoder().decode(BolusProposal.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(decoded, p)
        XCTAssertEqual(LoopAction(date: t0, kind: .bolusFailed, mode: .closed, simulated: false, units: 1,
                                  reason: "x").summary, "Dose de 1 U non envoyée")
        XCTAssertEqual(LoopAction(date: t0, kind: .bolusUncertain, mode: .closed, simulated: false, units: 1,
                                  reason: "x").summary, "Dose de 1 U peut-être injectée")
        // En simulation, le journal ne laisse jamais croire à une injection.
        let simulatedValidation = LoopAction(date: t0, kind: .bolusValidated, mode: .semiClosed, simulated: true, units: 1.5,
                                             reason: "Validée en simulation")
        XCTAssertEqual(simulatedValidation.summary, "Dose de 1,5 U validée (simulation, rien d'injecté)")
        XCTAssertTrue(simulatedValidation.body(timeZone: TimeZone(identifier: "Europe/Paris")!).contains("Rien n'a été envoyé"))
        // Au-delà de 2 U : jamais donnée.
        var big = p
        big.units = 2.5
        guard case .noLongerNeeded = BolusProposals.check(big, latest: nil, now: t0) else { return XCTFail("plafond") }
    }
}
