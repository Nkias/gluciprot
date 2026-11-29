import XCTest
@testable import LoopV4Kit

/// Diagnostic du débrief : chaque repas saisi exporté avec statut et raison, verrous documentés par la valeur
/// mesurée, trous de capteur, montées sans repas, effet du rejeu, contrôles OK / KO en tête du rapport.
final class DebriefDiagnosticsTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    /// 40 déjeuners à 12 h 30 les jours précédents : heure habituelle 12 h 30, fenêtre 12 h 15 – 13 h 15.
    private var lunchHistory: [MealRecord] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return (1...40).map {
            MealRecord(date: cal.date(byAdding: .day, value: -$0, to: at(12, 30))!, carbs: 50, moment: .lunch)
        }
    }

    private var lunch: MealRecord { MealRecord(date: at(12, 30), carbs: 65, moment: .lunch, id: "ID-GLUCIPROTE") }

    /// Glycémie du lundi 2 novembre : 110 jusqu'à 12 h 30, +2 mg/dL/min jusqu'à 13 h 30 (230), puis 230.
    private func glucose(_ date: Date) -> Double {
        let minutes = date.timeIntervalSince(at(12, 30)) / 60
        return 110 + 2 * min(max(minutes, 0), 60)
    }

    /// Journal et entrées des boucles de 10 h à 16 h (toutes les 5 min). `lock` à chaque boucle, réservoir
    /// inconnu (V7 réel) ; `sensorGap` : aucune mesure dans cet intervalle ; `withLunch` : déjeuner saisi.
    private func day(lock: SafetyLock? = .pumpUncertain, sensorGap: ClosedRange<Date>? = nil, withLunch: Bool = true,
                     recordInputs: Bool = true) -> (GhostJournal, [GhostInput]) {
        let journal = GhostJournal.inMemory()
        var inputs: [GhostInput] = []
        for step in 0...72 {
            let now = at(10, 0).addingTimeInterval(Double(step) * 300)
            let past = stride(from: 180.0, through: 0, by: -5).map { now.addingTimeInterval(-$0 * 60) }
                .filter { d in !(sensorGap?.contains(d) ?? false) }
                .map { GlucosePoint(date: $0, mgdl: glucose($0)) }
            let entered = withLunch && now >= lunch.date ? [lunch] : []
            inputs.append(GhostInput(
                date: now, timeZone: paris, glucose: past, predicted: [], insulinOnBoard: 1, loopCorrectionUnits: 0,
                sensorReliable: true, pumpReachable: true, reservoir: lock == .pumpUncertain ? nil : 100,
                bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: lunchHistory + entered,
                therapy: TherapyValues(sensitivity: 50, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
                realBolusUnits: now == lunch.date ? 6 : 0))
            journal.append(GhostDecision(date: now, correctionUnits: 0, mealUnits: 0, locks: lock.map { [$0] } ?? [],
                                         detectedMeal: nil, reason: "rien", realBolusUnits: now == lunch.date ? 6 : 0,
                                         glucose: past.last?.mgdl, insulinOnBoard: 1, enteredMeals: entered))
        }
        return (journal, recordInputs ? inputs : [])
    }

    private func diagnostics(_ journal: GhostJournal, _ inputs: [GhostInput],
                             history: [SettingsVersionRecord] = [], now: Date? = nil) -> DebriefDiagnostics {
        DebriefDiagnostics.compute(day: at(20, 0), timeZone: paris, journal: journal, inputs: inputs,
                                   settings: .default, versions: [.default], history: history, now: now)
    }

    private func check(_ d: DebriefDiagnostics, _ name: String) -> DebriefDiagnostics.Check {
        d.checks.first { $0.name.hasPrefix(name) }!
    }

    // MARK: - Export avec repas saisis

    /// Le déjeuner saisi figure dans l'export même si le fantôme ne l'a pas repéré, avec la pente, le seuil et le
    /// verrou qui l'ont empêché, l'heure habituelle et l'insuline réelle.
    func testEnteredMealExportedWithStatusAndReason() {
        let (journal, inputs) = day()
        let d = diagnostics(journal, inputs)
        XCTAssertEqual(d.enteredMeals.count, 1)
        let meal = d.enteredMeals[0]
        XCTAssertEqual(meal.status, .missed)
        XCTAssertEqual(meal.time, "12:30")
        XCTAssertEqual(meal.enteredCarbs, 65)
        XCTAssertEqual(meal.realUnits, 6)
        XCTAssertEqual(meal.usualTime, "12:30")
        XCTAssertEqual(meal.maxSlope15 ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(meal.threshold, AlgorithmSettings.default.riseSlopeInWindow)
        XCTAssertEqual(meal.inUsualWindow, true)
        XCTAssertEqual(meal.locks, ["V7"])
        XCTAssertTrue(meal.reason.contains("verrou V7"), meal.reason)
        XCTAssertTrue(check(d, "Repas saisis").ok)

        let text = DebriefExport.markdown(DebriefExport.Input(
            day: at(20, 0), timeZone: paris, journal: journal, proposals: [], settings: .default, versions: [.default],
            history: [], debriefs: [], inputs: inputs))
        XCTAssertTrue(text.contains("- lunch saisi à 12:30 | glucides saisis 65 g"), "rapport de 22 h")
        XCTAssertTrue(text.contains("manqué : montée confirmée à"), "statut et raison")
        XCTAssertTrue(text.contains(#""enteredMeals" : ["#), "JSON")
        XCTAssertTrue(text.contains("OK | Repas saisis = repas exportés : 1 saisi dans Gluciprote, 1 exporté"))
        XCTAssertFalse(text.contains("ID-GLUCIPROTE"), "aucun identifiant de repas")
        // Qualité des données en tête du rapport, avant les statistiques.
        let quality = text.range(of: "## Qualité des données")!, stats = text.range(of: "## Statistiques du jour")!
        XCTAssertTrue(quality.lowerBound < stats.lowerBound)
    }

    /// Sans verrou, le même repas est expliqué par la pente seule ; une montée sans repas saisi est signalée.
    func testRiseWithoutEnteredMealIsFlagged() {
        let (journal, inputs) = day(lock: nil, withLunch: false)
        let d = diagnostics(journal, inputs)
        XCTAssertTrue(d.enteredMeals.isEmpty)
        XCTAssertEqual(d.rises.count, 1)
        XCTAssertEqual(d.rises[0].fromGlucose, 110)
        XCTAssertNil(d.rises[0].enteredMeal)
        XCTAssertTrue(d.rises[0].result.contains("aucun repas saisi"), d.rises[0].result)
        XCTAssertFalse(d.rises[0].loops.isEmpty, "trace de la détection boucle par boucle")
        XCTAssertTrue(d.rises[0].loops.allSatisfy { $0.threshold > 0 })
    }

    /// Fenêtre d'analyse pas encore écoulée (export à 13 h) : repas non analysable, pas manqué.
    func testMealWindowNotElapsedIsUnanalysable() {
        let (journal, inputs) = day()
        let meal = diagnostics(journal, inputs, now: at(13, 0)).enteredMeals[0]
        XCTAssertEqual(meal.status, .unanalysable)
        XCTAssertTrue(meal.reason.contains("pas encore écoulée"), meal.reason)
    }

    // MARK: - Trou de capteur

    /// Aucune mesure de 12 h 20 à 13 h 20 : le repas est non analysable, le trou est listé et le contrôle KO.
    func testSensorGapMakesMealUnanalysable() {
        let (journal, inputs) = day(sensorGap: at(12, 20)...at(13, 20))
        let d = diagnostics(journal, inputs)
        let meal = d.enteredMeals[0]
        XCTAssertEqual(meal.status, .unanalysable)
        XCTAssertTrue(meal.reason.contains("trou de capteur de 12:15 à 13:25"), meal.reason)
        XCTAssertEqual(d.gaps.filter { $0.kind == "capteur" }.map(\.from), ["00:00", "12:15", "16:00"],
                       "nuit sans entrée, trou du déjeuner, fin de journée")
        let sensor = check(d, "Trous de capteur listés")
        XCTAssertEqual(sensor.state, .ok, "un trou se liste, il ne bloque pas les corrections")
        XCTAssertTrue(sensor.detail.contains("12:15 → 13:25"), sensor.detail)
    }

    /// Mesure en retard (débrief une minute après la fin de la fenêtre) : pas de faux trou dans le futur.
    func testLateReadingIsNotASensorGap() {
        let (journal, all) = day()
        let inputs = all.filter { $0.date <= at(13, 25) }
        let meal = diagnostics(journal, inputs, now: at(13, 31)).enteredMeals[0]
        XCTAssertNotEqual(meal.status, .unanalysable, meal.reason)
        XCTAssertFalse(meal.reason.contains("trou de capteur"), meal.reason)
    }

    /// Un repas de Gluciprote absent de l'export : contrôle KO, repas nommé.
    func testMealMissingFromExportIsKO() {
        let (journal, all) = day()
        var inputs = all
        inputs[inputs.count - 1].meals.append(MealRecord(date: at(15, 0), carbs: 20, moment: .afternoonSnack, id: "AUTRE"))
        let meals = check(diagnostics(journal, inputs), "Repas saisis")
        XCTAssertEqual(meals.state, .ko)
        XCTAssertTrue(meals.detail.contains("absents de l'export : afternoonSnack 15:00"), meals.detail)
    }

    /// La pente de la trace est celle des glycémies que la boucle a vues, pas d'une mesure arrivée plus tard.
    func testTraceUsesGlucoseSeenByTheLoop() {
        let (journal, all) = day(lock: nil, withLunch: false)
        // La boucle de 12:45 n'a vu que des glycémies plates ; une entrée plus tardive « rattrape » la montée.
        let inputs = all.map { input -> GhostInput in
            guard input.date == at(12, 45) else { return input }
            var copy = input
            copy.glucose = copy.glucose.map { GlucosePoint(date: $0.date, mgdl: 110) }
            return copy
        }
        let d = diagnostics(journal, inputs)
        let trace = d.rises[0].loops.first { $0.time == "12:45" }!
        XCTAssertEqual(trace.slope15 ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(trace.result, "pente sous le seuil")
    }

    // MARK: - Verrou documenté

    /// V7 actif : la légende le décrit, chaque boucle verrouillée porte la valeur mesurée (réservoir inconnu,
    /// pompe non simulée) contre le seuil, et le contrôle est OK.
    func testDocumentedLock() {
        let (journal, inputs) = day()
        let d = diagnostics(journal, inputs)
        XCTAssertEqual(d.lockLegend.map(\.code), SafetyLock.allCases.map(\.rawValue))
        XCTAssertTrue(d.lockLegend.first { $0.code == "V7" }!.trigger.contains("réservoir inconnu"))
        XCTAssertEqual(d.lockedLoops.count, 73)
        XCTAssertTrue(d.lockedLoops.allSatisfy(\.documented))
        XCTAssertTrue(d.lockedLoops[0].measured.contains("réservoir inconnu"), d.lockedLoops[0].measured)
        XCTAssertTrue(d.lockedLoops[0].measured.contains("pompe non simulée"), d.lockedLoops[0].measured)
        XCTAssertEqual(d.lockPeriods.count, 1)
        XCTAssertEqual(d.lockPeriods[0].from, "10:00")
        XCTAssertEqual(d.lockPeriods[0].to, "16:00")
        XCTAssertTrue(check(d, "Verrous tous documentés").ok)
        XCTAssertFalse(d.blockingFailure)
        let text = d.detailLines().joined(separator: "\n")
        XCTAssertTrue(text.contains("- V7 pompe incertaine : se déclenche si pompe injoignable"))
        XCTAssertTrue(text.contains("- V7 de 10:00 à 16:00 (73 boucles) : mesuré réservoir inconnu"))
        XCTAssertTrue(text.contains("Petit-déjeuner manuel : ne s'applique pas ce jour"))
    }

    /// V1 : la glycémie mesurée est comparée au seuil de 120.
    func testLowGlucoseLockMeasured() {
        let (journal, inputs) = day(lock: .lowGlucose)
        let d = diagnostics(journal, inputs)
        XCTAssertEqual(d.lockedLoops[0].measured, "glycémie 110 mg/dL")
        XCTAssertEqual(d.lockedLoops[0].threshold, "< 120 mg/dL")
    }

    /// Entrées des boucles absentes : le verrou n'a pas de valeur mesurée, le contrôle bloquant est KO et le
    /// rapport demande de ne rien corriger.
    func testUndocumentedLockIsBlocking() {
        let (journal, _) = day(recordInputs: false)
        let d = diagnostics(journal, [])
        XCTAssertFalse(check(d, "Verrous tous documentés").ok)
        XCTAssertTrue(d.blockingFailure)
        XCTAssertTrue(d.qualityLines().joined().contains(#"répondre {"changes":[]}"#))
    }

    /// Week-end : la règle du petit-déjeuner manuel est dite, avec le moment déclaré manuel.
    func testManualBreakfastOnWeekend() {
        let d = DebriefDiagnostics.compute(day: at(20, 0, day: 7), timeZone: paris, journal: .inMemory(), inputs: [],
                                           settings: .default, versions: [.default], history: [])
        XCTAssertTrue(d.manualBreakfast.applies)
        XCTAssertTrue(d.manualBreakfast.disablesDetection)
        XCTAssertEqual(d.manualBreakfast.manualMoments, ["breakfast"])
    }

    // MARK: - Effet du rejeu

    private func record(changedLoops: Int?, tir: (Double, Double), day: Int = 2) -> SettingsVersionRecord {
        SettingsVersionRecord(date: at(22, 5, day: day), origin: .claude, fromVersion: 1,
                              changes: [SettingChange(parameter: "carbPercentile", from: 0.25, to: 0.3, reason: "test")],
                              rejected: [], accepted: true, verdict: "Rejeu sur 14 jours : aucune hypo.",
                              settings: .default, currentTimeInRange: tir.0, candidateTimeInRange: tir.1,
                              changedLoops: changedLoops, extraGhostUnits: changedLoops == 0 ? 0 : 1.5)
    }

    /// Correction sans effet sur le rejeu : dite explicitement, et contrôle bloquant KO.
    func testReplayWithoutEffectIsBlocking() {
        let (journal, inputs) = day()
        let d = diagnostics(journal, inputs, history: [record(changedLoops: 0, tir: (0.819, 0.819))])
        XCTAssertTrue(d.replayEffects[0].effect.hasPrefix("AUCUN EFFET"))
        XCTAssertEqual(check(d, "Rejeu sensible").state, .ko)
        XCTAssertTrue(d.blockingFailure)
    }

    /// Correction sans effet de plus de 26 h : information seulement, le débrief n'est pas bloqué des jours entiers.
    func testOldReplayWithoutEffectDoesNotBlock() {
        let (journal, inputs) = day()
        var old = record(changedLoops: 0, tir: (0.819, 0.819), day: 1)
        old.date = at(10, 0, day: 1)
        let d = diagnostics(journal, inputs, history: [old])
        XCTAssertEqual(check(d, "Rejeu sensible").state, .info)
        XCTAssertFalse(d.blockingFailure)
    }

    /// Ancienne correction (non mesurée) au temps dans la cible identique : « non mesuré », jamais « aucun effet ».
    /// Une correction suivante qui a eu un effet rend le contrôle OK.
    func testOldIdenticalReplayThenEffectiveOne() {
        let (journal, inputs) = day()
        let old = record(changedLoops: nil, tir: (0.819, 0.819), day: 1)
        var d = diagnostics(journal, inputs, history: [old])
        XCTAssertTrue(d.replayEffects[0].effect.contains("ne prouve pas l'absence d'effet"))
        XCTAssertFalse(d.replayEffects[0].noEffect)
        XCTAssertEqual(check(d, "Rejeu sensible").state, .unmeasured)
        XCTAssertFalse(d.blockingFailure)
        d = diagnostics(journal, inputs, history: [old, record(changedLoops: 3, tir: (0.80, 0.82))])
        XCTAssertEqual(d.replayEffects[1].effect, "3 boucles modifiées au rejeu, insuline du fantôme +1,5 U")
        XCTAssertTrue(check(d, "Rejeu sensible").ok)
    }

    /// Ancien enregistrement sans les nouveaux champs : lu sans erreur, effet « non mesuré ».
    func testOldRecordDecodes() throws {
        let data = try JSONEncoder().encode(record(changedLoops: 2, tir: (0.8, 0.8)))
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object["changedLoops"] = nil
        object["extraGhostUnits"] = nil
        let old = try JSONDecoder().decode(SettingsVersionRecord.self,
                                           from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.changedLoops)
        XCTAssertFalse(DebriefDiagnostics.replayEffect(old).noEffect, "non mesuré n'est pas « aucun effet »")
    }

    // MARK: - Consigne

    /// Consigne système et consigne de fin : un contrôle KO se signale en tête et la réponse est {"changes":[]}.
    func testPromptAsksToStopOnKO() {
        let prompt = DailyDebrief.systemPrompt()
        XCTAssertTrue(prompt.contains("Si un contrôle est KO, commence ta réponse en le disant"))
        XCTAssertTrue(prompt.contains(#"réponds {"changes":[]}"#))
        XCTAssertTrue(DebriefExport.closingInstruction.contains("« Qualité des données » est KO"))
    }
}
