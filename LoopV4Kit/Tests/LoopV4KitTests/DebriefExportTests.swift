import XCTest
@testable import LoopV4Kit

/// Export du débrief pour un chat : prompt exact du débrief de 22 h, toutes ses données, consigne de fin,
/// prénom seulement, jamais de clé, texte stable pour un même jour.
final class DebriefExportTests: XCTestCase {
    override func setUp() {
        super.setUp()
        DailyDebrief.setFirstName("Camille")
    }

    override func tearDown() {
        DailyDebrief.setFirstName("")
        super.tearDown()
    }

    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let mealID = "8F3A2C1E-UUID-GLUCIPROTE"
    private let proposalID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let recordID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    private func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    private var forecast: MealForecast {
        MealForecast(createdAt: at(12, 15), moment: .lunch, expectedStart: at(12, 30), estimatedCarbs: 50,
                     plannedDoses: [PlannedDose(date: at(12, 15), units: 1.5)],
                     expectedGlucose: [ExpectedGlucose(minutes: 60, mgdl: 180)], anticipated: true, algorithmVersion: 1)
    }

    /// Lundi 2 novembre : une glycémie par heure, déjeuner saisi (identifiant Gluciprote) repéré à 12 h 15, bolus
    /// réel de 4 U à 12 h 30, verrou V9 la nuit, pic à 245.
    private func journal() -> GhostJournal {
        let j = GhostJournal.inMemory()
        let lunch = MealRecord(date: at(12, 30), carbs: 65, moment: .lunch, id: mealID)
        let values: [Double] = [110, 105, 100, 95, 92, 90, 100, 120, 140, 150, 140, 130, 150, 245, 190, 160,
                                150, 200, 160, 140, 130, 120, 110, 60]
        for (h, g) in values.enumerated() {
            j.append(GhostDecision(date: at(h, 0), correctionUnits: 0, mealUnits: 0, locks: h < 6 ? [.night] : [],
                                   detectedMeal: nil, reason: h == 13 ? "Repas : 2 U | pic" : "rien",
                                   realBolusUnits: 0, glucose: g, insulinOnBoard: 1,
                                   enteredMeals: h >= 13 && h <= 18 ? [lunch] : []))
            if h == 12 {
                var d = GhostDecision(date: at(12, 15), correctionUnits: 0, mealUnits: 1.5, locks: [],
                                      detectedMeal: DetectedMeal(start: at(12, 15), estimatedCarbs: 50,
                                                                 insufficientHistory: false, knownMeals: 40),
                                      reason: "Repas : 1,5 U", realBolusUnits: 0, glucose: 150, insulinOnBoard: 1)
                d.mealForecast = forecast
                j.append(d)
                j.append(GhostDecision(date: at(12, 30), correctionUnits: 0, mealUnits: 0, locks: [],
                                       detectedMeal: nil, reason: "bolus réel", realBolusUnits: 4, glucose: 160,
                                       insulinOnBoard: 5, enteredMeals: [lunch]))
            }
        }
        return j
    }

    private func input(debriefError: String? = "Claude a refusé la demande (code 529).") -> DebriefExport.Input {
        let proposal = TempBasalProposal(id: proposalID, date: at(15, 0), rate: 0.3, scheduled: 0.6,
                                         glucose: 90, trend: "en baisse", current: 0.6, locks: [.falling])
        let current = AlgorithmSettings(version: 2, preBolusShare: 0.35)
        let verdict = SettingsVersionRecord(id: recordID, date: at(22, 5), origin: .claude, fromVersion: 1,
                                            changes: [SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.35,
                                                                    reason: "pic trop haut le midi")],
                                            rejected: [], accepted: true, verdict: "Rejeu sur 14 jours : aucune hypo.",
                                            settings: current, currentTimeInRange: 0.8, candidateTimeInRange: 0.82,
                                            minimumSimulated: 74)
        var debriefs: [DebriefRecord] = []
        if let debriefError {
            debriefs.append(DebriefRecord(id: recordID, day: "2026-11-02", createdAt: at(22, 1), source: .automatic,
                                          text: "", proposals: [], error: debriefError))
        }
        return DebriefExport.Input(day: at(20, 0), timeZone: paris, journal: journal(),
                                   proposals: [ProposalEvent(date: at(15, 0), kind: .proposed, proposal: proposal),
                                               ProposalEvent(date: at(15, 4), kind: .refused, proposal: proposal)],
                                   settings: current, versions: [.default, current], history: [verdict],
                                   debriefs: debriefs)
    }

    func testFileName() {
        XCTAssertEqual(DebriefExport.fileName(day: at(23, 30), timeZone: paris), "debrief-2026-11-02.md")
    }

    func testContainsExactPromptOfTheEveningDebrief() {
        let i = input()
        let text = DebriefExport.markdown(i)
        let (stats, reviews) = GhostDebriefService.stats(day: i.day, timeZone: paris, journal: i.journal)
        let diagnostics = DebriefDiagnostics.compute(day: i.day, timeZone: paris, journal: i.journal, inputs: i.inputs,
                                                     settings: i.settings, versions: i.versions, history: i.history)
        let request = DailyDebrief.claudeRequest(stats: stats, reviews: reviews, settings: i.settings,
                                                 history: i.versions, diagnostics: diagnostics)
        XCTAssertTrue(text.contains(request.system), "consigne système identique")
        XCTAssertTrue(text.contains(request.user), "rapport identique")
        let a = text.range(of: "# A. Prompt")!, b = text.range(of: "# B. Données")!, c = text.range(of: "# C. Consigne")!
        XCTAssertTrue(a.lowerBound < b.lowerBound && b.lowerBound < c.lowerBound)
        // Consigne de fin : français, même structure que celle lue par l'app.
        let closing = String(text[c.upperBound...])
        XCTAssertTrue(closing.contains("en français"))
        XCTAssertTrue(closing.contains(#"{"changes":[]}"#))
        XCTAssertTrue(closing.contains("ce qui va, ce qui ne va pas, comment améliorer"))
    }

    func testContainsAllData() {
        let text = DebriefExport.markdown(input())
        for expected in [
            "| Temps dans la cible 70–180 (%) |",                 // résumé jour / 7 jours
            "| lunch | 12:15 | pré-bolus | 12:30 | 12:30 | 50 / 65 | — / 245 | 150 | 1,5 / 1,5 / 4 |",   // repas prévu / réel
            "| 12:30 | 160 | 5 | 4 | 0 | 0 |  |  | bolus réel |",   // dose réelle
            "| 12:15 | 150 | 1 | 0 | 0 | 1,5 |",                    // dose du fantôme
            "| 03:00 | 95 | 1 | 0 | 0 | 0 | V9 |",                  // verrou
            "Repas : 2 U / pic",                                    // « | » neutralisé dans un tableau
            "| 15:00 | 0,3 | 0,6 | 0,6 | 30 | 90 | en baisse | V3 | refusée à 15:04 |",   // proposition
            "| preBolusShare | 0,35 | 0,1 – 0,4 |",                // réglages en vigueur, valeur exacte
            "preBolusShare 0,3 → 0,35",                             // correction proposée
            "Rejeu sur 14 jours : aucune hypo.",                    // verdict
            "échec, Claude a refusé la demande (code 529).",        // débrief de 22 h raté
            "- 13 h : 13:00 245",                                   // glycémies
            "```json",
            #""firstName" : "Camille""#,
            #""realUnits" : 4"#,
            #""tempBasalProposals" : ["#,
            #""replayVerdicts" : ["#,
            #""minimumSimulated" : 74"#,
            #""preBolusShare" : 0.35"#,
            #""glucose" : ["#,
        ] {
            XCTAssertTrue(text.contains(expected), expected)
        }
    }

    func testFirstNameOnlyAndNoKey() {
        let text = DebriefExport.markdown(input())
        XCTAssertTrue(text.contains("Camille"))
        for forbidden in [mealID, "8F3A2C1E", proposalID.uuidString, recordID.uuidString, "ABCDE12345", "group.com",
                          "Yang", "file://", "sk-ant", "x-api-key", "apiKey", "Bearer", "token"] {
            XCTAssertFalse(text.contains(forbidden), forbidden)
        }
        // Le constructeur ne lit jamais le trousseau.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LoopV4Kit/DebriefExport.swift")
        let code = try! String(contentsOf: source, encoding: .utf8)
        for forbidden in ["ClaudeDebriefClient", "storedKey", "SecItem", "kSec", "URLSession"] {
            XCTAssertFalse(code.contains(forbidden), forbidden)
        }
    }

    func testStableForAFixture() {
        let first = DebriefExport.markdown(input())
        XCTAssertEqual(first, DebriefExport.markdown(input()))
        // Même texte quel que soit le fuseau du Mac ou de l'iPhone qui le construit : seul `timeZone` compte.
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = saved }
        XCTAssertEqual(first, DebriefExport.markdown(input()))
        XCTAssertTrue(first.hasPrefix("# Débrief Loop v4 de Camille, 2026-11-02\n"))
    }

    func testWorksWithoutDebriefOrData() {
        var empty = input(debriefError: nil)
        empty.journal = GhostJournal.inMemory()
        empty.proposals = []
        empty.history = []
        let text = DebriefExport.markdown(empty)
        XCTAssertTrue(text.contains("Aucun débrief enregistré pour ce jour."))
        XCTAssertTrue(text.contains("Aucune décision."))
        XCTAssertTrue(text.contains("Aucune proposition."))
        XCTAssertTrue(text.contains("Aucune glycémie."))
        XCTAssertTrue(text.contains("# C. Consigne de réponse"))
    }

    func testServiceExportsAnyKeptDay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("debrief-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = GhostDebriefService(directory: dir)
        let text = service.exportMarkdown(day: at(20, 0, day: 1), timeZone: paris, journal: journal(), proposals: [])
        XCTAssertTrue(text.hasPrefix("# Débrief Loop v4 de Camille, 2026-11-01\n"))
        XCTAssertTrue(text.contains("Aucune décision."), "le 1er novembre n'a rien dans ce journal")
        XCTAssertTrue(service.exportMarkdown(day: at(20, 0), timeZone: paris, journal: journal(), proposals: [])
            .contains("| 12:30 | 160 |"))
    }
}
