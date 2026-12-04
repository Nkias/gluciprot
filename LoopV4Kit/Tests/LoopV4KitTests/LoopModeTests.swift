import XCTest
@testable import LoopV4Kit

/// Mode de boucle (§ 2 bis) : enregistrement, règles du fantôme, bandeau, coupure de basale déclarée,
/// propositions de basale avec une pompe simulée, et jamais d'envoi automatique.
final class LoopModeTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUp() {
        super.setUp()
        // Tests écrits pour les plafonds du cahier du 1er novembre (ceux en vigueur : `DoseLimitsTests`).
        DoseLimits.current = .spec
        suiteName = "loopv4-modes-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopv4-modes-\(UUID().uuidString)")
    }

    override func tearDown() {
        DoseLimits.current = .november15
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    /// Lundi 2 novembre 2026.
    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    // MARK: Enregistrement du mode

    func testDefaultModeIsOpenLoop() {
        XCTAssertEqual(LoopModeStore(defaults: defaults).mode, .open)
        XCTAssertEqual(LoopMode.default, .open)
    }

    func testModeIsPersisted() {
        let store = LoopModeStore(defaults: defaults)
        store.set(.semiClosed, now: at(9, 0))
        XCTAssertEqual(LoopModeStore(defaults: defaults).mode, .semiClosed, "relu par un autre lecteur")
        XCTAssertEqual(store.changedAt, at(9, 0))
        store.set(.closed)
        XCTAssertEqual(LoopModeStore(defaults: defaults).mode, .closed)
    }

    func testUnknownStoredValueFallsBackToOpenLoop() {
        defaults.set("turbo", forKey: LoopModeStore.key)
        XCTAssertEqual(LoopModeStore(defaults: defaults).mode, .open)
    }

    // MARK: Qui pilote la pompe

    /// Rien d'enregistré, ou valeur inconnue : le PDM pilote (rien n'est envoyé à la pompe).
    func testPumpPilotDefaultsToPDM() {
        XCTAssertEqual(PumpPilot.default, .pdm)
        XCTAssertTrue(PumpPilotStore(defaults: defaults).pilotedByPDM)
        defaults.set("medtrum", forKey: PumpPilotStore.key)
        XCTAssertEqual(PumpPilotStore(defaults: defaults).pilot, .pdm)
    }

    func testPumpPilotIsPersistedAndWritesOnlyItsKey() {
        let before = Set(defaults.dictionaryRepresentation().keys)
        PumpPilotStore(defaults: defaults).set(.loop)
        XCTAssertEqual(PumpPilotStore(defaults: defaults).pilot, .loop, "relu par un autre lecteur")
        XCTAssertFalse(PumpPilotStore(defaults: defaults).pilotedByPDM)
        XCTAssertEqual(Set(defaults.dictionaryRepresentation().keys).subtracting(before),
                       [PumpPilotStore.key, PumpPilotStore.changedAtKey])
        PumpPilotStore(defaults: defaults).set(.pdm)
        XCTAssertTrue(PumpPilotStore(defaults: defaults).pilotedByPDM)
    }

    /// PDM : seuls les événements d'avant le passage au PDM et les reprises sont gardés.
    func testDriverEventsKeptOnlyBeforeSwitchOrResume() {
        let switched = at(12, 0)
        XCTAssertTrue(PumpPilotStore.keepsDriverEvent(date: at(13, 0), isResume: false, pilotedByPDM: false, changedAt: switched))
        XCTAssertTrue(PumpPilotStore.keepsDriverEvent(date: at(11, 59), isResume: false, pilotedByPDM: true, changedAt: switched))
        XCTAssertFalse(PumpPilotStore.keepsDriverEvent(date: at(12, 1), isResume: false, pilotedByPDM: true, changedAt: switched))
        XCTAssertTrue(PumpPilotStore.keepsDriverEvent(date: at(12, 1), isResume: true, pilotedByPDM: true, changedAt: switched))
        XCTAssertFalse(PumpPilotStore.keepsDriverEvent(date: at(8, 0), isResume: false, pilotedByPDM: true, changedAt: nil),
                       "PDM depuis toujours : rien du pilote")
    }

    func testModeStoreWritesOnlyItsOwnKeys() {
        let before = Set(defaults.dictionaryRepresentation().keys)
        LoopModeStore(defaults: defaults).set(.closed)
        let added = Set(defaults.dictionaryRepresentation().keys).subtracting(before)
        XCTAssertEqual(added, [LoopModeStore.key, LoopModeStore.changedAtKey],
                       "le mode ne touche à aucun autre réglage (ni la boucle fermée de Loop)")
    }

    func testTitlesAndColours() {
        XCTAssertEqual(LoopMode.allCases.map(\.title), ["Boucle ouverte", "Semi-fermée", "Fermée"])
        XCTAssertEqual(Set(LoopMode.allCases.map(\.tint)).count, 3, "une couleur par mode")
    }

    // MARK: Envoi automatique (algorithme d'origine de Loop, depuis le 13/11/2026)

    /// Envoi seulement en semi-fermée ou fermée, avec une vraie pompe et l'accord de Loop.
    func testDeliversOnlyWithRealPumpAllowedAndNotOpen() {
        for mode in LoopMode.allCases {
            for simulated in [true, false] {
                for allowed in [true, false] {
                    let expected = mode != .open && !simulated && allowed
                    XCTAssertEqual(LoopModePolicy.deliversAutomatically(mode, pumpSimulated: simulated,
                                                                        automaticDeliveryAllowed: allowed), expected,
                                   "\(mode) pompe simulée \(simulated) envoi \(allowed)")
                }
            }
        }
    }

    /// Alerte du bolus : l'algorithme d'origine ne fait jamais les doses de repas, l'utilisateur les fait toujours.
    func testUserGivesMealBolusesWithLoopOriginal() {
        for mode in LoopMode.allCases {
            for simulated in [true, false] {
                for allowed in [true, false] {
                    for algorithm in AutomaticAlgorithm.allCases {
                        XCTAssertTrue(LoopModePolicy.userGivesMealBoluses(mode, pumpSimulated: simulated,
                                                                          automaticDeliveryAllowed: allowed,
                                                                          algorithm: algorithm),
                                      "\(mode) pompe simulée \(simulated) envoi \(allowed) \(algorithm)")
                    }
                }
            }
        }
    }

    func testSimulationOnlyWhenNotDelivering() {
        for simulated in [true, false] {
            for allowed in [true, false] {
                XCTAssertFalse(LoopModePolicy.isSimulation(.open, pumpSimulated: simulated, automaticDeliveryAllowed: allowed))
                let real = !simulated && allowed
                XCTAssertEqual(LoopModePolicy.isSimulation(.semiClosed, pumpSimulated: simulated, automaticDeliveryAllowed: allowed), !real)
                XCTAssertEqual(LoopModePolicy.isSimulation(.closed, pumpSimulated: simulated, automaticDeliveryAllowed: allowed), !real)
            }
        }
    }

    /// Les trois algorithmes sont choisissables et s'enregistrent.
    func testEveryAlgorithmCanBeStored() {
        let defaults = UserDefaults(suiteName: "test.algorithm.\(UUID().uuidString)")!
        let store = AutomaticAlgorithmStore(defaults: defaults)
        XCTAssertEqual(store.algorithm, .loopOriginal)
        for algorithm in AutomaticAlgorithm.allCases {
            XCTAssertTrue(algorithm.isAvailable)
            store.set(algorithm)
            XCTAssertEqual(store.algorithm, algorithm)
        }
    }

    func testConfirmationAnnouncesRealDelivery() {
        for mode in [LoopMode.semiClosed, .closed] {
            let c = LoopModePolicy.confirmation(to: mode, pumpSimulated: false, automaticDeliveryAllowed: true)
            XCTAssertTrue(c.message.hasPrefix("Loop enverra lui-même de l'insuline"), c.message)
            XCTAssertTrue(c.message.contains("Face ID"), c.message)
        }
    }

    func testConfirmationWarnsNoInsulin() {
        for mode in [LoopMode.semiClosed, .closed] {
            let c = LoopModePolicy.confirmation(to: mode, pumpSimulated: true, automaticDeliveryAllowed: false)
            XCTAssertTrue(c.message.hasPrefix("Simulation : aucune insuline ne sera envoyée"), c.message)
            XCTAssertTrue(c.message.contains("Pompe simulée"))
        }
        let open = LoopModePolicy.confirmation(to: .open, pumpSimulated: true, automaticDeliveryAllowed: false)
        XCTAssertFalse(open.message.contains("Simulation"))
    }

    // MARK: Règles du fantôme

    func testRulesPerMode() {
        let open = GhostRules.rules(for: .open), semi = GhostRules.rules(for: .semiClosed),
            closed = GhostRules.rules(for: .closed)
        XCTAssertTrue(open.isReference)
        XCTAssertEqual(open.mealDoses, .automatic, "boucle ouverte : le fantôme reste la référence (boucle fermée seule)")
        XCTAssertEqual(semi.mealDoses, .proposed)
        XCTAssertEqual(closed.mealDoses, .automatic)
        for r in [open, semi, closed] { XCTAssertEqual(r.correctionAutomaticLimit, 5) }
        XCTAssertEqual(semi.label, "Semi-fermée (simulation)")
        XCTAssertEqual(closed.label, "Fermée (simulation)")
    }

    /// 40 déjeuners à 12 h 30 (50 g) les jours précédents : pré-bolus de 1,5 U à 12 h 15.
    private func input(_ now: Date, glucose: Double = 200, correction: Double = 0) -> GhostInput {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let meals = (1...40).map { d -> MealRecord in
            let day = cal.date(byAdding: .day, value: -d, to: now)!
            return MealRecord(date: cal.date(bySettingHour: 12, minute: 30, second: 0, of: day)!, carbs: 50,
                              moment: .lunch, id: "l\(d)")
        }
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: glucose) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: glucose) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 0,
                          loopCorrectionUnits: correction, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: meals,
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    func testClosedModeDosesMealLikeReference() {
        let reference = GhostEngine.decide(input(at(12, 15)), journal: .inMemory(), mode: .ghost)
        let closed = GhostEngine.decide(input(at(12, 15)), journal: .inMemory(), mode: .ghost,
                                        rules: .rules(for: .closed))
        XCTAssertEqual(reference.mealUnits, 1.5, accuracy: 1e-9)
        XCTAssertEqual(closed.mealUnits, reference.mealUnits, accuracy: 1e-9)
        XCTAssertEqual(closed.loopMode, .closed)
        XCTAssertNil(reference.loopMode)
        let open = GhostEngine.decide(input(at(12, 15)), journal: .inMemory(), mode: .ghost, rules: .rules(for: .open))
        XCTAssertEqual(open.mealUnits, 1.5, accuracy: 1e-9, "boucle ouverte : référence inchangée")
        XCTAssertEqual(open.loopMode, .open)
    }

    func testSemiClosedOnlyProposesMealDoses() {
        let journal = GhostJournal.inMemory()
        let semi = GhostEngine.run(input(at(12, 15)), journal: journal, mode: .ghost, rules: .rules(for: .semiClosed))
        XCTAssertEqual(semi.mealUnits, 0, "dose de repas seulement proposée")
        XCTAssertEqual(semi.proposedMealUnits, 1.5, accuracy: 1e-9)
        XCTAssertEqual(semi.totalUnits, 0, "jamais comptée comme donnée")
        XCTAssertTrue(semi.reason.contains("proposé"), semi.reason)
        XCTAssertEqual(semi.loopMode, .semiClosed)
        XCTAssertTrue(GhostDayReport.isNotable(semi, previousLocks: nil))
        // Relu depuis le fichier : mode et proposition gardés.
        let data = try! JSONEncoder().encode(semi)
        let decoded = try! JSONDecoder().decode(GhostDecision.self, from: data)
        XCTAssertEqual(decoded.loopMode, .semiClosed)
        XCTAssertEqual(decoded.proposedMealUnits, 1.5, accuracy: 1e-9)
        // Boucle suivante : la même dose n'est pas reproposée.
        let next = GhostEngine.decide(input(at(12, 20)), journal: journal, mode: .ghost, rules: .rules(for: .semiClosed))
        XCTAssertLessThan(next.proposedMealUnits, 1.5)
    }

    func testSemiClosedCorrectsAutomatically() {
        // 15 h, glycémie 260 stable, correction de Loop 3 U : 40 % = 1,2 → 1 U au plus.
        let semi = GhostEngine.decide(input(at(15, 0), glucose: 260, correction: 3), journal: .inMemory(), mode: .ghost,
                                      rules: .rules(for: .semiClosed))
        XCTAssertEqual(semi.correctionUnits, 1, accuracy: 1e-9)
        XCTAssertFalse(semi.needsValidation)
        let big = GhostEngine.decide(input(at(15, 0), glucose: 260, correction: 6), journal: .inMemory(), mode: .ghost,
                                     rules: .rules(for: .semiClosed))
        XCTAssertEqual(big.correctionUnits, 0)
        XCTAssertTrue(big.needsValidation, "au-delà de 5 U : validation")
    }

    func testOldDecisionWithoutModeStillReadable() throws {
        let json = #"{"date":0,"correctionUnits":0,"mealUnits":0,"locks":[],"reason":"","realBolusUnits":0,"insulinOnBoard":0,"loopMode":"inconnu"}"#
        let d = try JSONDecoder().decode(GhostDecision.self, from: Data(json.utf8))
        XCTAssertNil(d.loopMode)
        XCTAssertEqual(d.proposedMealUnits, 0)
    }

    // MARK: Bandeau

    func testBannerPerModeAndPump() {
        let now = at(10, 0)
        for simulated in [true, false] {
            let open = LoopModeBanner.make(mode: .open, pumpSimulated: simulated, automaticDeliveryAllowed: false,
                                           cut: nil, now: now, timeZone: paris)
            XCTAssertEqual(open.title, "Boucle ouverte")
            XCTAssertNil(open.badge, "boucle ouverte : pas de « Simulation »")
            XCTAssertEqual(open.tint, .blue)
            XCTAssertEqual(open.lines.contains(LoopModeBanner.pumpSimulatedLine), simulated)
            for mode in [LoopMode.semiClosed, .closed] {
                let b = LoopModeBanner.make(mode: mode, pumpSimulated: simulated, automaticDeliveryAllowed: false,
                                            cut: nil, now: now, timeZone: paris)
                XCTAssertEqual(b.title, mode.title)
                XCTAssertEqual(b.badge, "Simulation")
                XCTAssertTrue(b.lines.contains(simulated ? LoopModeBanner.pumpSimulatedLine : LoopModeBanner.simulationLine))
                XCTAssertEqual(b.lines.contains(LoopModeBanner.simulationLine), !simulated, "une seule ligne de simulation")
                XCTAssertEqual(b.cutButton, simulated ? "Couper la basale" : "Suspendre la basale")
            }
        }
        // Vraie pompe pilotée par Loop, algorithme d'origine : plus de « Simulation », lignes du pilotage réel.
        let real = LoopModeBanner.make(mode: .closed, pumpSimulated: false, automaticDeliveryAllowed: true, cut: nil,
                                       now: now, timeZone: paris)
        XCTAssertNil(real.badge)
        XCTAssertEqual(real.lines, LoopMode.closed.realDetails)
        XCTAssertTrue(real.accessibilityText.contains("Fermée"))
    }

    func testBannerShowsCutAndResumeButton() {
        let cut = BasalCut(start: at(10, 0), duration: .minutes30, mode: .open, kind: .declaration, pumpSimulated: true)
        let b = LoopModeBanner.make(mode: .open, pumpSimulated: true, automaticDeliveryAllowed: false, cut: cut,
                                    now: at(10, 7), timeZone: paris)
        XCTAssertEqual(b.cutButton, "Reprendre la basale")
        XCTAssertTrue(b.cutActive)
        XCTAssertTrue(b.lines.contains("Basale coupée · encore 23 min (jusqu'à 10:30)"), "\(b.lines)")
        let after = LoopModeBanner.make(mode: .open, pumpSimulated: true, automaticDeliveryAllowed: false, cut: cut,
                                        now: at(10, 31), timeZone: paris)
        XCTAssertEqual(after.cutButton, "Couper la basale")
        XCTAssertFalse(after.lines.contains { $0.hasPrefix("Basale coupée") })
    }

    /// 04/12/2026 : « Suspendre la basale » (basale à 0 maintenue par Loop), et vraie suspension de la pompe dite.
    func testZeroTempBasalCutAndRealSuspension() {
        let cut = BasalCut(start: at(10, 0), duration: .minutes30, mode: .closed, kind: .zeroTempBasal, pumpSimulated: false)
        XCTAssertFalse(cut.isDeclared)
        XCTAssertEqual(cut.statusText(now: at(10, 10), timeZone: paris), "Basale suspendue (à 0) · encore 20 min (jusqu'à 10:30)")
        XCTAssertEqual(BasalCutPolicy.sheetTitle(.zeroTempBasal), "Suspendre la basale")
        XCTAssertEqual(BasalCutPolicy.endNotification(.zeroTempBasal).body, "Fin de la suspension : la basale programmée a repris")
        XCTAssertEqual(BasalCutPolicy.reminderOffsets(.zeroTempBasal), BasalCutPolicy.untilResumeReminders)
        let during = LoopModeBanner.make(mode: .closed, pumpSimulated: false, automaticDeliveryAllowed: true, cut: cut,
                                         now: at(10, 10), timeZone: paris)
        XCTAssertEqual(during.cutButton, "Reprendre la basale")
        XCTAssertFalse(during.pumpSuspended)
        // Pompe vraiment suspendue (changement de patch) : dit en premier, bouton « Reprendre la pompe ».
        let suspended = LoopModeBanner.make(mode: .closed, pumpSimulated: false, automaticDeliveryAllowed: true, cut: nil,
                                            now: at(10, 10), timeZone: paris, pumpSuspended: true)
        XCTAssertEqual(suspended.lines.first, LoopModeBanner.pumpSuspendedLine)
        XCTAssertEqual(suspended.cutButton, "Reprendre la pompe")
        XCTAssertTrue(suspended.pumpSuspended)
        XCTAssertTrue(suspended.cutActive)
        // Pompe sur le PDM : Loop ne voit pas sa suspension, rien n'est dit.
        let pdm = LoopModeBanner.make(mode: .open, pumpSimulated: true, automaticDeliveryAllowed: false, cut: nil,
                                      now: at(10, 10), timeZone: paris, pumpSuspended: true)
        XCTAssertFalse(pdm.pumpSuspended)
    }

    // MARK: Coupure de basale

    func testCutDurations() {
        let all = BasalCutDuration.allCases
        XCTAssertEqual(all.count, 17)
        XCTAssertEqual(all.prefix(5).map(\.label), ["15 min", "30 min", "45 min", "1 h", "1 h 15"])
        XCTAssertEqual(all.suffix(2).map(\.label), ["4 h", "Jusqu'à reprise"])
        XCTAssertEqual(all.map(\.seconds).compactMap { $0 }, stride(from: 900.0, through: 14400, by: 900).map { $0 })
        XCTAssertNil(BasalCutDuration.untilResume.seconds)
        // Toujours un multiple de 15 min, entre 15 min et 4 h.
        XCTAssertEqual(BasalCutDuration.minutes(50).minutes, 45)
        XCTAssertEqual(BasalCutDuration.minutes(0).minutes, 15)
        XCTAssertEqual(BasalCutDuration.minutes(600).minutes, 240)
        XCTAssertEqual(BasalCutDuration.hour1.minutes, 60)
    }

    func testCutRemainingTimeAndAutomaticResume() {
        let cut = BasalCut(start: at(10, 0), duration: .hour1, mode: .semiClosed, kind: .simulatedOrder,
                           pumpSimulated: true)
        XCTAssertEqual(cut.plannedEnd, at(11, 0))
        XCTAssertEqual(cut.remaining(now: at(10, 20)), 40 * 60)
        XCTAssertTrue(cut.isActive(now: at(10, 59)))
        XCTAssertFalse(cut.needsAutomaticResume(now: at(10, 59)))
        XCTAssertFalse(cut.isActive(now: at(11, 0)))
        XCTAssertTrue(cut.needsAutomaticResume(now: at(11, 0)))
        XCTAssertEqual(cut.statusText(now: at(10, 20), timeZone: paris), "Basale coupée · encore 40 min (jusqu'à 11:00)")
        XCTAssertEqual(BasalCutPolicy.durationText(90 * 60), "1 h 30")
        XCTAssertEqual(BasalCutPolicy.durationText(61), "2 min")

        // Vraie pompe « jusqu'à reprise » : jamais reprise seule (la déclarée : 4 h, voir DeclaredCutLimitTests).
        let open = BasalCut(start: at(10, 0), duration: .untilResume, mode: .open, kind: .pumpCommand, pumpSimulated: false)
        XCTAssertNil(open.plannedEnd)
        XCTAssertTrue(open.isActive(now: at(23, 0)))
        XCTAssertNil(open.remaining(now: at(11, 0)))
        XCTAssertFalse(open.needsAutomaticResume(now: at(23, 0)), "jusqu'à reprise : jamais repris seul")
        XCTAssertEqual(open.statusText(now: at(11, 0), timeZone: paris), "Basale coupée depuis 10:00, jusqu'à reprise")
    }

    func testRecordedEndNeverLongerThanChosen() {
        let cut = BasalCut(start: at(10, 0), duration: .minutes30, mode: .open, kind: .declaration, pumpSimulated: true)
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(10, 10)), at(10, 10), "reprise avant la fin")
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(13, 0)), at(10, 30),
                       "Loop endormi à la fin prévue : la coupure n'est pas allongée")
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(9, 0)), at(10, 0), "horloge revenue en arrière")
    }

    func testCutKindPerModeAndPump() {
        XCTAssertEqual(BasalCutPolicy.kind(mode: .open, pumpSimulated: true), .declaration)
        XCTAssertEqual(BasalCutPolicy.kind(mode: .semiClosed, pumpSimulated: true), .simulatedOrder)
        XCTAssertEqual(BasalCutPolicy.kind(mode: .closed, pumpSimulated: true), .simulatedOrder)
        for mode in LoopMode.allCases {
            // 04/12/2026 : vraie pompe = basale temporaire à 0 maintenue par Loop, jamais la pompe suspendue.
            XCTAssertEqual(BasalCutPolicy.kind(mode: mode, pumpSimulated: false), .zeroTempBasal)
            XCTAssertTrue(BasalCutPolicy.isAllowed(mode: mode, automaticDeliveryAllowed: false),
                          "couper n'injecte rien : toujours permis")
        }
        XCTAssertFalse(BasalCutPolicy.deliversInsulin)
        XCTAssertEqual(BasalCutPolicy.sheetTitle(.declaration), "J'ai coupé la basale sur le PDM")
        XCTAssertTrue(BasalCutPolicy.startNotice(.simulatedOrder, duration: .hour1)
            .hasPrefix("Pompe simulée : fais-le aussi sur le PDM"))
        XCTAssertEqual(BasalCutPolicy.endNotification(.declaration).body, "Fin de la coupure : reprends la basale sur le PDM")
        XCTAssertEqual(BasalCutPolicy.endNotification(.simulatedOrder).body, "Fin de la coupure : reprends la basale sur le PDM")
    }

    func testCutStoreOneAtATimeAndFinish() {
        let store = BasalCutStore(fileURL: directory.appendingPathComponent("basal-cuts.json"))
        XCTAssertNil(store.current)
        let cut = BasalCut(start: at(10, 0), duration: .minutes30, mode: .open, kind: .declaration, pumpSimulated: true,
                           recordIdentifier: "loopv4-coupure-1")
        XCTAssertTrue(store.start(cut))
        XCTAssertFalse(store.start(BasalCut(start: at(10, 5), duration: .hour1, mode: .open, kind: .declaration,
                                            pumpSimulated: true)), "une seule coupure à la fois")
        let reread = BasalCutStore(fileURL: store.fileURL)
        XCTAssertEqual(reread.current?.id, cut.id)
        let done = reread.finish(id: cut.id, at: at(12, 0), reason: .planned)
        XCTAssertEqual(done?.end, at(10, 30))
        XCTAssertEqual(done?.endReason, .planned)
        XCTAssertNil(BasalCutStore(fileURL: store.fileURL).current)
        XCTAssertNil(reread.finish(id: cut.id, at: at(12, 0), reason: .resumed), "déjà reprise")
    }

    func testCorruptCutFileKeptAside() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("basal-cuts.json")
        try Data("pas du json".utf8).write(to: url)
        let store = BasalCutStore(fileURL: url)
        XCTAssertNil(store.current)
        XCTAssertTrue(store.start(BasalCut(start: at(10, 0), duration: .minutes15, mode: .open, kind: .declaration,
                                           pumpSimulated: true)))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(names.contains { $0.contains("illisible") }, "\(names)")
    }

    // MARK: Propositions de basale avec une pompe simulée

    func testProposalOnSimulatedPumpIsDeclaration() {
        let p = TempBasalProposal(date: at(10, 0), rate: 0.4, scheduled: 0.9, glucose: 85, trend: "en baisse",
                                  pumpSimulated: true)
        XCTAssertTrue(p.isDeclaration)
        XCTAssertTrue(p.message.hasPrefix("Pompe simulée : à faire sur le PDM. "), p.message)
        let confirmation = ProposalPolicy.declarationConfirmation(p, duration: 1800)
        XCTAssertEqual(confirmation.title, "Noté : à faire sur le PDM")
        XCTAssertTrue(confirmation.body.contains("Loop n'envoie rien"))
        let real = TempBasalProposal(date: at(10, 0), rate: 0.4, scheduled: 0.9, glucose: 85, trend: nil)
        XCTAssertFalse(real.isDeclaration)
        XCTAssertFalse(real.message.contains("PDM"))
    }

    func testDeclaredEventIsAnAnswerNotARunningRaise() {
        let log = ProposalLog(fileURL: directory.appendingPathComponent("p.json"))
        let p = TempBasalProposal(date: at(10, 0), rate: 1.5, scheduled: 0.9, glucose: 200, trend: nil, pumpSimulated: true)
        log.append(ProposalEvent(date: at(10, 0), kind: .proposed, proposal: p))
        log.append(ProposalEvent(date: at(10, 1), kind: .declared, proposal: p))
        XCTAssertTrue(log.isAnswered(p.id))
        XCTAssertNil(log.runningRaise(now: at(10, 5)), "une déclaration n'est jamais une basale envoyée")
        let row = GhostDayReport.build(journal: .inMemory(), proposals: log.events, day: at(0, 0), timeZone: paris).proposals.first
        XCTAssertEqual(row?.outcomeText, "notée, à faire sur le PDM")
    }
}

/// Coupure déclarée « jusqu'à reprise » limitée à 4 h, et annulable 10 min (décision du 2 novembre).
final class DeclaredCutLimitTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    private func declared(_ duration: BasalCutDuration, kind: BasalCutKind = .declaration) -> BasalCut {
        BasalCut(start: at(10, 0), duration: duration, mode: .open, kind: kind, pumpSimulated: kind != .pumpCommand)
    }

    func testUntilResumeDeclaredEndsAfterFourHours() {
        for kind in [BasalCutKind.declaration, .simulatedOrder] {
            let cut = declared(.untilResume, kind: kind)
            XCTAssertTrue(cut.endsAtDeclaredLimit)
            XCTAssertEqual(cut.latestEnd, at(14, 0))
            XCTAssertTrue(cut.isActive(now: at(13, 59)))
            XCTAssertFalse(cut.needsAutomaticResume(now: at(13, 59)))
            XCTAssertFalse(cut.isActive(now: at(14, 0)))
            XCTAssertTrue(cut.needsAutomaticResume(now: at(14, 0)))
        }
    }

    func testKilledAppClosesAtStartPlusFourHours() {
        // Relancement le soir : la coupure est close à 14 h, jamais à l'heure du relancement.
        let cut = declared(.untilResume)
        XCTAssertTrue(cut.needsAutomaticResume(now: at(22, 0)))
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(22, 0)), at(14, 0))
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(11, 0)), at(11, 0), "reprise avant 4 h : à l'heure")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cuts-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BasalCutStore(fileURL: url)
        XCTAssertTrue(store.start(cut))
        let done = BasalCutStore(fileURL: url).finish(id: cut.id, at: at(22, 0), reason: .limit)
        XCTAssertEqual(done?.end, at(14, 0))
        XCTAssertEqual(done?.endReason, .limit)
    }

    func testFixedDurationsAndRealPumpUnchanged() {
        XCTAssertEqual(declared(.hours2).latestEnd, at(12, 0))
        XCTAssertFalse(declared(.hours2).endsAtDeclaredLimit)
        let pump = declared(.untilResume, kind: .pumpCommand)
        XCTAssertNil(pump.latestEnd, "vraie pompe : jusqu'à reprise, sans fin d'office")
        XCTAssertFalse(pump.needsAutomaticResume(now: at(23, 0)))
        XCTAssertEqual(BasalCutPolicy.reminderOffsets(.pumpCommand), [3600, 7200, 10800, 14400, 21600])
        XCTAssertEqual(BasalCutPolicy.reminderOffsets(.declaration), [3600, 7200, 10800])
    }

    func testLimitNotificationText() {
        XCTAssertEqual(BasalCutPolicy.declaredLimitNotification.body,
                       "Coupure déclarée terminée après 4 h : la basale est comptée comme reprise. Si elle est encore coupée sur le PDM, redéclare-la.")
        XCTAssertEqual(declared(.untilResume).statusText(now: at(11, 0), timeZone: paris),
                       "Basale coupée depuis 10:00, jusqu'à reprise (comptée jusqu'à 14:00 au plus)")
    }

    func testCancelDeclarationWithinTenMinutes() {
        let cut = declared(.hour1)
        XCTAssertTrue(cut.canCancelDeclaration(now: at(10, 9)))
        XCTAssertFalse(cut.canCancelDeclaration(now: at(10, 10)), "10 min passées")
        XCTAssertFalse(declared(.hour1, kind: .pumpCommand).canCancelDeclaration(now: at(10, 1)),
                       "vraie pompe : rien à annuler, c'est une vraie suspension")
        let banner = LoopModeBanner.make(mode: .open, pumpSimulated: true, automaticDeliveryAllowed: false, cut: cut,
                                         now: at(10, 5), timeZone: paris)
        XCTAssertEqual(banner.cancelButton, "Annuler la déclaration")
        XCTAssertNil(LoopModeBanner.make(mode: .open, pumpSimulated: true, automaticDeliveryAllowed: false, cut: cut,
                                         now: at(10, 20), timeZone: paris).cancelButton)
        // Annulée : close à son début, durée nulle comptée.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cuts-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BasalCutStore(fileURL: url)
        XCTAssertTrue(store.start(cut))
        let cancelled = store.finish(id: cut.id, at: cut.start, reason: .cancelled)
        XCTAssertEqual(cancelled?.end, cut.start)
        XCTAssertNil(store.current)
    }
}

/// Revue de sécurité du 2 novembre : I1 (suspension jamais écrite avec une fin future), I2 (pompe simulée : baisses
/// seulement), I3 (suspensions orphelines closes).
final class CutSafetyReviewTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    // MARK: I1

    func testRecordIsWrittenOpenAndClosedNeverInTheFuture() {
        for duration in BasalCutDuration.allCases {
            let cut = BasalCut(start: at(10, 0), duration: duration, mode: .open, kind: .declaration,
                               pumpSimulated: true)
            XCTAssertEqual(BasalCutPolicy.openRecordEnd(cut), cut.start, "\(duration) : écrite ouverte")
            // Fermeture à n'importe quel moment : jamais après maintenant, jamais après la fin choisie.
            for minutes in [0.0, 5, 14, 15, 29, 31, 59, 61, 119, 121, 239, 241, 600] {
                let now = cut.start.addingTimeInterval(minutes * 60)
                let end = BasalCutPolicy.recordedEnd(cut, resumedAt: now)
                XCTAssertLessThanOrEqual(end, now, "\(duration) à +\(minutes) min")
                XCTAssertLessThanOrEqual(end, cut.latestEnd ?? now)
                XCTAssertGreaterThanOrEqual(end, cut.start)
            }
        }
    }

    func testCatchUpAfterSleepClosesAtExactPlannedEnd() {
        let cut = BasalCut(start: at(10, 0), duration: .minutes30, mode: .open, kind: .declaration, pumpSimulated: true)
        XCTAssertTrue(cut.needsAutomaticResume(now: at(15, 0)))
        XCTAssertEqual(BasalCutPolicy.recordedEnd(cut, resumedAt: at(15, 0)), at(10, 30), "jamais plus tard")
    }

    // MARK: I2

    func testSimulatedPumpOnlyLowerOrCut() {
        XCTAssertTrue(ProposalPolicy.simulatedPumpAllows(rate: 0, scheduled: 0.9, current: nil), "coupure")
        XCTAssertTrue(ProposalPolicy.simulatedPumpAllows(rate: 0.4, scheduled: 0.9, current: 0.9), "baisse")
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: 1.5, scheduled: 0.9, current: 0.9), "hausse")
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: 1.5, scheduled: 0.9, current: nil), "hausse")
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: 0.9, scheduled: 0.9, current: 0),
                       "reprise après une coupure : plus d'insuline, pas proposée")
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: 0.5, scheduled: 0.9, current: 0.2), "remontée")
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: .nan, scheduled: 0.9, current: nil))
        XCTAssertFalse(ProposalPolicy.simulatedPumpAllows(rate: 0.4, scheduled: .infinity, current: nil))
    }

    // MARK: I3

    private func cut(_ id: String?) -> BasalCut {
        BasalCut(start: at(10, 0), duration: .untilResume, mode: .open, kind: .declaration, pumpSimulated: true,
                 recordIdentifier: id)
    }

    func testOrphanClosedAtStartPlusFourHoursOrNow() {
        let id = BasalCutPolicy.recordPrefix + "A"
        XCTAssertEqual(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(8, 0), current: nil,
                                                      now: at(20, 0)), at(12, 0))
        XCTAssertEqual(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(8, 0), current: nil,
                                                      now: at(9, 0)), at(9, 0))
        XCTAssertEqual(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(8, 0), current: nil,
                                                      now: at(7, 0)), at(8, 0), "horloge en arrière")
    }

    func testCurrentCutRecordIsNotOrphanOthersAre() {
        let id = BasalCutPolicy.recordPrefix + "A"
        XCTAssertNil(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(10, 0), current: cut(id),
                                                    now: at(11, 0)))
        XCTAssertNotNil(BasalCutPolicy.orphanClosingEnd(recordIdentifier: BasalCutPolicy.recordPrefix + "B",
                                                       recordStart: at(9, 0), current: cut(id), now: at(11, 0)))
        var finished = cut(id)
        finished.end = at(10, 30)
        XCTAssertNotNil(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(10, 0),
                                                       current: finished, now: at(11, 0)))
        XCTAssertNil(BasalCutPolicy.orphanClosingEnd(recordIdentifier: "autre-dose", recordStart: at(9, 0),
                                                    current: nil, now: at(11, 0)), "pas une suspension v4")
    }

    func testMissingOrCorruptFileMakesEveryOpenRecordOrphan() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orphan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("basal-cuts.json")
        let id = BasalCutPolicy.recordPrefix + "A"
        // Fichier absent.
        XCTAssertNil(BasalCutStore(fileURL: url).current)
        XCTAssertEqual(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(10, 0),
                                                      current: BasalCutStore(fileURL: url).current, now: at(18, 0)),
                       at(14, 0))
        // Fichier illisible, alors qu'une coupure était en cours.
        let store = BasalCutStore(fileURL: url)
        XCTAssertTrue(store.start(cut(id)))
        XCTAssertNotNil(store.current)
        try Data("abîmé".utf8).write(to: url)
        XCTAssertNil(BasalCutStore(fileURL: url).current)
        XCTAssertEqual(BasalCutPolicy.orphanClosingEnd(recordIdentifier: id, recordStart: at(10, 0),
                                                      current: BasalCutStore(fileURL: url).current, now: at(11, 0)),
                       at(11, 0))
    }
}
