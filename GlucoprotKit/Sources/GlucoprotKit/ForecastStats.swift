import Foundation

/// Filtre de la rubrique Analyse › Fiabilité des prévisions : type, période, moment de repas et étiquettes.
struct ForecastFilter: Hashable {
    enum Period: String, CaseIterable, Identifiable {
        case week, month, quarter, all

        var id: String { rawValue }

        var label: String {
            switch self {
            case .week: "7 j"
            case .month: "30 j"
            case .quarter: "90 j"
            case .all: "Tout"
            }
        }

        var detail: String {
            switch self {
            case .week: "les 7 derniers jours"
            case .month: "les 30 derniers jours"
            case .quarter: "les 90 derniers jours"
            case .all: "tout le journal"
            }
        }

        var days: Double? {
            switch self {
            case .week: 7
            case .month: 30
            case .quarter: 90
            case .all: nil
            }
        }
    }

    enum Tag: String, CaseIterable, Identifiable {
        case sport, alcohol, fatty

        var id: String { rawValue }

        var label: String {
            switch self {
            case .sport: "Jour sportif"
            case .alcohol: "Alcool"
            case .fatty: "Repas gras"
            }
        }

        /// Pastille de filtre.
        var shortLabel: String {
            switch self {
            case .sport: "Sport"
            case .alcohol: "Alcool"
            case .fatty: "Gras"
            }
        }

        var symbol: String {
            switch self {
            case .sport: "figure.run"
            case .alcohol: "wineglass"
            case .fatty: "fork.knife"
            }
        }

        func matches(_ inputs: ForecastEntry.Inputs) -> Bool {
            switch self {
            case .sport: inputs.sportDay == true
            case .alcohol: inputs.alcohol == true
            case .fatty: inputs.fatty == true
            }
        }
    }

    var kind: ForecastEntry.Kind?
    var period = Period.month
    var moment: MealMoment?
    /// Toutes demandées à la fois.
    var tags: Set<Tag> = []

    /// Les entrées retenues, dans leur ordre. Un moment ou une étiquette écarte les pesées.
    func apply(_ entries: [ForecastEntry], now: Date) -> [ForecastEntry] {
        let start = period.days.map { now.addingTimeInterval(-$0 * 86_400) }
        return entries.filter { entry in
            (kind == nil || entry.kind == kind)
                && (start.map { entry.createdAt >= $0 } ?? true)
                && (moment == nil || entry.inputs.moment == moment)
                && tags.allSatisfy { $0.matches(entry.inputs) }
        }
    }

    /// « Glycémie, déjeuner, repas gras, les 30 derniers jours », pour l'export et Claude.
    var label: String {
        var parts = [kind.map(ForecastStats.title) ?? "Toutes les prévisions"]
        if let moment { parts.append(moment.label.lowercased()) }
        parts += Tag.allCases.filter(tags.contains).map { $0.label.lowercased() }
        parts.append(period.detail)
        return parts.joined(separator: ", ")
    }
}

/// Écart moyen et biais d'un horizon. Écart = mesuré − prévu : un biais positif, c'est plus haut que prévu.
struct HorizonStats: Hashable {
    var minutes: Int
    var count: Int
    var meanAbsoluteError: Double
    var bias: Double
}

/// Bilan d'un type de prévision.
struct KindStats: Hashable {
    var kind: ForecastEntry.Kind
    var count: Int
    var horizons: [HorizonStats]
    /// Bolus et resucrage, sur les 4 h qui suivent.
    var outcomes = 0
    var meanTimeInRange: Double?
    var hypos = 0
    var hypers = 0
    /// Bolus : dose faite − dose conseillée, en moyenne (U).
    var doseGap: Double?

    func horizon(_ minutes: Int) -> HorizonStats? { horizons.first { $0.minutes == minutes } }
}

/// Statistiques du journal (fonctions pures). Glycémies en mg/dL, converties à l'affichage.
enum ForecastStats {
    /// Horizon de la phrase de résumé et de la ligne de l'écran Repas.
    static let summaryHorizon = 120
    /// Ligne « Fiabilité récente » : à partir de 5 prévisions complètes, les 20 dernières des 30 derniers jours.
    static let recentMinimum = 5
    static let recentCount = 20
    static let recentDays = 30.0

    static func title(_ kind: ForecastEntry.Kind) -> String {
        switch kind {
        case .glucose: "Glycémie"
        case .bolus: "Bolus"
        case .resugar: "Resucrage"
        case .weight: "Poids"
        }
    }

    static func symbol(_ kind: ForecastEntry.Kind) -> String {
        switch kind {
        case .glucose: "chart.xyaxis.line"
        case .bolus: "syringe"
        case .resugar: "cube.fill"
        case .weight: "scalemass"
        }
    }

    /// « 30 min », « 2 h » ; le poids se compare « à la pesée ».
    static func horizonLabel(_ minutes: Int, kind: ForecastEntry.Kind = .glucose) -> String {
        guard kind != .weight else { return "à la pesée" }
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    /// Écart moyen et biais par horizon, sur les écarts mesurés.
    static func horizons(_ entries: [ForecastEntry]) -> [HorizonStats] {
        let errors = Dictionary(grouping: entries.flatMap { $0.outcome?.errors ?? [] }, by: \.minutes)
        return errors.keys.sorted().map { minutes in aggregate(errors[minutes]!.map(\.value), minutes: minutes) }
    }

    /// Poids : un seul « horizon », la pesée, quel que soit l'écart entre deux pesées (1 jour, 7 jours…).
    /// `minutes` vaut 0 : il ne sert qu'à l'identifier.
    static func weighIns(_ entries: [ForecastEntry]) -> [HorizonStats] {
        let values = entries.flatMap { $0.outcome?.errors ?? [] }.map(\.value)
        return values.isEmpty ? [] : [aggregate(values, minutes: 0)]
    }

    private static func aggregate(_ values: [Double], minutes: Int) -> HorizonStats {
        let count = Double(values.count)
        return HorizonStats(minutes: minutes, count: values.count,
                            meanAbsoluteError: values.reduce(0) { $0 + abs($1) } / count,
                            bias: values.reduce(0, +) / count)
    }

    /// Biais de la courbe de glycémie par horizon (mg/dL) : base des réglages du modèle à proposer plus tard.
    static func glucoseBiasByHorizon(_ entries: [ForecastEntry]) -> [Int: Double] {
        Dictionary(uniqueKeysWithValues: horizons(entries.filter { $0.kind == .glucose }).map { ($0.minutes, $0.bias) })
    }

    static func stats(_ kind: ForecastEntry.Kind, _ entries: [ForecastEntry]) -> KindStats {
        let mine = entries.filter { $0.kind == kind }
        var stats = KindStats(kind: kind, count: mine.count, horizons: kind == .weight ? weighIns(mine) : horizons(mine))
        // Fenêtres de 4 h avec au moins une mesure : capteur absent, le repas ne compte pas.
        let windows = mine.compactMap(\.outcome).filter { ($0.readings ?? 0) > 0 }
        stats.outcomes = windows.count
        let ranges = windows.compactMap(\.timeInRange)
        stats.meanTimeInRange = ranges.isEmpty ? nil : ranges.reduce(0, +) / Double(ranges.count)
        stats.hypos = windows.filter { $0.hypo == true }.count
        stats.hypers = windows.filter { $0.hyper == true }.count
        let gaps = mine.compactMap { entry in entry.inputs.doneBolus.flatMap { done in entry.inputs.advisedBolus.map { done - $0 } } }
        stats.doseGap = gaps.isEmpty ? nil : gaps.reduce(0, +) / Double(gaps.count)
        return stats
    }

    /// Une phrase par type, dans l'unité choisie ; nil sans résultat mesuré.
    static func summary(_ stats: KindStats, settings: Settings) -> String? {
        let unit = settings.glucoseUnit
        let digits = unit.fractionDigits
        let glucose = { (mgdl: Double) in "\((mgdl * unit.fromMgdl).fr(digits)) \(unit.label)" }
        /// « 9 mg/dL plus haut que prévu », ou « comme prévu » quand l'écart arrondi est nul.
        func direction(_ bias: Double, format: (Double) -> String, rounded: Double, higher: String, lower: String) -> String {
            rounded == 0 ? "comme prévu" : "\(format(abs(bias))) \(bias > 0 ? higher : lower) que prévu"
        }
        switch stats.kind {
        case .glucose, .resugar:
            let minutes = stats.kind == .glucose ? summaryHorizon : ForecastJournal.resugarMinutes
            guard let h = stats.horizon(minutes) else { return nil }
            let rounded = (abs(h.bias) * unit.fromMgdl * pow(10, Double(digits))).rounded()
            let verb = stats.kind == .glucose ? "tu termines" : "tu es"
            return "\(title(stats.kind)) à \(horizonLabel(minutes)) : écart moyen \(glucose(h.meanAbsoluteError)), \(verb) en moyenne "
                + direction(h.bias, format: glucose, rounded: rounded, higher: "plus haut", lower: "plus bas")
        case .weight:
            guard let h = stats.horizons.first else { return nil }
            let kg = { (v: Double) in "\(v.fr(1)) kg" }
            return "Poids à la pesée : écart moyen \(kg(h.meanAbsoluteError)), tu pèses en moyenne "
                + direction(h.bias, format: kg, rounded: (abs(h.bias) * 10).rounded(), higher: "de plus", lower: "de moins")
        case .bolus:
            guard stats.outcomes > 0, let range = stats.meanTimeInRange else { return nil }
            let plural = { (n: Int, word: String) in "\(n) \(word)\(n > 1 ? "s" : "")" }
            var text = "Bolus : sur \(stats.outcomes) repas, \(range.fr(0)) % du temps dans la cible sur 4 h, "
                + "\(plural(stats.hypos, "hypo")) et \(plural(stats.hypers, "hyper"))"
            if let gap = stats.doseGap {
                let step = settings.bolusDigits
                let rounded = (abs(gap) * pow(10, Double(step))).rounded()
                text += rounded == 0 ? " ; dose faite comme conseillé"
                    : " ; dose faite en moyenne \(abs(gap).fr(step)) U de \(gap > 0 ? "plus" : "moins") que conseillé"
            }
            return text
        }
    }

    /// Écart moyen à 2 h des dernières prévisions de glycémie (mg/dL), nil sous 5 prévisions mesurées.
    static func recentReliability(_ entries: [ForecastEntry], now: Date) -> Double? {
        let recent = entries
            .filter { $0.kind == .glucose && $0.createdAt >= now.addingTimeInterval(-recentDays * 86_400) && $0.error(at: summaryHorizon) != nil }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(recentCount)
        guard recent.count >= recentMinimum else { return nil }
        return recent.reduce(0) { $0 + abs($1.error(at: summaryHorizon) ?? 0) } / Double(recent.count)
    }

    /// Glycémie à 2 h selon le contexte : moment du repas, repas gras, sport, alcool. Seuls les groupes mesurés.
    static func contexts(_ entries: [ForecastEntry]) -> [(label: String, stats: HorizonStats)] {
        let glucose = entries.filter { $0.kind == .glucose }
        func group(_ label: String, _ test: (ForecastEntry) -> Bool) -> (label: String, stats: HorizonStats)? {
            horizons(glucose.filter(test)).first { $0.minutes == summaryHorizon }.map { (label, $0) }
        }
        var groups = MealMoment.allCases.compactMap { moment in group(moment.label) { $0.inputs.moment == moment } }
        groups += [
            group("Repas gras ou riche en protéines") { $0.inputs.fatty == true },
            group("Autres repas") { $0.inputs.fatty == false },
            group("Jour sportif") { $0.inputs.sportDay == true },
            group("Jour sans sport") { $0.inputs.sportDay == false },
            group("Alcool (repas ou 12 h avant)") { $0.inputs.alcohol == true },
            group("Sans alcool") { $0.inputs.alcohol == false },
        ].compactMap { $0 }
        return groups
    }
}
