import XCTest
@testable import LoopV4Kit

/// Journal de démonstration pour les captures de l'onglet Fantôme : le moteur tourne toutes les 5 min sur un
/// export Gluciprote réel (glycémies, repas, bolus). Ignoré sauf si `LOOPV4_DEMO_EXPORT` (export JSON) et
/// `LOOPV4_DEMO_OUT` (dossier de sortie) sont définis. La prévision de Loop n'existant pas dans l'export, elle est
/// ESTIMÉE grossièrement (insuline et glucides seulement) : ces données ne servent qu'aux captures.
final class GhostDemoTests: XCTestCase {
    private struct Export: Decodable {
        struct Reading: Decodable { var date: Date; var mgdl: Double }
        struct Item: Decodable { var carbs: Double?; var alcohol: Double? }
        struct Meal: Decodable { var id: String; var date: Date; var moment: String?; var bolus: Double?; var items: [Item] }
        struct Settings: Decodable { var sensitivity: Double; var carbRatio: Double; var targetGlucose: Double; var maxBolus: Double }
        var glucoseReadings: [Reading]
        var meals: [Meal]
        var settings: Settings
    }

    func testBuildDemoJournal() throws {
        let env = ProcessInfo.processInfo.environment
        guard let exportPath = env["LOOPV4_DEMO_EXPORT"], let outPath = env["LOOPV4_DEMO_OUT"] else {
            throw XCTSkip("LOOPV4_DEMO_EXPORT et LOOPV4_DEMO_OUT non définis")
        }
        let paris = TimeZone(identifier: "Europe/Paris")!
        let export = try JSONDecoder().decode(Export.self, from: Data(contentsOf: URL(fileURLWithPath: exportPath)))
        let out = URL(fileURLWithPath: outPath, isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let readings = export.glucoseReadings.sorted { $0.date < $1.date }
        let meals = export.meals.map { m -> (record: MealRecord, bolus: Double, alcohol: Double) in
            let carbs = m.items.compactMap(\.carbs).reduce(0, +)
            return (MealRecord(date: m.date, carbs: carbs, moment: MealMoment(rawValue: m.moment ?? "") ?? .lunch, id: m.id),
                    m.bolus ?? 0, m.items.compactMap(\.alcohol).reduce(0, +))
        }.sorted { $0.record.date < $1.record.date }
        let s = export.settings
        let therapy = TherapyValues(sensitivity: s.sensitivity, carbRatio: s.carbRatio, target: s.targetGlucose,
                                    suspendThreshold: 80, maxBolus: s.maxBolus)

        // Prévision estimée : effet restant des bolus et des glucides (absorption linéaire sur 3 h).
        func insulinEffect(_ now: Date, _ later: Date) -> Double {
            meals.filter { $0.bolus > 0 && $0.record.date <= now }.reduce(0) { sum, m in
                let curve = InsulinCurveHistory.recordedBeforeV42.curve(at: m.record.date)
                return sum + m.bolus * (curve.cumulativeEffect(minutes: later.timeIntervalSince(m.record.date) / 60)
                                        - curve.cumulativeEffect(minutes: now.timeIntervalSince(m.record.date) / 60))
            } * therapy.sensitivity
        }
        func absorbed(_ minutes: Double) -> Double { min(1, max(0, minutes / 180)) }
        func carbEffect(_ now: Date, _ later: Date) -> Double {
            meals.filter { $0.record.date <= now }.reduce(0) { sum, m in
                sum + m.record.carbs * (absorbed(later.timeIntervalSince(m.record.date) / 60)
                                        - absorbed(now.timeIntervalSince(m.record.date) / 60))
            } * therapy.sensitivity / therapy.carbRatio
        }

        let journal = GhostJournal(fileURL: out.appendingPathComponent("ghost-journal.json"))
        guard let first = readings.first?.date, let last = readings.last?.date else { return XCTFail("aucune glycémie") }
        var now = first.addingTimeInterval(3 * 3600)
        var previous = now.addingTimeInterval(-300)
        var loops = 0
        var v1Blocked = Set<String>()
        while now <= last {
            let past = readings.filter { $0.date > now.addingTimeInterval(-3 * 3600) && $0.date <= now }
                .map { GlucosePoint(date: $0.date, mgdl: $0.mgdl) }
            if let g = past.last?.mgdl {
                let steps = stride(from: 5.0, through: 360, by: 5).map { now.addingTimeInterval($0 * 60) }
                let insulinOnly = steps.map { GlucosePoint(date: $0, mgdl: g - insulinEffect(now, $0)) }
                let predicted = steps.map { GlucosePoint(date: $0, mgdl: g - insulinEffect(now, $0) + carbEffect(now, $0)) }
                let iob = meals.filter { $0.bolus > 0 && $0.record.date <= now }.reduce(0) {
                    $0 + $1.bolus * (1 - InsulinCurveHistory.recordedBeforeV42.curve(at: $1.record.date)
                        .cumulativeEffect(minutes: now.timeIntervalSince($1.record.date) / 60))
                }
                let eventual = predicted.last?.mgdl ?? g
                let input = GhostInput(
                    date: now, timeZone: paris, glucose: past, predicted: predicted, insulinOnBoard: iob,
                    loopCorrectionUnits: max(0, (eventual - therapy.target) / therapy.sensitivity),
                    sensorReliable: true, pumpReachable: true, reservoir: 100, bolusInProgress: false,
                    activityActive: false,
                    lastAlcohol: meals.filter { $0.alcohol > 0 && $0.record.date <= now }.last?.record.date,
                    meals: meals.filter { $0.record.date <= now }.map(\.record),
                    therapy: therapy,
                    realBolusUnits: meals.filter { $0.record.date > previous && $0.record.date <= now }.reduce(0) { $0 + $1.bolus },
                    predictedInsulinOnly: insulinOnly, notes: ["démonstration : prévision estimée"])
                let decision = GhostEngine.run(input, journal: journal, mode: .ghost)
                loops += 1
                // Pré-bolus que V1 seul a bloqué entre 100 et 120 : dans la fenêtre du pré-bolus d'une habitude du jour.
                if decision.locks == [.lowGlucose], (100..<120).contains(g),
                   let slope = SafetyLocks.glucoseSlope(past, over: 15, at: now), slope >= 0 {
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = paris
                    let kind = DayKind.of(now, timeZone: paris)
                    for h in MealHabits.habits(meals: input.meals, glucose: past, now: now, timeZone: paris)
                    where h.dayKind == kind {
                        if h.moment == .breakfast,
                           MealPlanner.manualBreakfastReason(now, timeZone: paris, vacations: []) != nil { continue }
                        guard let hour = h.usualStart.hour, let minute = h.usualStart.minute,
                              let start = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { continue }
                        if now >= start.addingTimeInterval(-AlgorithmSettings.default.preBolusLead * 60), now < start {
                            v1Blocked.insert("\(GhostInputStore.dayName(now, timeZone: paris)) \(h.moment.rawValue)")
                        }
                    }
                }
                previous = now
            }
            now = now.addingTimeInterval(300)
        }
        XCTAssertGreaterThan(loops, 1000)
        print("DÉMO : pré-bolus bloqués par V1 seul (glycémie 100–120) : \(v1Blocked.count) — \(v1Blocked.sorted().joined(separator: ", "))")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        var day0 = calendar.startOfDay(for: first)
        var (entered, detected) = (0, 0)
        while day0 <= last {
            let c = journal.comparison(on: day0, timeZone: paris)
            entered += c.mealsEntered
            detected += c.mealsDetected
            print("DÉMO jour \(GhostInputStore.dayName(day0, timeZone: paris)) : réel \(MealReview.number(c.realUnits)) U, "
                  + "fantôme \(MealReview.number(c.ghostUnits)) U, repas repérés \(c.mealsDetected)/\(c.mealsEntered)")
            day0 = calendar.date(byAdding: .day, value: 1, to: day0)!
        }
        print("DÉMO total : repas repérés \(detected)/\(entered)")

        // Dernier jour complet de l'export : 1er novembre 2026.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        let day = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!

        // Propositions de basale (démonstration) : une appliquée, une refusée.
        let log = ProposalLog(fileURL: out.appendingPathComponent("temp-basal-proposals.json"))
        let p1 = TempBasalProposal(date: cal.date(bySettingHour: 16, minute: 20, second: 0, of: day)!, rate: 0.4,
                                   scheduled: 0.9, glucose: 92, trend: "en baisse", current: 0.9)
        log.append(ProposalEvent(date: p1.date, kind: .proposed, proposal: p1))
        log.append(ProposalEvent(date: p1.date.addingTimeInterval(90), kind: .accepted, proposal: p1))
        log.append(ProposalEvent(date: p1.date.addingTimeInterval(95), kind: .applied, proposal: p1, detail: "30 min"))
        let p2 = TempBasalProposal(date: cal.date(bySettingHour: 19, minute: 5, second: 0, of: day)!, rate: 1.4,
                                   scheduled: 0.9, glucose: 214, trend: "en hausse", current: 0.9)
        log.append(ProposalEvent(date: p2.date, kind: .proposed, proposal: p2))
        log.append(ProposalEvent(date: p2.date.addingTimeInterval(240), kind: .refused, proposal: p2))

        // Débrief : réponse de démonstration (pas de Claude), passée par le vrai chemin (bornes + rejeu 14 jours).
        let service = GhostDebriefService(directory: out)
        let response = """
        **Réponse de démonstration (aucun appel à Claude).** Ce qui va : la nuit est restée entre 100 et 150, aucune \
        hypo. Ce qui ne va pas : le dîner a monté au-delà de 250, la prévision sous-estimait les glucides. Comment \
        améliorer : repérer la montée un peu plus tôt aux heures habituelles.
        ```json
        {"changes":[{"parameter":"riseSlopeInWindow","from":1.5,"to":1.3,"reason":"montées du soir repérées tard"},
                    {"parameter":"preBolusShare","from":0.3,"to":0.4,"reason":"pic du dîner trop haut"},
                    {"parameter":"noMealFloor","from":100,"to":90,"reason":"essai sur une sécurité"}]}
        ```
        """
        let record = service.record(response: response, day: day, timeZone: paris, source: .pasted,
                                    now: cal.date(bySettingHour: 22, minute: 5, second: 0, of: day)!)
        print("DÉMO : \(loops) boucles ; corrections : " + record.proposals.map { "\($0.changes.first?.parameter ?? "?") \($0.accepted ? "adoptée" : "refusée") (\($0.verdict))" }.joined(separator: " | "))
        let report = GhostDayReport.build(journal: journal, proposals: log.events, day: day, timeZone: paris)
        print("DÉMO : réel \(report.comparison.realUnits) U, fantôme \(report.comparison.ghostUnits) U, repas \(report.meals.count)")
        for row in report.meals { print("DÉMO repas : \(row.forecast?.moment.rawValue ?? row.entered?.moment.rawValue ?? "?") — \(row.review?.analysis ?? "manqué")") }
    }
}
