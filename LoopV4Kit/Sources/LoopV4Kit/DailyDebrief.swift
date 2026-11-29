import Foundation

// Débrief du soir (spec § 11 bis) : statistiques locales du jour et des 7 derniers jours, rapport complet et
// consigne pour Claude (prénom seulement), lecture de sa réponse, et rejeu d'une correction sur 14 jours avant
// de l'appliquer (`SettingsReplay.swift`). Fonctions pures : l'envoi à Claude, la notification de 22 h et l'application des réglages se
// font ailleurs (tâches 6 et 8). Rien n'est envoyé à la pompe.

/// Statistiques d'une période (jour ou 7 jours).
public struct PeriodStats: Codable, Equatable, Sendable {
    /// Boucles du fantôme dans la période.
    public var loops: Int
    /// Part des glycémies entre 70 et 180 mg/dL (0 à 1) ; `nil` sans glycémie.
    public var timeInRange: Double?
    /// Glycémies sous 70 mg/dL.
    public var lows: Int
    /// Glycémies au-dessus de 180 mg/dL.
    public var highs: Int
    public var meanGlucose: Double?
    public var peak: Double?
    /// Alertes « André mange-t-il ? ».
    public var alerts: Int
    public var realUnits: Double
    public var ghostUnits: Double
    public var mealsEntered: Int
    public var mealsDetected: Int
    /// Repas saisis que le fantôme n'a pas repérés.
    public var missedMeals: Int
    public var falseDetections: Int
    /// Écart moyen absolu entre pic prévu et pic réel (analyses de repas de la période).
    public var meanAbsPeakError: Double?
    /// Écart moyen absolu entre glucides estimés et saisis.
    public var meanAbsCarbError: Double?
    /// Boucles reconstituées après coup (« Reconstitution », prévision estimée) ; `nil` : aucune.
    public var reconstructedLoops: Int? = nil
}

/// Résumé d'une décision du fantôme pour le rapport.
public struct DecisionSummary: Codable, Equatable, Sendable {
    public var date: Date
    public var glucose: Double?
    public var correctionUnits: Double
    public var mealUnits: Double
    public var locks: [SafetyLock]
    public var alert: MealAlert?
    public var reason: String
}

/// Statistiques du débrief : jour, 7 derniers jours, décisions du jour.
public struct DebriefStats: Codable, Equatable, Sendable {
    public var day: Date
    public var timeZone: TimeZone
    public var today: PeriodStats
    public var week: PeriodStats
    public var decisions: [DecisionSummary]
    /// Actions de la boucle du jour (journal des actions), dans l'ordre. Absentes des anciens débriefs.
    public var actions: [LoopAction]? = nil
}

public enum DailyDebrief {
    static let low = 70.0
    static let high = 180.0
    static let weekDays = 7
    /// Clé du prénom dans l'App Group : écrite par Gluciprote (réglage « prénom »), lue ici.
    public static let firstNameKey = "gluciprote.firstName"
    /// Prénom seul : aucun autre identifiant ne part dans le rapport. « la personne » tant qu'aucun prénom n'est réglé.
    static var firstName: String {
        let saved = UserDefaults(suiteName: GhostJournal.appGroup)?.string(forKey: firstNameKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? "la personne" : saved
    }
    /// Enregistre le prénom (vide : efface). Utilisé par les tests ; Gluciprote écrit la même clé.
    public static func setFirstName(_ name: String) {
        UserDefaults(suiteName: GhostJournal.appGroup)?.set(name, forKey: firstNameKey)
    }

    // MARK: - Calcul local

    /// Statistiques du jour local contenant `day` et des 7 jours qui finissent ce jour-là.
    /// - Parameter actions: journal des actions ; seules celles du jour sont gardées.
    public static func local(day: Date, journal: GhostJournal, reviews: [MealReviewResult],
                             timeZone: TimeZone = .current, actions: [LoopAction] = []) -> DebriefStats {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let weekStart = cal.date(byAdding: .day, value: -(weekDays - 1), to: start)
            ?? start.addingTimeInterval(-Double(weekDays - 1) * 86400)
        let all = journal.decisions(from: weekStart, to: end, timeZone: timeZone)
        let weekComparisons = (0..<weekDays).compactMap { offset -> DayComparison? in
            guard let d = cal.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return journal.comparison(on: d, timeZone: timeZone)
        }
        let today = period(all, from: start, to: end, comparisons: [journal.comparison(on: start, timeZone: timeZone)],
                           reviews: reviews)
        let week = period(all, from: weekStart, to: end, comparisons: weekComparisons, reviews: reviews)
        let decisions = all.filter { $0.date >= start && $0.date < end }.map {
            DecisionSummary(date: $0.date, glucose: $0.glucose, correctionUnits: $0.correctionUnits,
                            mealUnits: $0.mealUnits, locks: $0.locks, alert: $0.alert, reason: $0.reason)
        }
        return DebriefStats(day: start, timeZone: timeZone, today: today, week: week, decisions: decisions,
                            actions: actions.filter { $0.date >= start && $0.date < end }.sorted { $0.date < $1.date })
    }

    private static func period(_ all: [GhostDecision], from start: Date, to end: Date,
                               comparisons: [DayComparison], reviews: [MealReviewResult]) -> PeriodStats {
        let ds = all.filter { $0.date >= start && $0.date < end }
        let glucose = ds.compactMap(\.glucose).filter(\.isFinite)
        let inRange = glucose.filter { $0 >= low && $0 <= high }.count
        let ofPeriod = reviews.filter { $0.forecast.createdAt >= start && $0.forecast.createdAt < end }
        func meanAbs(_ values: [Double]) -> Double? {
            let finite = values.filter(\.isFinite)
            return finite.isEmpty ? nil : finite.map(abs).reduce(0, +) / Double(finite.count)
        }
        let entered = comparisons.reduce(0) { $0 + $1.mealsEntered }
        let detected = comparisons.reduce(0) { $0 + $1.mealsDetected }
        return PeriodStats(
            loops: ds.count,
            timeInRange: glucose.isEmpty ? nil : Double(inRange) / Double(glucose.count),
            lows: glucose.filter { $0 < low }.count, highs: glucose.filter { $0 > high }.count,
            meanGlucose: glucose.isEmpty ? nil : glucose.reduce(0, +) / Double(glucose.count),
            peak: glucose.max(), alerts: ds.filter { $0.alert != nil }.count,
            realUnits: ds.map(\.realBolusUnits).filter(\.isFinite).reduce(0, +),
            ghostUnits: ds.map(\.totalUnits).filter(\.isFinite).reduce(0, +),
            mealsEntered: entered, mealsDetected: detected, missedMeals: entered - detected,
            falseDetections: comparisons.reduce(0) { $0 + $1.falseDetections },
            meanAbsPeakError: meanAbs(ofPeriod.compactMap(\.peakError)),
            meanAbsCarbError: meanAbs(ofPeriod.compactMap(\.carbError)),
            reconstructedLoops: ds.contains(where: \.reconstructed) ? ds.filter(\.reconstructed).count : nil)
    }

    /// Valeur EXACTE d'un réglage (« from » doit la recopier telle quelle : 0,35 et non 0,4) : écriture décimale
    /// la plus courte qui redonne le même nombre, virgule décimale.
    static func exact(_ value: Double?) -> String {
        guard let value, value.isFinite else { return value == nil ? "—" : "?" }
        var text = "\(value)"
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: ",")
    }

    // MARK: - Demande à Claude

    /// Consigne (`system`) et rapport complet (`user`) pour Claude. Le rapport ne contient que le prénom, des
    /// heures, des valeurs et des raisons : aucun identifiant de repas, d'appareil ni de compte.
    /// - Parameter diagnostics: contrôle de qualité et détail des repas, verrous et montées du jour, en tête du
    ///   rapport (`DebriefDiagnostics`).
    public static func claudeRequest(stats: DebriefStats, reviews: [MealReviewResult], settings: AlgorithmSettings,
                                     history: [AlgorithmSettings],
                                     diagnostics: DebriefDiagnostics? = nil) -> (system: String, user: String) {
        (systemPrompt(), report(stats: stats, reviews: reviews, settings: settings, history: history,
                                diagnostics: diagnostics))
    }

    static func systemPrompt() -> String {
        let parameters = AlgorithmSettings.parameterNames.map { name -> String in
            let range = AlgorithmSettings.bounds[name] ?? 0...0
            return "- \(name) : entre \(exact(range.lowerBound)) et \(exact(range.upperBound))"
                + " (\(description(of: name)))"
        }.joined(separator: "\n")
        return """
        Tu analyses la journée de \(firstName), diabétique de type 1, et les décisions d'un « fantôme » : une \
        simulation de boucle fermée qui n'envoie jamais rien à la pompe. Le rapport qui suit contient les \
        statistiques du jour et des 7 derniers jours, l'analyse de chaque repas (prévu contre réel), chaque \
        décision du fantôme avec sa raison, les réglages actuels avec leurs bornes et l'historique des versions.

        Le rapport commence par une section « Qualité des données » : des contrôles OK, KO, NON MESURÉ ou INFO. \
        Si un contrôle est KO, commence ta réponse en le disant, en nommant le ou les contrôles KO ; n'invente \
        aucune explication pour combler les données manquantes ou incohérentes ; ne propose aucune correction et \
        réponds {"changes":[]}. NON MESURÉ et INFO ne bloquent pas, mais tiens-en compte et ne les présente pas \
        comme des faits vérifiés. Les sections suivantes donnent, pour chaque repas saisi, son statut et sa raison \
        (pente, seuil, fenêtre, verrous, trous de capteur), la légende des verrous avec la valeur mesurée contre \
        le seuil, les montées de glycémie et la trace de la détection, et l'effet de chaque correction récente \
        sur le rejeu : appuie-toi sur ces valeurs. Un paramètre qui n'a eu aucun effet sur le rejeu ne doit pas \
        être re-proposé pour le même motif.

        Réponds en français, d'abord par un débrief court et concret en trois parties : ce qui va, ce qui ne va \
        pas, comment améliorer. Termine ta réponse par exactement un bloc de code ```json, et rien après, de la \
        forme :
        ```json
        {"changes":[{"parameter":"preBolusShare","from":0.3,"to":0.35,"reason":"pic trop haut le midi"}]}
        ```
        Si aucune correction n'est justifiée, réponds {"changes":[]}. « from » doit être la valeur actuelle exacte.

        Paramètres que tu peux proposer de modifier, et seulement eux, sans sortir des bornes :
        \(parameters)

        Les sécurités sont gelées : tu ne dois jamais proposer de les modifier, l'application rejette toute \
        proposition qui les vise ou qui sort des bornes. Sont gelés : les verrous V1 à V10, la nuit de 0 h à \
        6 h sans dose automatique, le plancher anti-hypo de 100 mg/dL sans repas, les plafonds par dose et par \
        heure, le seuil de validation de 5 U, le maximum de 80 % du bolus estimé, la règle des 30 repas connus, \
        et les réglages de traitement du diabétologue (sensibilité, ratio, cible). Chaque correction acceptée \
        est rejouée sur les 14 derniers jours et refusée si elle crée une seule hypo simulée ou baisse le temps \
        dans la cible : propose des changements prudents, un ou deux à la fois.
        """
    }

    static func description(of parameter: String) -> String {
        switch parameter {
        case "riseSlope": return "pente de montée hors heures habituelles, mg/dL/min sur 15 min"
        case "riseSlopeInWindow": return "pente de montée aux heures habituelles, mg/dL/min sur 15 min"
        case "preBolusLead": return "avance du pré-bolus sur l'heure habituelle, min"
        case "preBolusShare": return "part du bolus estimé donnée en pré-bolus"
        case "totalShare": return "part totale du bolus estimé, pré-bolus compris"
        case "carbPercentile": return "centile de l'estimation basse des glucides"
        default:
            let moment = parameter.replacingOccurrences(of: AlgorithmSettings.offsetPrefix, with: "")
            return "décalage de l'heure habituelle du moment « \(moment) », min"
        }
    }

    static func report(stats: DebriefStats, reviews: [MealReviewResult], settings: AlgorithmSettings,
                       history: [AlgorithmSettings], diagnostics: DebriefDiagnostics? = nil) -> String {
        let time = formatter("HH:mm", stats.timeZone)
        let date = formatter("EEEE d MMMM yyyy", stats.timeZone)
        func n(_ v: Double?) -> String { v.map { $0.isFinite ? MealReview.number($0) : "?" } ?? "—" }
        func pct(_ v: Double?) -> String { v.map { MealReview.number($0 * 100) + " %" } ?? "—" }
        func block(_ title: String, _ p: PeriodStats) -> String {
            """
            ## \(title)
            - Boucles : \(p.loops)
            - Temps dans la cible (70–180) : \(pct(p.timeInRange))
            - Glycémie moyenne : \(n(p.meanGlucose)) mg/dL ; pic : \(n(p.peak)) mg/dL
            - Glycémies sous 70 : \(p.lows) ; au-dessus de 180 : \(p.highs)
            - Alertes repas : \(p.alerts)
            - Insuline réelle : \(n(p.realUnits)) U ; insuline du fantôme : \(n(p.ghostUnits)) U
            - Repas saisis : \(p.mealsEntered) ; repérés : \(p.mealsDetected) ; manqués : \(p.missedMeals) ; \
            fausses détections : \(p.falseDetections)
            - Écart moyen de pic prévu/réel : \(n(p.meanAbsPeakError)) mg/dL ; écart moyen de glucides : \
            \(n(p.meanAbsCarbError)) g
            """ + (p.reconstructedLoops.map {
                "\n- Boucles reconstituées après coup (prévision de Loop estimée, avant l'installation) : \($0)"
            } ?? "")
        }

        var lines: [String] = []
        lines.append("# Débrief de \(firstName), \(date.string(from: stats.day))")
        lines.append("")
        if let diagnostics {
            lines.append(contentsOf: diagnostics.qualityLines())
            lines.append("")
        }
        lines.append(block("Statistiques du jour", stats.today))
        lines.append("")
        lines.append(block("Statistiques des 7 derniers jours", stats.week))
        lines.append("")
        lines.append("## Repas du jour (prévu contre réel)")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = stats.timeZone
        let dayEnd = cal.date(byAdding: .day, value: 1, to: stats.day) ?? stats.day.addingTimeInterval(86400)
        let ofDay = reviews.filter { $0.forecast.createdAt >= stats.day && $0.forecast.createdAt < dayEnd }
            .sorted { $0.forecast.createdAt < $1.forecast.createdAt }
        if ofDay.isEmpty {
            lines.append(diagnostics == nil ? "Aucun repas analysé."
                         : "Aucun épisode de repas ouvert par le fantôme (repas saisis : section suivante).")
        }
        for r in ofDay {
            let f = r.forecast
            var meal = "- \(f.moment.rawValue), épisode ouvert à \(time.string(from: f.createdAt))"
                + (f.anticipated ? " (pré-bolus)" : " (montée repérée)")
                + " ; prévu \(time.string(from: r.plannedStart))"
                + ", réel \(r.actualStart.map { time.string(from: $0) } ?? "—")"
                + " ; glucides estimés \(n(r.plannedCarbs)) g, saisis \(n(r.enteredCarbs)) g"
                + " ; pic prévu \(n(r.plannedPeak)), réel \(n(r.actualPeak))"
                + " ; doses prévues \(n(r.plannedUnits)) U, fantôme \(n(r.ghostUnits)) U, réelles \(n(r.realUnits)) U"
            let checks = r.checkpoints.map { "+\(n($0.minutes)) min : prévu \(n($0.expected)), réel \(n($0.actual))" }
            if !checks.isEmpty { meal += " ; " + checks.joined(separator: ", ") }
            meal += " ; réglages version \(f.algorithmVersion)"
            lines.append(meal)
            lines.append("  Analyse : \(r.analysis)")
        }
        lines.append("")
        if let diagnostics {
            lines.append(contentsOf: diagnostics.detailLines())
            lines.append("")
        }
        lines.append("## Actions automatiques du jour (heure, mode, simulée ou réelle, action, glycémie, raison)")
        let actions = stats.actions ?? []
        if actions.isEmpty { lines.append("Aucune action (boucle ouverte, ou rien à faire).") }
        for a in actions {
            lines.append("- \(time.string(from: a.date)) | \(a.mode?.title ?? "mode inconnu") | "
                         + (a.simulated ? "simulée" : "réelle") + " | \(a.summary) | \(n(a.glucose)) mg/dL | \(a.reason)")
        }
        lines.append("")
        lines.append("## Décisions du fantôme (heure, glycémie, correction, repas, verrous, raison)")
        if stats.decisions.isEmpty { lines.append("Aucune décision.") }
        for d in stats.decisions {
            var line = "- \(time.string(from: d.date)) | \(n(d.glucose)) mg/dL | correction \(n(d.correctionUnits)) U"
                + " | repas \(n(d.mealUnits)) U"
            if !d.locks.isEmpty { line += " | verrous " + d.locks.map(\.rawValue).joined(separator: ", ") }
            if let alert = d.alert { line += " | alerte \(alert.rawValue)" }
            line += " | \(d.reason)"
            lines.append(line)
        }
        lines.append("")
        lines.append("## Réglages actuels de l'algorithme (version \(settings.version))")
        for name in AlgorithmSettings.parameterNames {
            let range = AlgorithmSettings.bounds[name] ?? 0...0
            lines.append("- \(name) = \(exact(settings.value(of: name))) (bornes \(exact(range.lowerBound)) – "
                         + "\(exact(range.upperBound)) ; \(description(of: name)))")
        }
        lines.append("")
        lines.append("## Historique des versions des réglages")
        if history.isEmpty { lines.append("Aucune version précédente.") }
        for h in history.sorted(by: { $0.version < $1.version }) {
            let diff = AlgorithmSettings.parameterNames.compactMap { name -> String? in
                guard let value = h.value(of: name), let base = AlgorithmSettings.default.value(of: name),
                      abs(value - base) > 1e-9 else { return nil }
                return "\(name) = \(exact(value))"
            }
            lines.append("- version \(h.version) : " + (diff.isEmpty ? "valeurs d'origine" : diff.joined(separator: ", ")))
        }
        return lines.joined(separator: "\n")
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    // MARK: - Réponse de Claude

    private struct Payload: Decodable {
        struct Change: Decodable {
            var parameter: String?
            var from: Double?
            var to: Double?
            var reason: String?
        }
        var changes: [Change]
    }

    /// Texte du débrief et corrections proposées. Bloc JSON absent, illisible ou incomplet : aucune correction
    /// (les corrections lues passent encore par `AlgorithmSettings.applying` et le rejeu).
    public static func parse(_ response: String) -> (text: String, changes: [SettingChange]) {
        guard let open = response.range(of: "```json", options: [.backwards, .caseInsensitive]) else {
            return (response.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        let afterOpen = response[open.upperBound...]
        let close = afterOpen.range(of: "```")
        let json = close.map { afterOpen[..<$0.lowerBound] } ?? afterOpen
        let rest = close.map { String(afterOpen[$0.upperBound...]) } ?? ""
        let text = (String(response[..<open.lowerBound]) + rest).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(json.utf8)) else { return (text, []) }
        let changes = payload.changes.compactMap { c -> SettingChange? in
            guard let parameter = c.parameter, let from = c.from, let to = c.to else { return nil }
            return SettingChange(parameter: parameter, from: from, to: to, reason: c.reason ?? "")
        }
        return (text, changes)
    }
}
