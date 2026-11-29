import Foundation

// Export du débrief pour un chat (ChatGPT, app Claude…) : un seul fichier Markdown `debrief-AAAA-MM-JJ.md` avec
// (a) le prompt exact du débrief de 22 h (`DailyDebrief.claudeRequest`, même source), (b) toutes ses données en
// tableaux lisibles puis en JSON brut, (c) une consigne de fin pour que la réponse ait la structure lue par
// l'app. Fonction pure : aucune lecture du trousseau, aucune clé, aucun envoi. Prénom seulement : aucun
// identifiant de repas, d'appareil, de proposition ni de compte. Marche sans clé et même si l'envoi de 22 h a raté.

public enum DebriefExport {
    /// Tout ce qu'il faut pour un jour, lu par l'appelant dans les fichiers du fantôme.
    public struct Input {
        public var day: Date
        public var timeZone: TimeZone
        public var journal: GhostJournal
        public var proposals: [ProposalEvent]
        public var settings: AlgorithmSettings
        /// Versions adoptées (comme `AlgorithmSettingsStore.versions`).
        public var versions: [AlgorithmSettings]
        /// Corrections proposées et retours arrière, avec leur verdict de rejeu.
        public var history: [SettingsVersionRecord]
        /// Débriefs enregistrés (tous jours confondus ; seuls ceux du jour sont repris).
        public var debriefs: [DebriefRecord]
        /// Journal des actions de la boucle ; seules celles du jour sont reprises.
        public var actions: [LoopAction]
        /// Entrées des boucles enregistrées (`GhostInputStore`), pour le diagnostic du jour.
        public var inputs: [GhostInput]
        /// Heure de l'export : une fenêtre de repas pas encore écoulée est « non analysable ». nil : fin du jour.
        public var now: Date?

        public init(day: Date, timeZone: TimeZone, journal: GhostJournal, proposals: [ProposalEvent],
                    settings: AlgorithmSettings, versions: [AlgorithmSettings], history: [SettingsVersionRecord],
                    debriefs: [DebriefRecord], actions: [LoopAction] = [], inputs: [GhostInput] = [],
                    now: Date? = nil) {
            self.actions = actions
            self.inputs = inputs
            self.now = now
            self.day = day
            self.timeZone = timeZone
            self.journal = journal
            self.proposals = proposals
            self.settings = settings
            self.versions = versions
            self.history = history
            self.debriefs = debriefs
        }
    }

    /// `debrief-AAAA-MM-JJ.md` (jour local).
    public static func fileName(day: Date, timeZone: TimeZone) -> String {
        "debrief-\(DebriefSchedule.dayName(day, timeZone: timeZone)).md"
    }

    /// Texte complet du fichier.
    public static func markdown(_ input: Input) -> String {
        let tz = input.timeZone
        let (stats, reviews) = GhostDebriefService.stats(day: input.day, timeZone: tz, journal: input.journal,
                                                            actions: input.actions)
        let diagnostics = DebriefDiagnostics.compute(day: input.day, timeZone: tz, journal: input.journal,
                                                     inputs: input.inputs, settings: input.settings,
                                                     versions: input.versions, history: input.history, now: input.now)
        let request = DailyDebrief.claudeRequest(stats: stats, reviews: reviews, settings: input.settings,
                                                 history: input.versions, diagnostics: diagnostics)
        let report = GhostDayReport.build(journal: input.journal, proposals: input.proposals, day: input.day,
                                          timeZone: tz)
        var data = exportData(input, stats: stats, reviews: reviews, report: report)
        data.diagnostics = diagnostics
        let dayName = DebriefSchedule.dayName(input.day, timeZone: tz)

        var out: [String] = []
        out.append("# Débrief Loop v4 de \(DailyDebrief.firstName), \(dayName)")
        out.append("")
        out.append("Fichier exporté depuis l'onglet Fantôme de Loop v4. Le fantôme est une simulation : il "
                   + "n'envoie jamais rien à la pompe. Trois parties : (A) le prompt exact du débrief de 22 h, "
                   + "(B) toutes les données de ce prompt, (C) la consigne de réponse.")
        out.append("")
        out.append("# A. Prompt du débrief de 22 h")
        out.append("")
        out.append("## Consigne système")
        out.append("")
        out.append(request.system)
        out.append("")
        out.append("## Message (rapport envoyé à Claude)")
        out.append("")
        out.append(request.user)
        out.append("")
        out.append("# B. Données du jour")
        out.append("")
        out.append(contentsOf: tables(data))
        out.append("## Données brutes (JSON)")
        out.append("")
        out.append("```json")
        out.append(json(data))
        out.append("```")
        out.append("")
        out.append("# C. Consigne de réponse")
        out.append("")
        out.append(closingInstruction)
        return out.joined(separator: "\n") + "\n"
    }

    /// Fin du fichier : même structure que celle demandée par la consigne système, lue par « Coller la réponse ».
    static let closingInstruction = """
    Réponds en français, comme demandé dans la consigne système ci-dessus : d'abord un débrief court et concret \
    en trois parties (ce qui va, ce qui ne va pas, comment améliorer), puis termine par exactement un bloc de \
    code ```json de la forme {"changes":[{"parameter":"…","from":…,"to":…,"reason":"…"}]}, et rien après. \
    Si aucune correction n'est justifiée : {"changes":[]}. « from » doit être la valeur actuelle exacte. \
    Si un contrôle de la section « Qualité des données » est KO, dis-le en tête de ta réponse, \
    n'invente aucune explication et réponds {"changes":[]}. \
    Ta réponse sera collée telle quelle dans l'app (bouton « Coller la réponse de Claude ») : chaque correction \
    y repasse par les bornes et le rejeu sur 14 jours, et les sécurités gelées ne peuvent pas être modifiées.
    """

    // MARK: - Données exportées (sans identifiant)

    struct Payload: Encodable {
        struct Period: Encodable {
            var loops: Int
            var timeInRangePercent: Double?
            var lowsUnder70: Int
            var highsOver180: Int
            var meanGlucose: Double?
            var peak: Double?
            var mealAlerts: Int
            var realUnits: Double?
            var ghostUnits: Double?
            var mealsEntered: Int
            var mealsDetected: Int
            var missedMeals: Int
            var falseDetections: Int
            var meanAbsPeakError: Double?
            var meanAbsCarbError: Double?
            /// Boucles reconstituées après coup (absent : aucune).
            var reconstructedLoops: Int?
        }
        struct Meal: Encodable {
            var moment: String
            var openedAt: String
            var kind: String
            var plannedStart: String
            var actualStart: String?
            var plannedCarbs: Double?
            var enteredCarbs: Double?
            var plannedPeak: Double?
            var actualPeak: Double?
            var lowestAfter: Double?
            var plannedUnits: Double?
            var ghostUnits: Double?
            var realUnits: Double?
            var checkpoints: [Checkpoint]
            var algorithmVersion: Int
            var analysis: String
        }
        struct Checkpoint: Encodable {
            var minutes: Double?
            var expected: Double?
            var actual: Double?
        }
        struct Decision: Encodable {
            var time: String
            var glucose: Double?
            var insulinOnBoard: Double?
            var realUnits: Double?
            var ghostCorrectionUnits: Double?
            var ghostMealUnits: Double?
            var locks: [String]
            var alert: String?
            var needsValidation: Bool
            var reason: String
        }
        struct Proposal: Encodable {
            var time: String
            var rate: Double?
            var scheduled: Double?
            var current: Double?
            var durationMinutes: Double?
            var glucose: Double?
            var trend: String?
            var locks: [String]
            var outcome: String
            var outcomeTime: String
            var detail: String?
        }
        struct Setting: Encodable {
            var parameter: String
            var value: Double?
            var min: Double
            var max: Double
            var description: String
        }
        struct Change: Encodable {
            var parameter: String
            var from: Double?
            var to: Double?
            var reason: String
        }
        struct Verdict: Encodable {
            var date: String
            var origin: String
            var fromVersion: Int
            var newVersion: Int
            var changes: [Change]
            var rejectedBeforeReplay: [Change]
            var accepted: Bool
            var verdict: String
            var currentTimeInRangePercent: Double?
            var candidateTimeInRangePercent: Double?
            var minimumSimulated: Double?
            /// Boucles dont la dose du fantôme change au rejeu (nil : non mesuré) et effet en clair.
            var changedLoops: Int?
            var effect: String
        }
        struct Version: Encodable {
            var version: Int
            var values: [String: Double]
        }
        struct Point: Encodable {
            var time: String
            var mgdl: Double
        }
        struct Debrief: Encodable {
            var time: String
            var source: String
            var error: String?
            var received: Bool
        }

        var firstName: String
        var day: String
        var timeZone: String
        var today: Period
        var last7Days: Period
        var meals: [Meal]
        var decisions: [Decision]
        var tempBasalProposals: [Proposal]
        var settingsVersion: Int
        var settings: [Setting]
        var settingsVersions: [Version]
        var replayVerdicts: [Verdict]
        var debriefsOfDay: [Debrief]
        var glucose: [Point]
        /// Qualité des données, repas saisis, verrous, montées, trous, heures habituelles, effet du rejeu.
        var diagnostics: DebriefDiagnostics?
    }

    /// Arrondi au centième ; infini ou NaN (fichier corrompu) : absent, jamais de plantage du JSON.
    static func r(_ v: Double?) -> Double? {
        guard let v, v.isFinite, abs(v) < 1e9 else { return nil }
        return (v * 100).rounded() / 100
    }

    static func exportData(_ input: Input, stats: DebriefStats, reviews: [MealReviewResult],
                           report: GhostDayReport) -> Payload {
        let tz = input.timeZone
        let hm = formatter("HH:mm", tz)
        let full = formatter("yyyy-MM-dd HH:mm", tz)
        func period(_ p: PeriodStats) -> Payload.Period {
            Payload.Period(loops: p.loops, timeInRangePercent: r(p.timeInRange.map { $0 * 100 }), lowsUnder70: p.lows,
                        highsOver180: p.highs, meanGlucose: r(p.meanGlucose), peak: r(p.peak), mealAlerts: p.alerts,
                        realUnits: r(p.realUnits), ghostUnits: r(p.ghostUnits), mealsEntered: p.mealsEntered,
                        mealsDetected: p.mealsDetected, missedMeals: p.missedMeals,
                        falseDetections: p.falseDetections, meanAbsPeakError: r(p.meanAbsPeakError),
                        meanAbsCarbError: r(p.meanAbsCarbError), reconstructedLoops: p.reconstructedLoops)
        }
        let dayEnd = DebriefSchedule.calendar(tz).date(byAdding: .day, value: 1, to: stats.day)
            ?? stats.day.addingTimeInterval(86400)
        let meals = reviews.filter { $0.forecast.createdAt >= stats.day && $0.forecast.createdAt < dayEnd }
            .sorted { $0.forecast.createdAt < $1.forecast.createdAt }
            .map { m in
                Payload.Meal(moment: m.forecast.moment.rawValue, openedAt: hm.string(from: m.forecast.createdAt),
                          kind: m.forecast.anticipated ? "pré-bolus" : "montée repérée",
                          plannedStart: hm.string(from: m.plannedStart), actualStart: m.actualStart.map(hm.string),
                          plannedCarbs: r(m.plannedCarbs), enteredCarbs: r(m.enteredCarbs),
                          plannedPeak: r(m.plannedPeak), actualPeak: r(m.actualPeak), lowestAfter: r(m.lowestAfter),
                          plannedUnits: r(m.plannedUnits), ghostUnits: r(m.ghostUnits), realUnits: r(m.realUnits),
                          checkpoints: m.checkpoints.map {
                              Payload.Checkpoint(minutes: r($0.minutes), expected: r($0.expected), actual: r($0.actual))
                          },
                          algorithmVersion: m.forecast.algorithmVersion, analysis: m.analysis)
            }
        let decisions = report.decisions.map { d in
            Payload.Decision(time: hm.string(from: d.date), glucose: r(d.glucose), insulinOnBoard: r(d.insulinOnBoard),
                          realUnits: r(d.realBolusUnits), ghostCorrectionUnits: r(d.correctionUnits),
                          ghostMealUnits: r(d.mealUnits), locks: d.locks.map(\.rawValue), alert: d.alert?.rawValue,
                          needsValidation: d.needsValidation, reason: d.reason)
        }
        let proposals = report.proposals.map { p in
            Payload.Proposal(time: hm.string(from: p.proposal.date), rate: r(p.proposal.rate),
                          scheduled: r(p.proposal.scheduled), current: r(p.proposal.current),
                          durationMinutes: r(p.proposal.duration / 60), glucose: r(p.proposal.glucose),
                          trend: p.proposal.trend, locks: (p.proposal.locks ?? []).map(\.rawValue),
                          outcome: p.outcomeText, outcomeTime: hm.string(from: p.outcomeDate), detail: p.detail)
        }
        let settings = AlgorithmSettings.parameterNames.map { name -> Payload.Setting in
            let range = AlgorithmSettings.bounds[name] ?? 0...0
            return Payload.Setting(parameter: name, value: r(input.settings.value(of: name)), min: range.lowerBound,
                                max: range.upperBound, description: DailyDebrief.description(of: name))
        }
        let versions = input.versions.sorted { $0.version < $1.version }.map { v in
            Payload.Version(version: v.version, values: Dictionary(uniqueKeysWithValues: AlgorithmSettings.parameterNames
                .compactMap { name in r(v.value(of: name)).map { (name, $0) } }))
        }
        // Verdicts de rejeu des 7 jours du débrief (même période que les statistiques de la semaine).
        let weekStart = DebriefSchedule.calendar(tz).date(byAdding: .day, value: -(DailyDebrief.weekDays - 1),
                                                          to: stats.day) ?? stats.day
        func change(_ c: SettingChange) -> Payload.Change {
            Payload.Change(parameter: c.parameter, from: r(c.from), to: r(c.to), reason: c.reason)
        }
        let verdicts = input.history.filter { $0.date >= weekStart && $0.date < dayEnd }
            .sorted { $0.date < $1.date }
            .map { h in
                Payload.Verdict(date: full.string(from: h.date), origin: h.origin.rawValue, fromVersion: h.fromVersion,
                             newVersion: h.settings.version, changes: h.changes.map(change),
                             rejectedBeforeReplay: h.rejected.map(change), accepted: h.accepted, verdict: h.verdict,
                             currentTimeInRangePercent: r(h.currentTimeInRange.map { $0 * 100 }),
                             candidateTimeInRangePercent: r(h.candidateTimeInRange.map { $0 * 100 }),
                             minimumSimulated: r(h.minimumSimulated), changedLoops: h.changedLoops,
                             effect: DebriefDiagnostics.replayEffect(h).text)
            }
        let dayName = DebriefSchedule.dayName(input.day, timeZone: tz)
        let debriefs = input.debriefs.filter { $0.day == dayName }.sorted { $0.createdAt < $1.createdAt }.map {
            Payload.Debrief(time: full.string(from: $0.createdAt), source: $0.source.rawValue, error: $0.error,
                         received: $0.error == nil)
        }
        let glucose = report.glucose.compactMap { p in r(p.mgdl).map { Payload.Point(time: hm.string(from: p.date), mgdl: $0) } }
        return Payload(firstName: DailyDebrief.firstName, day: dayName, timeZone: tz.identifier,
                    today: period(stats.today), last7Days: period(stats.week), meals: meals, decisions: decisions,
                    tempBasalProposals: proposals, settingsVersion: input.settings.version, settings: settings,
                    settingsVersions: versions, replayVerdicts: verdicts, debriefsOfDay: debriefs, glucose: glucose)
    }

    static func json(_ data: Payload) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let encoded = try? encoder.encode(data), let text = String(data: encoded, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - Tableaux lisibles

    static func tables(_ d: Payload) -> [String] {
        func n(_ v: Double?) -> String { v.map(MealReview.number) ?? "—" }
        /// Réglages : valeur exacte au centième (« from » doit être la valeur actuelle exacte, 0,35 et non 0,4).
        func exact(_ v: Double?) -> String { r(v).map(DailyDebrief.exact) ?? "—" }
        func cell(_ text: String) -> String {
            text.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
        }
        func table(_ header: [String], _ rows: [[String]]) -> [String] {
            ["| " + header.joined(separator: " | ") + " |",
             "|" + header.map { _ in " --- |" }.joined()]
                + rows.map { "| " + $0.map(cell).joined(separator: " | ") + " |" }
        }
        var out: [String] = []

        out.append("## Résumé (jour et 7 derniers jours)")
        out.append("")
        let (t, w) = (d.today, d.last7Days)
        out += table(["", "Jour", "7 jours"], [
            ["Boucles", "\(t.loops)", "\(w.loops)"],
            ["Temps dans la cible 70–180 (%)", n(t.timeInRangePercent), n(w.timeInRangePercent)],
            ["Glycémie moyenne (mg/dL)", n(t.meanGlucose), n(w.meanGlucose)],
            ["Pic (mg/dL)", n(t.peak), n(w.peak)],
            ["Glycémies < 70", "\(t.lowsUnder70)", "\(w.lowsUnder70)"],
            ["Glycémies > 180", "\(t.highsOver180)", "\(w.highsOver180)"],
            ["Alertes repas", "\(t.mealAlerts)", "\(w.mealAlerts)"],
            ["Insuline réelle (U)", n(t.realUnits), n(w.realUnits)],
            ["Insuline du fantôme (U)", n(t.ghostUnits), n(w.ghostUnits)],
            ["Repas saisis / repérés / manqués", "\(t.mealsEntered) / \(t.mealsDetected) / \(t.missedMeals)",
             "\(w.mealsEntered) / \(w.mealsDetected) / \(w.missedMeals)"],
            ["Fausses détections", "\(t.falseDetections)", "\(w.falseDetections)"],
            ["Écart moyen de pic (mg/dL)", n(t.meanAbsPeakError), n(w.meanAbsPeakError)],
            ["Écart moyen de glucides (g)", n(t.meanAbsCarbError), n(w.meanAbsCarbError)],
            ["Boucles reconstituées après coup", "\(t.reconstructedLoops ?? 0)", "\(w.reconstructedLoops ?? 0)"],
        ])
        out.append("")

        out.append("## Repas (prévu contre réel)")
        out.append("")
        if d.meals.isEmpty {
            out.append("Aucun repas analysé.")
        } else {
            out += table(["Moment", "Ouvert", "Type", "Prévu", "Réel", "Glucides est./saisis (g)",
                          "Pic prévu/réel", "Plus bas 4 h", "Doses prévues/fantôme/réelles (U)", "Analyse"],
                         d.meals.map { m in
                [m.moment, m.openedAt, m.kind, m.plannedStart, m.actualStart ?? "—",
                 "\(n(m.plannedCarbs)) / \(n(m.enteredCarbs))", "\(n(m.plannedPeak)) / \(n(m.actualPeak))",
                 n(m.lowestAfter), "\(n(m.plannedUnits)) / \(n(m.ghostUnits)) / \(n(m.realUnits))", m.analysis]
            })
        }
        out.append("")

        out.append("## Doses réelles et du fantôme, verrous (chaque boucle)")
        out.append("")
        if d.decisions.isEmpty {
            out.append("Aucune décision.")
        } else {
            out += table(["Heure", "Glycémie", "IOB (U)", "Réel (U)", "Fantôme corr. (U)", "Fantôme repas (U)",
                          "Verrous", "Alerte", "Raison"],
                         d.decisions.map { x in
                [x.time, n(x.glucose), n(x.insulinOnBoard), n(x.realUnits), n(x.ghostCorrectionUnits),
                 n(x.ghostMealUnits), x.locks.joined(separator: " "),
                 (x.alert ?? "") + (x.needsValidation ? " validation" : ""), x.reason]
            })
        }
        out.append("")

        out.append("## Propositions de basale temporaire")
        out.append("")
        if d.tempBasalProposals.isEmpty {
            out.append("Aucune proposition.")
        } else {
            out += table(["Heure", "Débit proposé (U/h)", "Programmée", "En cours", "Durée (min)", "Glycémie",
                          "Tendance", "Verrous", "Sort"],
                         d.tempBasalProposals.map { p in
                [p.time, n(p.rate), n(p.scheduled), n(p.current), n(p.durationMinutes), n(p.glucose),
                 p.trend ?? "—", p.locks.joined(separator: " "),
                 "\(p.outcome) à \(p.outcomeTime)" + (p.detail.map { " (\($0))" } ?? "")]
            })
        }
        out.append("")

        out.append("## Réglages de l'algorithme (version \(d.settingsVersion))")
        out.append("")
        out += table(["Paramètre", "Valeur", "Bornes", "Sens"], d.settings.map { s in
            [s.parameter, exact(s.value), "\(exact(s.min)) – \(exact(s.max))", s.description]
        })
        out.append("")

        out.append("## Corrections proposées et verdicts du rejeu (7 jours)")
        out.append("")
        if d.replayVerdicts.isEmpty {
            out.append("Aucune correction proposée.")
        } else {
            out += table(["Date", "Origine", "Version", "Changements", "Refusés avant rejeu", "Adoptée",
                          "TIR actuel/candidat (%)", "Minimum simulé", "Effet sur le rejeu", "Verdict"],
                         d.replayVerdicts.map { v in
                let changes = v.changes.map { "\($0.parameter) \(exact($0.from)) → \(exact($0.to))" }.joined(separator: ", ")
                let rejected = v.rejectedBeforeReplay.map(\.parameter).joined(separator: ", ")
                return [v.date, v.origin, "\(v.fromVersion) → \(v.newVersion)", changes.isEmpty ? "—" : changes,
                        rejected.isEmpty ? "—" : rejected, v.accepted ? "oui" : "non",
                        "\(n(v.currentTimeInRangePercent)) / \(n(v.candidateTimeInRangePercent))",
                        n(v.minimumSimulated), v.effect, v.verdict]
            })
        }
        out.append("")

        out.append("## Débrief de 22 h")
        out.append("")
        if d.debriefsOfDay.isEmpty {
            out.append("Aucun débrief enregistré pour ce jour.")
        } else {
            for b in d.debriefsOfDay {
                out.append("- \(b.time) (\(b.source)) : " + (b.error.map { "échec, \($0)" } ?? "reçu"))
            }
        }
        out.append("")

        out.append("## Glycémies (mg/dL, une par boucle)")
        out.append("")
        if d.glucose.isEmpty {
            out.append("Aucune glycémie.")
        } else {
            var byHour: [(String, [String])] = []
            for p in d.glucose {
                let hour = String(p.time.prefix(2))
                let value = "\(p.time) \(n(p.mgdl))"
                if byHour.last?.0 == hour { byHour[byHour.count - 1].1.append(value) } else { byHour.append((hour, [value])) }
            }
            for (hour, values) in byHour { out.append("- \(hour) h : " + values.joined(separator: ", ")) }
        }
        out.append("")
        return out
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }
}
