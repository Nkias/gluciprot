import Foundation

/// Module « Export et présentation du Suivi » (demande du 21/11/2026) : calcul pur, sans écran.
/// La présentation décrit des faits et des chiffres. Elle ne donne ni avis, ni diagnostic, ni conseil,
/// et ne suppose aucune information médicale : tout vient des données enregistrées et des réglages.

// MARK: Rubriques de Suivi

/// Une carte de l'onglet Suivi, exportable seule.
enum TrendRubric: String, CaseIterable, Identifiable {
    case calories, burned, protein, glucose, overlay, cholesterol, sleep, heart, weight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .calories: "Calories mangées"
        case .burned: "Calories dépensées"
        case .protein: "Protéines"
        case .glucose: "Glycémie et insuline"
        case .overlay: "Vue superposée"
        case .cholesterol: "Cholestérol"
        case .sleep: "Sommeil"
        case .heart: "Cœur"
        case .weight: "Poids"
        }
    }

    /// Thème de l'écran Analyse utilisé pour « Étudier avec une IA ».
    var topic: AnalysisTopic {
        switch self {
        case .calories, .protein: .nutrition
        case .burned, .weight: .weight
        case .glucose, .overlay: .glucose
        case .cholesterol: .cholesterol
        case .sleep, .heart: .heartSleep
        }
    }

    /// Morceau du nom de fichier, sans accent ni espace.
    var fileStem: String {
        switch self {
        case .calories: "calories"
        case .burned: "depense"
        case .protein: "proteines"
        case .glucose: "glycemie"
        case .overlay: "vue-superposee"
        case .cholesterol: "cholesterol"
        case .sleep: "sommeil"
        case .heart: "coeur"
        case .weight: "poids"
        }
    }
}

// MARK: Périodes de la présentation

enum PresentationPeriod: String, CaseIterable, Identifiable {
    case week, month, quarter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .week: "7 j"
        case .month: "30 j"
        case .quarter: "3 mois"
        }
    }

    /// Jours affichés, dernier jour compris.
    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 90
        }
    }

    /// Période de l'écran Analyse la plus proche.
    var analysis: AnalysisPeriod {
        switch self {
        case .week: .week
        case .month: .month
        case .quarter: .quarter
        }
    }

    /// Les recoupements demandent au moins 8 jours « avec » et 8 jours « sans » : ils sont calculés sur
    /// 30 jours au minimum, même quand on ne regarde qu'une semaine (décision de Caroline du 21/11/2026).
    var linksDays: Int { self == .quarter ? 90 : 30 }

    var linksLabel: String {
        self == .quarter ? "Recoupements calculés sur les 3 derniers mois" : "Recoupements calculés sur les 30 derniers jours"
    }

    func interval(end: Date, calendar: Calendar = .current) -> DateInterval {
        Self.span(days: days, end: end, calendar: calendar)
    }

    /// Période de même durée, juste avant.
    func previous(end: Date, calendar: Calendar = .current) -> DateInterval {
        let current = interval(end: end, calendar: calendar)
        let start = calendar.date(byAdding: .day, value: -days, to: current.start) ?? current.start
        return DateInterval(start: start, end: current.start)
    }

    func linksInterval(end: Date, calendar: Calendar = .current) -> DateInterval {
        Self.span(days: linksDays, end: end, calendar: calendar)
    }

    /// `days` jours entiers, du début du premier jour à la fin du jour de `end`.
    static func span(days: Int, end: Date, calendar: Calendar) -> DateInterval {
        let lastDay = calendar.startOfDay(for: end)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: lastDay) ?? lastDay
        let stop = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? end
        return DateInterval(start: start, end: stop)
    }
}

// MARK: Tableaux (CSV)

/// Tableau de données d'une rubrique : une ligne par jour ou par point.
struct TrendTable: Equatable {
    var headers: [String]
    var rows: [[String]]

    static let empty = TrendTable(headers: [], rows: [])
}

enum TrendCSV {
    /// Séparateur « ; ». Chaque cellule passe par `MealHistoryExport.field` : un texte commençant par
    /// « = », « + », « - » ou « @ » n'est pas lu comme une formule par un tableur.
    static func make(headers: [String], rows: [[String]]) -> String {
        ([headers] + rows)
            .map { $0.map(MealHistoryExport.field).joined(separator: ";") }
            .joined(separator: "\r\n") + "\r\n"
    }

    static func make(_ table: TrendTable) -> String { make(headers: table.headers, rows: table.rows) }

    static func fileName(_ stem: String, end: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: end)
        return String(format: "suivi-%@-%04d-%02d-%02d", stem, c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Fichier temporaire « suivi-<rubrique>-<aaaa-mm-jj>.csv » ; nil si l'écriture échoue.
    static func write(_ csv: String, stem: String, end: Date) -> URL? {
        MealHistoryExport.write(csv, name: fileName(stem, end: end))
    }

    /// « 2026-11-21 », dans le fuseau du téléphone.
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// « 2026-11-21 08:35 », dans le fuseau du téléphone.
    static func stamp(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return day(date, calendar: calendar) + String(format: " %02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// Période de l'écran Analyse la plus proche d'un nombre de jours affichés.
    static func analysisPeriod(days: Int) -> AnalysisPeriod {
        switch days {
        case ...1: .day
        case ...7: .week
        case ...30: .month
        case ...90: .quarter
        case ...183: .halfYear
        default: .year
        }
    }
}

// MARK: Présentation

struct PresentationFigure: Equatable, Identifiable {
    let label: String
    let value: String
    /// Même chiffre sur la période précédente, s'il existe.
    let previous: String?

    var id: String { label }
}

struct PresentationPoint: Equatable, Identifiable {
    let day: Date
    let value: Double

    var id: Date { day }
}

struct PresentationSection: Equatable, Identifiable {
    enum Kind: String, CaseIterable {
        case glucose, insulin, nutrition, energyWeight, heart, sleep, cholesterol

        var title: String {
            switch self {
            case .glucose: "Glycémie"
            case .insulin: "Insuline"
            case .nutrition: "Alimentation"
            case .energyWeight: "Dépense et poids"
            case .heart: "Cœur"
            case .sleep: "Sommeil"
            case .cholesterol: "Cholestérol"
            }
        }

        var fileStem: String {
            switch self {
            case .glucose: "glycemie"
            case .insulin: "insuline"
            case .nutrition: "alimentation"
            case .energyWeight: "depense-poids"
            case .heart: "coeur"
            case .sleep: "sommeil"
            case .cholesterol: "cholesterol"
            }
        }
    }

    let kind: Kind
    let figures: [PresentationFigure]
    let sentences: [String]
    /// Une valeur par jour pour le mini-graphe ; vide si sans objet.
    let series: [PresentationPoint]
    /// Légende du mini-graphe (« Glycémie moyenne par jour »).
    let seriesLabel: String
    let table: TrendTable

    var id: String { kind.rawValue }
    var title: String { kind.title }
}

struct Presentation: Equatable {
    let period: PresentationPeriod
    let interval: DateInterval
    /// « En bref ».
    let summary: [String]
    /// Seulement les rubriques qui ont des données.
    let sections: [PresentationSection]
    /// Rubriques suivies mais sans donnée sur la période.
    let missing: [String]
    let links: [ObservedLink]
    /// Phrases des recoupements, déjà formatées dans l'unité réglée.
    let linkSentences: [String]
    let linksLabel: String
    let linksEmptyNote: String?

    static let emptySummary = "Aucune donnée sur cette période."
    static let linksEmpty = "Pas assez de jours pour comparer"
}

enum PresentationBuilder {
    /// `deliveries` doit couvrir la période et la période précédente.
    static func make(inputs: ReviewInputs, deliveries: [InsulinDelivery], lipids: [LipidResult],
                     period: PresentationPeriod, end: Date, calendar: Calendar = .current) -> Presentation {
        let interval = period.interval(end: end, calendar: calendar)
        let previous = period.previous(end: end, calendar: calendar)
        let settings = inputs.settings
        var sections: [PresentationSection] = []
        var missing: [String] = []

        if settings.tracksGlucose {
            if let section = glucose(inputs, interval, previous, calendar) {
                sections.append(section)
            } else {
                missing.append("Glycémie : aucune mesure du capteur sur la période")
            }
            if let section = insulin(deliveries, interval, previous, calendar) { sections.append(section) }
        }
        if let section = nutrition(inputs, interval, previous, calendar) { sections.append(section) }
        if let section = energyWeight(inputs, interval, previous, calendar) { sections.append(section) }
        if let section = heart(inputs, interval, previous, calendar) { sections.append(section) }
        if let section = sleep(inputs, interval, previous, calendar) { sections.append(section) }
        if settings.tracksCholesterol {
            if let section = cholesterol(lipids, interval) {
                sections.append(section)
            } else {
                missing.append("Cholestérol : aucun bilan sur la période")
            }
        }

        let links = Array(ObservedLinks.links(inputs: inputs, interval: period.linksInterval(end: end, calendar: calendar),
                                              calendar: calendar).prefix(ObservedLinks.shownCount))
        let summary = sections.isEmpty ? [Presentation.emptySummary] : Array(sections.compactMap(\.sentences.first).prefix(6))
        return Presentation(period: period, interval: interval, summary: summary, sections: sections, missing: missing,
                            links: links, linkSentences: links.map { $0.sentence(settings: settings) },
                            linksLabel: period.linksLabel, linksEmptyNote: links.isEmpty ? Presentation.linksEmpty : nil)
    }

    /// « plus haut », « plus bas » ou « stable » (écart relatif sous 5 %) : un constat, jamais un jugement.
    static func direction(_ current: Double, _ previous: Double) -> String {
        guard previous != 0 else { return current == 0 ? "stable" : (current > 0 ? "plus haut" : "plus bas") }
        let change = (current - previous) / abs(previous)
        if abs(change) < 0.05 { return "stable" }
        return change > 0 ? "plus haut" : "plus bas"
    }

    /// Texte brut de la présentation, joint au contexte envoyé à une IA ou copié dans un PDF.
    static func plainText(_ p: Presentation, calendar: Calendar = .current) -> String {
        var lines = ["Présentation automatique (faits et chiffres, sans avis médical) : \(periodLabel(p.interval, calendar: calendar))", ""]
        lines.append("En bref")
        lines += p.summary.map { "- \($0)" }
        for section in p.sections {
            lines += ["", section.title]
            lines += section.figures.map { figure in
                "- \(figure.label) : \(figure.value)" + (figure.previous.map { " (période précédente : \($0))" } ?? "")
            }
        }
        lines += ["", "Recoupements (\(p.linksLabel))"]
        if let note = p.linksEmptyNote {
            lines.append("- \(note)")
        } else {
            lines += p.linkSentences.map { "- \($0)" }
            lines.append(ObservedLinks.caution)
        }
        if !p.missing.isEmpty {
            lines.append("")
            lines += p.missing.map { "- \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    /// « du 15 nov. au 21 nov. 2026 ».
    static func periodLabel(_ interval: DateInterval, calendar: Calendar = .current) -> String {
        let last = interval.end.addingTimeInterval(-1)
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = Locale(identifier: "fr_FR")
        return "du \(interval.start.formatted(style)) au \(last.formatted(style.year()))"
    }

    // MARK: Sections

    private static func glucose(_ inputs: ReviewInputs, _ interval: DateInterval, _ previous: DateInterval,
                                _ calendar: Calendar) -> PresentationSection? {
        let settings = inputs.settings
        let unit = settings.glucoseUnit
        let sensor = inputs.readings.filter(\.source.isSensor)
        func values(_ i: DateInterval) -> [GlucoseReading] { sensor.filter { $0.date >= i.start && $0.date < i.end } }
        let now = values(interval)
        guard !now.isEmpty else { return nil }
        let before = values(previous)

        struct Stats { let mean, inRange, below, above: Double }
        func stats(_ readings: [GlucoseReading]) -> Stats? {
            guard !readings.isEmpty else { return nil }
            let v = readings.map { $0.value(in: unit) }
            let n = Double(v.count)
            func share(_ test: (Double) -> Bool) -> Double { Double(v.filter(test).count) / n * 100 }
            return Stats(mean: v.reduce(0, +) / n,
                         inRange: share { $0 >= settings.rangeLow && $0 <= settings.rangeHigh },
                         below: share { $0 < settings.rangeLow },
                         above: share { $0 > settings.rangeHigh })
        }
        guard let a = stats(now) else { return nil }
        let b = stats(before)
        let byDay = Dictionary(grouping: now) { calendar.startOfDay(for: $0.date) }
        let series = byDay.keys.sorted().map { day -> PresentationPoint in
            let v = (byDay[day] ?? []).map { $0.value(in: unit) }
            return PresentationPoint(day: day, value: v.reduce(0, +) / Double(max(v.count, 1)))
        }
        func pct(_ value: Double) -> String { "\(value.fr(0)) %" }
        let low = settings.formatGlucose(settings.rangeLow), high = settings.formatGlucose(settings.rangeHigh)
        let figures = [
            PresentationFigure(label: "Glycémie moyenne", value: settings.formatGlucose(a.mean), previous: b.map { settings.formatGlucose($0.mean) }),
            PresentationFigure(label: "Temps dans la cible", value: pct(a.inRange), previous: b.map { pct($0.inRange) }),
            PresentationFigure(label: "Temps sous \(low)", value: pct(a.below), previous: b.map { pct($0.below) }),
            PresentationFigure(label: "Temps au-dessus de \(high)", value: pct(a.above), previous: b.map { pct($0.above) }),
            PresentationFigure(label: "Jours avec mesures", value: "\(byDay.count)", previous: nil),
        ]
        var sentences = [compare("Glycémie moyenne : \(settings.formatGlucose(a.mean))", a.mean, b?.mean,
                                 b.map { settings.formatGlucose($0.mean) })]
        sentences.append("Temps dans la cible (\(low) à \(high)) : \(pct(a.inRange)), sous la cible \(pct(a.below)), au-dessus \(pct(a.above)).")
        let rows = series.map { [dayText($0.day, calendar), $0.value.fr(unit.fractionDigits), "\(byDay[$0.day]?.count ?? 0)"] }
        return PresentationSection(kind: .glucose, figures: figures, sentences: sentences, series: series,
                                   seriesLabel: "Glycémie moyenne par jour (\(unit.label))",
                                   table: TrendTable(headers: ["Jour", "Glycémie moyenne (\(unit.label))", "Mesures"], rows: rows))
    }

    private static func insulin(_ deliveries: [InsulinDelivery], _ interval: DateInterval, _ previous: DateInterval,
                                _ calendar: Calendar) -> PresentationSection? {
        struct Totals { let perDay, bolus, basal: Double; let days: [Date: (bolus: Double, basal: Double)] }
        func totals(_ i: DateInterval) -> Totals? {
            let inside = deliveries.filter { $0.start >= i.start && $0.start < i.end }
            guard !inside.isEmpty else { return nil }
            var days: [Date: (bolus: Double, basal: Double)] = [:]
            for d in inside {
                let day = calendar.startOfDay(for: d.start)
                var entry = days[day] ?? (0, 0)
                if d.kind == .bolus { entry.bolus += d.units } else { entry.basal += d.units }
                days[day] = entry
            }
            let bolus = days.values.reduce(0) { $0 + $1.bolus }, basal = days.values.reduce(0) { $0 + $1.basal }
            return Totals(perDay: (bolus + basal) / Double(days.count), bolus: bolus, basal: basal, days: days)
        }
        guard let a = totals(interval), a.bolus + a.basal > 0 else { return nil }
        let b = totals(previous)
        func units(_ value: Double) -> String { "\(value.fr(1)) U" }
        func share(_ t: Totals) -> String { "\((t.bolus / (t.bolus + t.basal) * 100).fr(0)) %" }
        let figures = [
            PresentationFigure(label: "Insuline par jour", value: units(a.perDay), previous: b.map { units($0.perDay) }),
            PresentationFigure(label: "Part des bolus", value: share(a), previous: b.flatMap { $0.bolus + $0.basal > 0 ? share($0) : nil }),
            PresentationFigure(label: "Bolus sur la période", value: units(a.bolus), previous: nil),
            PresentationFigure(label: "Basale sur la période", value: units(a.basal), previous: nil),
        ]
        let sentences = [compare("Insuline : \(units(a.perDay)) par jour en moyenne", a.perDay, b?.perDay, b.map { units($0.perDay) }),
                         "Sur la période : \(units(a.bolus)) de bolus et \(units(a.basal)) de basale."]
        let sorted = a.days.keys.sorted()
        let series = sorted.map { PresentationPoint(day: $0, value: (a.days[$0]?.bolus ?? 0) + (a.days[$0]?.basal ?? 0)) }
        let rows = sorted.map { [dayText($0, calendar), (a.days[$0]?.bolus ?? 0).fr(2), (a.days[$0]?.basal ?? 0).fr(2)] }
        return PresentationSection(kind: .insulin, figures: figures, sentences: sentences, series: series,
                                   seriesLabel: "Insuline totale par jour (U)",
                                   table: TrendTable(headers: ["Jour", "Bolus (U)", "Basale (U)"], rows: rows))
    }

    private static func nutrition(_ inputs: ReviewInputs, _ interval: DateInterval, _ previous: DateInterval,
                                  _ calendar: Calendar) -> PresentationSection? {
        struct Means { let carbs, kcal, protein: Double; let days: [Date: DayTotals] }
        func means(_ i: DateInterval) -> Means? {
            let meals = inputs.meals.filter { $0.date >= i.start && $0.date < i.end }
            guard !meals.isEmpty else { return nil }
            let days = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }.mapValues { DayTotals(meals: $0) }
            let n = Double(days.count)
            return Means(carbs: days.values.reduce(0) { $0 + $1.carbs } / n, kcal: days.values.reduce(0) { $0 + $1.kcal } / n,
                         protein: days.values.reduce(0) { $0 + $1.protein } / n, days: days)
        }
        guard let a = means(interval) else { return nil }
        let b = means(previous)
        let settings = inputs.settings
        func g(_ value: Double) -> String { "\(value.fr(0)) g" }
        func kcal(_ value: Double) -> String { "\(value.fr(0)) kcal" }
        let figures = [
            PresentationFigure(label: "Glucides par jour", value: g(a.carbs), previous: b.map { g($0.carbs) }),
            PresentationFigure(label: "Calories par jour", value: kcal(a.kcal), previous: b.map { kcal($0.kcal) }),
            PresentationFigure(label: "Protéines par jour", value: g(a.protein), previous: b.map { g($0.protein) }),
            PresentationFigure(label: "Jours avec repas saisis", value: "\(a.days.count)", previous: nil),
        ]
        var sentences = [compare("Glucides : \(g(a.carbs)) par jour en moyenne", a.carbs, b?.carbs, b.map { g($0.carbs) })]
        sentences.append("Protéines : \(g(a.protein)) par jour en moyenne, objectif réglé \(g(settings.proteinGoal)).")
        if let needs = settings.energyNeeds {
            sentences.append("Calories : \(kcal(a.kcal)) par jour en moyenne, objectif réglé \(kcal(needs.goal)).")
        } else {
            sentences.append("Calories : \(kcal(a.kcal)) par jour en moyenne.")
        }
        sentences.append("Moyennes calculées sur les \(a.days.count) jours où des repas sont saisis.")
        let sorted = a.days.keys.sorted()
        let series = sorted.map { PresentationPoint(day: $0, value: a.days[$0]?.carbs ?? 0) }
        let rows = sorted.map { day -> [String] in
            let t = a.days[day] ?? DayTotals(meals: [])
            return [dayText(day, calendar), t.carbs.fr(0), t.kcal.fr(0), t.protein.fr(0)]
        }
        return PresentationSection(kind: .nutrition, figures: figures, sentences: sentences, series: series,
                                   seriesLabel: "Glucides par jour (g)",
                                   table: TrendTable(headers: ["Jour", "Glucides (g)", "Calories (kcal)", "Protéines (g)"], rows: rows))
    }

    private static func energyWeight(_ inputs: ReviewInputs, _ interval: DateInterval, _ previous: DateInterval,
                                     _ calendar: Calendar) -> PresentationSection? {
        let weights = inputs.weights.filter { $0.date >= interval.start && $0.date < interval.end }.sorted { $0.date < $1.date }
        func active(_ i: DateInterval) -> [DailyVitals] {
            guard inputs.settings.readEnabled else { return [] }
            return inputs.vitals.days.filter { $0.day >= i.start && $0.day < i.end && $0.activeKcal != nil }
        }
        let days = active(interval), before = active(previous)
        guard !weights.isEmpty || !days.isEmpty else { return nil }
        var figures: [PresentationFigure] = [], sentences: [String] = []
        func kg(_ value: Double) -> String { "\(value.fr(1)) kg" }
        if let first = weights.first, let last = weights.last {
            figures.append(PresentationFigure(label: "Dernière pesée", value: kg(last.kg), previous: nil))
            if weights.count > 1 {
                let gap = last.kg - first.kg
                let signed = (gap > 0 ? "+" : gap < 0 ? "−" : "") + abs(gap).fr(1)
                figures.append(PresentationFigure(label: "Écart sur la période", value: "\(signed) kg", previous: nil))
                sentences.append("Poids : \(kg(first.kg)) à la première pesée, \(kg(last.kg)) à la dernière (\(signed) kg, \(weights.count) pesées).")
            } else {
                sentences.append("Poids : une seule pesée sur la période, \(kg(last.kg)).")
            }
        }
        if !days.isEmpty {
            func mean(_ list: [DailyVitals]) -> Double { list.compactMap(\.activeKcal).reduce(0, +) / Double(list.count) }
            let a = mean(days), b = before.isEmpty ? nil : mean(before)
            func kcal(_ value: Double) -> String { "\(value.fr(0)) kcal" }
            figures.append(PresentationFigure(label: "Énergie active par jour (Santé)", value: kcal(a), previous: b.map(kcal)))
            sentences.append(compare("Énergie active : \(kcal(a)) par jour en moyenne", a, b, b.map(kcal)))
        }
        let series = weights.map { PresentationPoint(day: calendar.startOfDay(for: $0.date), value: $0.kg) }
        var rows = weights.map { [dayText($0.date, calendar), $0.kg.fr(1), ""] }
        rows += days.map { [dayText($0.day, calendar), "", ($0.activeKcal ?? 0).fr(0)] }
        return PresentationSection(kind: .energyWeight, figures: figures, sentences: sentences,
                                   series: uniqueDays(series), seriesLabel: "Poids (kg)",
                                   table: TrendTable(headers: ["Jour", "Poids (kg)", "Énergie active (kcal)"], rows: rows))
    }

    private static func heart(_ inputs: ReviewInputs, _ interval: DateInterval, _ previous: DateInterval,
                              _ calendar: Calendar) -> PresentationSection? {
        guard inputs.present.contains(.restingHeartRate) || inputs.present.contains(.nightHeartRate) else { return nil }
        func days(_ i: DateInterval) -> [DailyVitals] { inputs.vitals.days.filter { $0.day >= i.start && $0.day < i.end } }
        func mean(_ list: [DailyVitals], _ key: KeyPath<DailyVitals, Double?>) -> Double? {
            let v = list.compactMap { $0[keyPath: key] }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        let now = days(interval), before = days(previous)
        func bpm(_ value: Double) -> String { "\(value.fr(0)) bpm" }
        var figures: [PresentationFigure] = [], sentences: [String] = []
        if inputs.present.contains(.restingHeartRate), let a = mean(now, \.restingHeartRate) {
            let b = mean(before, \.restingHeartRate)
            figures.append(PresentationFigure(label: "Cœur au repos", value: bpm(a), previous: b.map(bpm)))
            sentences.append(compare("Cœur au repos : \(bpm(a)) en moyenne", a, b, b.map(bpm)))
        }
        if inputs.present.contains(.nightHeartRate), let a = mean(now, \.nightHeartRate) {
            let b = mean(before, \.nightHeartRate)
            figures.append(PresentationFigure(label: "Cœur la nuit", value: bpm(a), previous: b.map(bpm)))
            sentences.append(compare("Cœur la nuit : \(bpm(a)) en moyenne", a, b, b.map(bpm)))
        }
        guard !figures.isEmpty else { return nil }
        let withResting = now.filter { $0.restingHeartRate != nil || $0.nightHeartRate != nil }
        let series = now.compactMap { day in day.restingHeartRate.map { PresentationPoint(day: day.day, value: $0) } }
        let rows = withResting.map { [dayText($0.day, calendar), $0.restingHeartRate?.fr(0) ?? "", $0.nightHeartRate?.fr(0) ?? ""] }
        return PresentationSection(kind: .heart, figures: figures, sentences: sentences, series: series,
                                   seriesLabel: "Cœur au repos (bpm)",
                                   table: TrendTable(headers: ["Jour", "Cœur au repos (bpm)", "Cœur la nuit (bpm)"], rows: rows))
    }

    private static func sleep(_ inputs: ReviewInputs, _ interval: DateInterval, _ previous: DateInterval,
                              _ calendar: Calendar) -> PresentationSection? {
        func minutes(_ i: DateInterval) -> [(day: Date, minutes: Double)] {
            guard inputs.present.contains(.sleep) else { return [] }
            return inputs.vitals.days.filter { $0.day >= i.start && $0.day < i.end }
                .compactMap { day in day.sleep.map { (day.day, $0.asleepMinutes) } }
        }
        func ahi(_ i: DateInterval) -> [(day: Date, ahi: Double)] {
            inputs.myAirNights.compactMap { night in
                guard let value = night.ahi, let day = nightDay(night.startDate, calendar), day >= i.start, day < i.end else { return nil }
                return (day, value)
            }
        }
        let nights = minutes(interval), nightsBefore = minutes(previous)
        let apnea = ahi(interval), apneaBefore = ahi(previous)
        guard !nights.isEmpty || !apnea.isEmpty else { return nil }
        func duration(_ value: Double) -> String {
            let m = Int(value.rounded())
            return "\(m / 60) h \(String(format: "%02d", m % 60))"
        }
        var figures: [PresentationFigure] = [], sentences: [String] = []
        if !nights.isEmpty {
            let a = nights.map(\.minutes).reduce(0, +) / Double(nights.count)
            let b = nightsBefore.isEmpty ? nil : nightsBefore.map(\.minutes).reduce(0, +) / Double(nightsBefore.count)
            figures.append(PresentationFigure(label: "Durée de sommeil", value: duration(a), previous: b.map(duration)))
            figures.append(PresentationFigure(label: "Nuits mesurées", value: "\(nights.count)", previous: nil))
            sentences.append(compare("Sommeil : \(duration(a)) par nuit en moyenne", a, b, b.map(duration)))
        }
        if !apnea.isEmpty {
            let a = apnea.map(\.ahi).reduce(0, +) / Double(apnea.count)
            let b = apneaBefore.isEmpty ? nil : apneaBefore.map(\.ahi).reduce(0, +) / Double(apneaBefore.count)
            figures.append(PresentationFigure(label: "IAH moyen", value: a.fr(1), previous: b.map { $0.fr(1) }))
            sentences.append(compare("IAH : \(a.fr(1)) événements par heure en moyenne", a, b, b.map { $0.fr(1) }))
        }
        let series = nights.map { PresentationPoint(day: $0.day, value: $0.minutes / 60) }
        var rows = nights.map { [dayText($0.day, calendar), ($0.minutes / 60).fr(1), ""] }
        rows += apnea.map { [dayText($0.day, calendar), "", $0.ahi.fr(1)] }
        return PresentationSection(kind: .sleep, figures: figures, sentences: sentences, series: uniqueDays(series),
                                   seriesLabel: "Sommeil par nuit (h)",
                                   table: TrendTable(headers: ["Jour", "Sommeil (h)", "IAH"], rows: rows))
    }

    private static func cholesterol(_ lipids: [LipidResult], _ interval: DateInterval) -> PresentationSection? {
        let inside = lipids.filter { $0.date >= interval.start && $0.date < interval.end }.sorted { $0.date < $1.date }
        guard let last = inside.last else { return nil }
        func gl(_ value: Double?) -> String? { value.map { "\($0.fr(2)) g/L" } }
        let parts: [(String, String?)] = [("Cholestérol total", gl(last.total)), ("LDL", gl(last.resolvedLDL)),
                                          ("HDL", gl(last.hdl)), ("Triglycérides", gl(last.triglycerides))]
        let figures = parts.compactMap { label, value in value.map { PresentationFigure(label: label, value: $0, previous: nil) } }
        let day = last.date.formatted(Date.FormatStyle.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))
        let detail = figures.map { "\($0.label) \($0.value)" }.joined(separator: ", ")
        let sentences = ["Cholestérol : bilan du \(day)" + (detail.isEmpty ? "." : " : \(detail).")]
        let rows = inside.map { r in
            [r.date.formatted(.iso8601.year().month().day()), r.total?.fr(2) ?? "", r.resolvedLDL?.fr(2) ?? "", r.hdl?.fr(2) ?? "", r.triglycerides?.fr(2) ?? ""]
        }
        return PresentationSection(kind: .cholesterol, figures: figures, sentences: sentences, series: [], seriesLabel: "",
                                   table: TrendTable(headers: ["Date", "Total (g/L)", "LDL (g/L)", "HDL (g/L)", "Triglycérides (g/L)"], rows: rows))
    }

    // MARK: Aides

    /// « Glycémie moyenne : 150 mg/dL, plus haut que sur la période précédente (130 mg/dL). »
    private static func compare(_ lead: String, _ current: Double, _ previous: Double?, _ previousText: String?) -> String {
        guard let previous, let previousText else { return lead + "." }
        let word = direction(current, previous)
        if word == "stable" { return "\(lead), stable par rapport à la période précédente (\(previousText))." }
        return "\(lead), \(word) que sur la période précédente (\(previousText))."
    }

    private static func dayText(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Jour du début d'une nuit myAir (`aaaa-mm-jj`).
    private static func nightDay(_ text: String, _ calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Un seul point par jour (le dernier), pour un graphe lisible.
    private static func uniqueDays(_ points: [PresentationPoint]) -> [PresentationPoint] {
        var byDay: [Date: PresentationPoint] = [:]
        for point in points { byDay[point.day] = point }
        return byDay.values.sorted { $0.day < $1.day }
    }
}
