import Charts
import SwiftUI

// Module « Vue superposée » de l'onglet Suivi (demandes des 13 et 16/11/2026) : lire où ça ne va pas, décider, et
// faire corriger l'algorithme.
// - Jour : bilan, bandes alignées de 0 h à 24 h (glycémie, repas, bolus, basale, boucle), une carte par repas.
// - 7, 14, 30 ou 90 jours : tout superposé sur 24 h (profil médian et dispersion), repas superposés par type,
//   problèmes repérés automatiquement, avec une correction proposée que l'utilisateur accepte ou refuse.
// Rien ici ne change un réglage ni une dose : les décisions sont notées pour la suite.

// MARK: - Calculs (fonctions pures, en mg/dL)

enum OverlayRules {
    enum Verdict: String, Codable {
        case low, inRange, high, veryHigh, unknown

        var label: String {
            switch self {
            case .low: "trop bas"
            case .inRange: "dans la cible"
            case .high: "trop haut"
            case .veryHigh: "très haut"
            case .unknown: "sans mesure"
            }
        }

        var color: Color {
            switch self {
            case .low: .purple
            case .inRange: Theme.good
            case .high: Theme.warning
            case .veryHigh: Theme.danger
            case .unknown: .secondary
            }
        }
    }

    struct MealOutcome: Identifiable {
        var meal: Meal
        /// Glycémie juste avant (mg/dL), à +2 h, et la plus basse dans les 3 h.
        var before: Double?
        var after2h: Double?
        var lowest3h: Double?
        var verdict: Verdict
        var id: UUID { meal.id }
    }

    static let low = 70.0, high = 180.0, veryHigh = 250.0

    static func outcome(of meal: Meal, sensor: SensorReadings) -> MealOutcome {
        let before = sensor.nearest(to: meal.date, within: 15 * 60)?.mgdl
        let after = sensor.nearest(to: meal.date.addingTimeInterval(2 * 3600), within: 15 * 60)?.mgdl
        let lowest = sensor.between(meal.date, meal.date.addingTimeInterval(3 * 3600)).map(\.mgdl).min()
        let verdict: Verdict
        if let lowest, lowest < low {
            verdict = .low
        } else if let after {
            verdict = after > veryHigh ? .veryHigh : after > high ? .high : .inRange
        } else {
            verdict = .unknown
        }
        return MealOutcome(meal: meal, before: before, after2h: after, lowest3h: lowest, verdict: verdict)
    }

    struct Summary {
        var mean: Double, deviation: Double
        /// Parts du temps (0 à 1) sous 70, dans la cible, au-dessus de 180.
        var below: Double, inRange: Double, above: Double
        var count: Int
    }

    static func summary(_ values: [Double]) -> Summary? {
        guard !values.isEmpty else { return nil }
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / n
        let below = Double(values.filter { $0 < low }.count) / n
        let above = Double(values.filter { $0 > high }.count) / n
        return Summary(mean: mean, deviation: variance.squareRoot(), below: below, inRange: 1 - below - above, above: above, count: values.count)
    }

    /// Valeur au centile `p` (0 à 1) d'une liste triée.
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard let first = sorted.first else { return .nan }
        guard sorted.count > 1 else { return first }
        let x = p * Double(sorted.count - 1)
        let i = Int(x.rounded(.down))
        return i + 1 < sorted.count ? sorted[i] + (sorted[i + 1] - sorted[i]) * (x - Double(i)) : sorted[i]
    }

    struct ProfileBin: Identifiable {
        /// Heure du milieu de la tranche (0 à 24).
        var hour: Double
        var p10: Double, median: Double, p90: Double
        var id: Double { hour }
    }

    /// Profil sur 24 h par tranches de 30 min : médiane et dispersion (10e au 90e centile).
    static func profile(_ readings: [GlucoseReading], calendar: Calendar = .current) -> [ProfileBin] {
        var bins = [[Double]](repeating: [], count: 48)
        for r in readings {
            let c = calendar.dateComponents([.hour, .minute], from: r.date)
            bins[min(47, ((c.hour ?? 0) * 60 + (c.minute ?? 0)) / 30)].append(r.mgdl)
        }
        return bins.enumerated().compactMap { index, values in
            guard values.count >= 3 else { return nil }
            let sorted = values.sorted()
            return ProfileBin(hour: Double(index) / 2 + 0.25, p10: percentile(sorted, 0.1), median: percentile(sorted, 0.5),
                              p90: percentile(sorted, 0.9))
        }
    }

    struct Problem: Identifiable, Equatable {
        /// Stable d'une période à l'autre : la décision prise reste attachée au problème.
        var id: String
        var title: String
        var detail: String
        var proposal: String
    }

    /// Problèmes repérés sur la période. Seuils : au moins 3 fois, et au moins un cas sur trois.
    static func problems(outcomes: [MealOutcome], readings: [GlucoseReading], calendar: Calendar = .current) -> [Problem] {
        var out: [Problem] = []
        func frequent(_ count: Int, of total: Int) -> Bool { count >= 3 && count * 3 >= total }
        for moment in MealMoment.allCases {
            let mine = outcomes.filter { $0.meal.resolvedMoment == moment && $0.verdict != .unknown }
            guard !mine.isEmpty else { continue }
            let name = moment.label.lowercased()
            let veryHigh = mine.filter { $0.verdict == .veryHigh }.count
            let highs = mine.filter { $0.verdict == .high || $0.verdict == .veryHigh }.count
            let lows = mine.filter { $0.verdict == .low }.count
            if frequent(veryHigh, of: mine.count) {
                out.append(Problem(id: "tres-haut-\(moment.rawValue)", title: "\(veryHigh) \(name) sur \(mine.count) au-dessus de 250 à +2 h",
                                   detail: "La dose de ce repas ne couvre pas les glucides, ou elle arrive trop tard.",
                                   proposal: "Renforcer le ratio de ce repas (moins de grammes par unité) ou avancer le bolus avant de manger. À valider avec le diabétologue."))
            } else if frequent(highs, of: mine.count) {
                out.append(Problem(id: "haut-\(moment.rawValue)", title: "\(highs) \(name) sur \(mine.count) au-dessus de 180 à +2 h",
                                   detail: "Le repas est un peu sous-dosé, ou le bolus arrive tard.",
                                   proposal: "Renforcer légèrement le ratio de ce repas, ou avancer le bolus de 10 à 15 min. À valider avec le diabétologue."))
            }
            if frequent(lows, of: mine.count) {
                out.append(Problem(id: "bas-\(moment.rawValue)", title: "\(lows) \(name) sur \(mine.count) suivis d'une glycémie sous 70 dans les 3 h",
                                   detail: "Trop d'insuline pour ce repas, ou une correction ajoutée par-dessus.",
                                   proposal: "Alléger le ratio de ce repas (plus de grammes par unité) et vérifier que l'algorithme ne corrige pas en plus. À valider avec le diabétologue."))
            }
        }
        // Nuits (0 h à 6 h) et matins (6 h à 9 h), jour par jour.
        var nightLow: [Date: Double] = [:], morning: [Date: [Double]] = [:], days = Set<Date>()
        for r in readings {
            let day = calendar.startOfDay(for: r.date)
            days.insert(day)
            let hour = calendar.component(.hour, from: r.date)
            if hour < 6 { nightLow[day] = min(nightLow[day] ?? .infinity, r.mgdl) }
            if (6..<9).contains(hour) { morning[day, default: []].append(r.mgdl) }
        }
        let lowNights = nightLow.values.filter { $0 < low }.count
        if frequent(lowNights, of: nightLow.count) {
            out.append(Problem(id: "nuit-basse", title: "\(lowNights) nuits sur \(nightLow.count) sous 70 entre 0 h et 6 h",
                               detail: "Trop d'insuline la nuit : basale de nuit, ou correction du soir encore active.",
                               proposal: "Baisser la basale de nuit, ou arrêter les corrections plus tôt le soir. À valider avec le diabétologue."))
        }
        let highMornings = morning.values.filter { $0.reduce(0, +) / Double($0.count) > high }.count
        if frequent(highMornings, of: morning.count) {
            out.append(Problem(id: "matin-haut", title: "\(highMornings) matins sur \(morning.count) au-dessus de 180 entre 6 h et 9 h",
                               detail: "La glycémie monte en fin de nuit (phénomène de l'aube) ou la basale de fin de nuit est trop faible.",
                               proposal: "Relever la basale de fin de nuit (4 h à 8 h). À valider avec le diabétologue."))
        }
        return out
    }
}

/// Décisions prises par l'utilisateur sur les problèmes repérés (acceptée ou refusée), gardées avec leur date.
struct ReviewDecision: Codable, Equatable {
    var accepted: Bool
    var date: Date
    var title: String
    var proposal: String
}

enum ReviewDecisionStore {
    private static let key = "suivi.vue-superposee.decisions"

    static func load() -> [String: ReviewDecision] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: ReviewDecision].self, from: $0) } ?? [:]
    }

    static func save(_ decisions: [String: ReviewDecision]) {
        if let data = try? JSONEncoder().encode(decisions) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Écran

struct OverlayReviewSections: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    enum Period: Int, CaseIterable, Identifiable {
        case day = 1, week = 7, twoWeeks = 14, month = 30, quarter = 90
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .day: "Jour"
            case .week: "7 j"
            case .twoWeeks: "14 j"
            case .month: "30 j"
            case .quarter: "90 j"
            }
        }
    }

    @State private var period = Period.day
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var deliveries: [InsulinDelivery] = []
    @State private var pilots: [PilotPeriod] = []
    @State private var moment = MealMoment.suggested(for: .now)
    @State private var decisions = ReviewDecisionStore.load()

    private var unit: GlucoseUnit { store.settings.glucoseUnit }
    private func shown(_ mgdl: Double) -> String { (mgdl * unit.fromMgdl).fr(unit.fractionDigits) }

    var body: some View {
        Section {
            Picker("Période", selection: $period) {
                ForEach(Period.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if period == .day {
                dayContent
            } else {
                rangeContent
            }
        } header: {
            TrendExportHeader(rubric: .overlay) { exportContent } title: { Text("Vue superposée") }
        } footer: {
            Text(period == .day
                 ? "Toutes les bandes sont alignées sur la même heure, de 0 h à 24 h."
                 : "Toutes les journées de la période superposées sur 24 h, pour voir ce qui se répète.")
        }
    }

    // MARK: Export (module « Export et présentation du Suivi »)

    /// Ce que la carte affiche pour la période choisie, et les mesures du capteur correspondantes.
    private var exportContent: TrendExportContent {
        let start = period == .day ? day : Calendar.current.startOfDay(for: .now).addingTimeInterval(-Double(period.rawValue - 1) * 86400)
        let end = period == .day ? day.addingTimeInterval(86400) : Date.now
        let readings = SensorReadings(store.glucoseReadings).between(start, end)
        return TrendExportContent(
            periodLabel: period == .day ? day.formatted(date: .complete, time: .omitted) : "\(period.label), jusqu'à aujourd'hui",
            days: period.rawValue,
            chart: AnyView(VStack(alignment: .leading, spacing: 10) {
                if period == .day { dayContent } else { rangeContent }
            }),
            table: TrendTable(headers: ["Date et heure", "Glycémie (\(unit.label))"],
                              rows: readings.map { [TrendCSV.stamp($0.date), shown($0.mgdl)] }))
    }

    // MARK: Jour

    private func hour(_ date: Date) -> Double { date.timeIntervalSince(day) / 3600 }

    @ViewBuilder private var dayContent: some View {
        let end = day.addingTimeInterval(86400)
        let sensor = SensorReadings(store.glucoseReadings)
        // Un point toutes les 5 min environ : assez pour la courbe, léger à tracer.
        let readings = thinned(Array(sensor.between(day, end)), every: 270)
        let meals = store.meals.filter { $0.date >= day && $0.date < end }.sorted { $0.date < $1.date }
        HStack {
            Button { day = day.addingTimeInterval(-86400) } label: { Image(systemName: "chevron.left") }
            Spacer()
            Text(day.formatted(date: .complete, time: .omitted)).font(.headline)
            Spacer()
            Button { day = day.addingTimeInterval(86400) } label: { Image(systemName: "chevron.right") }
                .disabled(end > .now)
        }
        .buttonStyle(.borderless)
        if let summary = OverlayRules.summary(readings.map(\.mgdl)) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Moyenne \(shown(summary.mean)) \(unit.label) · écart ± \(shown(summary.deviation))")
                    .font(.subheadline.weight(.semibold))
                Text("Sous 70 : \(Int((summary.below * 100).rounded())) % · dans la cible : \(Int((summary.inRange * 100).rounded())) % · au-dessus de 180 : \(Int((summary.above * 100).rounded())) %")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Glucides \(meals.reduce(0) { $0 + $1.carbs }.fr(0)) g · protéines \(meals.reduce(0) { $0 + $1.protein }.fr(0)) g")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text("Pas de mesure du capteur ce jour-là.").font(.subheadline).foregroundStyle(.secondary)
        }
        band("Glycémie") { glucoseBand(readings) }
        band("Repas : glucides (G) et protéines (P), en g") { mealBand(meals) }
        band("Bolus (U) : repas, correction, automatique") { bolusBand(meals) }
        band("Basale (U/h) : délivrée, et programme en pointillés") { basalBand }
        band("Boucle : qui pilotait") { loopBand }
        ForEach(meals.map { OverlayRules.outcome(of: $0, sensor: sensor) }) { outcome in
            mealCard(outcome)
        }
        Color.clear.frame(height: 0)
            .task(id: day) {
                deliveries = await loop?.insulinDeliveries(start: day, end: min(end, .now)) ?? []
                // Journal d'avant le renommage de l'algorithme : « sur mesure » s'affiche « Gluciprote ».
                pilots = (loop?.pilotHistory(start: day, end: min(end, .now)) ?? []).map {
                    PilotPeriod(start: $0.start, end: $0.end, label: $0.label.replacingOccurrences(of: "sur mesure", with: "Gluciprote"))
                }
            }
    }

    private func thinned(_ readings: [GlucoseReading], every seconds: TimeInterval) -> [GlucoseReading] {
        var out: [GlucoseReading] = []
        for r in readings where out.last.map({ r.date.timeIntervalSince($0.date) >= seconds }) ?? true { out.append(r) }
        return out
    }

    private func band<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
                .chartXScale(domain: 0...24)
                .chartXAxis {
                    AxisMarks(values: Array(stride(from: 0.0, through: 24, by: 3))) { value in
                        AxisGridLine()
                        AxisValueLabel { if let h = value.as(Double.self) { Text("\(Int(h)) h").font(.caption2) } }
                    }
                }
        }
        .listRowSeparator(.hidden)
    }

    private func glucoseBand(_ readings: [GlucoseReading]) -> some View {
        Chart {
            RectangleMark(yStart: .value("Bas", store.settings.rangeLow), yEnd: .value("Haut", store.settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.12))
            ForEach(readings, id: \.date) { r in
                LineMark(x: .value("Heure", hour(r.date)), y: .value("Glycémie", r.value(in: unit)))
                    .foregroundStyle(Theme.neutral)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(readings.filter { $0.mgdl < OverlayRules.low || $0.mgdl > OverlayRules.high }, id: \.date) { r in
                PointMark(x: .value("Heure", hour(r.date)), y: .value("Glycémie", r.value(in: unit)))
                    .foregroundStyle(r.mgdl < OverlayRules.low ? Color.purple : r.mgdl > OverlayRules.veryHigh ? Theme.danger : Theme.warning)
                    .symbolSize(10)
            }
        }
        .frame(height: 150)
    }

    private func mealBand(_ meals: [Meal]) -> some View {
        Chart {
            ForEach(meals) { meal in
                PointMark(x: .value("Heure", hour(meal.date)), y: .value("Repas", 0))
                    .foregroundStyle(Theme.carbs)
                    .symbolSize(40)
                    .annotation(position: .top, spacing: 2) {
                        VStack(spacing: 0) {
                            Text(meal.resolvedMoment.emoji).font(.caption2)
                            Text("\(meal.carbs.fr(0))G \(meal.protein.fr(0))P").font(.system(size: 9, weight: .semibold))
                        }
                    }
            }
        }
        .chartYScale(domain: -1...3)
        .chartYAxis(.hidden)
        .frame(height: 62)
    }

    private enum BolusKind: String {
        case meal = "repas", correction = "correction", automatic = "automatique"
        var color: Color {
            switch self {
            case .meal: Theme.accent
            case .correction: Theme.warning
            case .automatic: .purple
            }
        }
    }

    /// Bolus du jour : ceux de Loop quand ils sont lisibles, sinon ceux notés avec les repas.
    private func boluses(_ meals: [Meal]) -> [(date: Date, units: Double, kind: BolusKind)] {
        let fromLoop = deliveries.filter { $0.kind == .bolus && $0.units > 0 }
        guard !fromLoop.isEmpty else {
            return meals.filter { $0.bolus > 0 }.map { ($0.date, $0.bolus, BolusKind.meal) }
        }
        return fromLoop.map { dose in
            let nearMeal = meals.contains { abs($0.date.timeIntervalSince(dose.start)) < 20 * 60 && $0.carbs > 0 }
            return (dose.start, dose.units, dose.automatic ? .automatic : nearMeal ? .meal : .correction)
        }
    }

    private func bolusBand(_ meals: [Meal]) -> some View {
        let doses = boluses(meals)
        return Chart {
            ForEach(Array(doses.enumerated()), id: \.offset) { _, dose in
                BarMark(x: .value("Heure", hour(dose.date)), y: .value("Unités", dose.units), width: .fixed(4))
                    .foregroundStyle(dose.kind.color)
                    .annotation(position: .top, spacing: 1) {
                        if dose.kind != .automatic {
                            Text(dose.units.fr(1)).font(.system(size: 9, weight: .semibold))
                        }
                    }
            }
        }
        .frame(height: 74)
    }

    private var basalBand: some View {
        let delivered = deliveries.filter { $0.kind == .basal }.sorted { $0.start < $1.start }
        let program = store.settings.basalProfile.sorted { $0.startMinutes < $1.startMinutes }
        return Chart {
            ForEach(Array(program.enumerated()), id: \.offset) { index, segment in
                let next = index + 1 < program.count ? Double(program[index + 1].startMinutes) / 60 : 24
                LineMark(x: .value("Heure", Double(segment.startMinutes) / 60), y: .value("U/h", segment.unitsPerHour), series: .value("Série", "Programme"))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                LineMark(x: .value("Heure", next), y: .value("U/h", segment.unitsPerHour), series: .value("Série", "Programme"))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(delivered) { dose in
                RectangleMark(xStart: .value("Début", max(0, hour(dose.start))), xEnd: .value("Fin", min(24, hour(dose.end))),
                              yStart: .value("Zéro", 0), yEnd: .value("U/h", dose.unitsPerHour))
                    .foregroundStyle(dose.unitsPerHour <= 0 ? Theme.danger.opacity(0.5) : Theme.accent.opacity(0.45))
                if dose.unitsPerHour <= 0 {
                    // Coupure : marquée en rouge sur toute sa durée.
                    RuleMark(xStart: .value("Début", max(0, hour(dose.start))), xEnd: .value("Fin", min(24, hour(dose.end))), y: .value("U/h", 0))
                        .foregroundStyle(Theme.danger)
                        .lineStyle(StrokeStyle(lineWidth: 3))
                }
            }
        }
        .frame(height: 74)
        .overlay {
            if delivered.isEmpty && program.isEmpty {
                Text("Basale non lue ce jour-là").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func pilotColor(_ label: String) -> Color {
        if label == "PDM" { return .gray }
        if label.contains("Trio") { return Theme.warning }
        if label.contains("Gluciprote") { return Theme.accent }
        if label.contains("Loop") { return Theme.protein }
        return .secondary
    }

    private var loopBand: some View {
        VStack(alignment: .leading, spacing: 2) {
            Chart {
                ForEach(Array(pilots.enumerated()), id: \.offset) { _, p in
                    RectangleMark(xStart: .value("Début", max(0, hour(p.start))), xEnd: .value("Fin", min(24, hour(p.end))),
                                  yStart: .value("Bas", 0), yEnd: .value("Haut", 1))
                        .foregroundStyle(pilotColor(p.label).opacity(0.7))
                }
            }
            .chartYAxis(.hidden)
            .frame(height: 34)
            let labels = Array(Set(pilots.map(\.label))).sorted()
            if labels.isEmpty {
                Text("Pas encore noté pour ce jour (le journal commence avec cette version).").font(.caption2).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(labels, id: \.self) { label in
                        HStack(spacing: 3) {
                            Circle().fill(pilotColor(label)).frame(width: 7, height: 7)
                            Text(label)
                        }
                    }
                }
                .font(.caption2)
            }
        }
    }

    private func mealCard(_ outcome: OverlayRules.MealOutcome) -> some View {
        DisclosureGroup {
            ForEach(Array(outcome.meal.items.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item.foodName).font(.caption)
                    Spacer()
                    Text("\(item.carbs.fr(0)) g G · \(item.protein.fr(0)) g P").font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("\(outcome.meal.resolvedMoment.emoji) \(outcome.meal.resolvedMoment.label) · \(outcome.meal.date.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Pill(text: outcome.verdict.label, foreground: outcome.verdict.color, background: outcome.verdict.color.opacity(0.15))
                }
                Text("\(outcome.meal.carbs.fr(0)) g glucides · \(outcome.meal.protein.fr(0)) g protéines · dose \(outcome.meal.bolus.fr(1)) U")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Avant : \(outcome.before.map(shown) ?? "—") · à +2 h : \(outcome.after2h.map(shown) ?? "—") · plus bas sur 3 h : \(outcome.lowest3h.map(shown) ?? "—") \(unit.label)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Plusieurs jours

    @ViewBuilder private var rangeContent: some View {
        let end = Date.now
        let start = Calendar.current.startOfDay(for: end).addingTimeInterval(-Double(period.rawValue - 1) * 86400)
        let sensor = SensorReadings(store.glucoseReadings)
        let readings = thinned(Array(sensor.between(start, end)), every: 270)
        let outcomes = store.meals.filter { $0.date >= start && $0.date <= end && $0.carbs > 0 }
            .map { OverlayRules.outcome(of: $0, sensor: sensor) }
        if readings.isEmpty {
            Text("Pas de mesure du capteur sur cette période.").font(.subheadline).foregroundStyle(.secondary)
        } else {
            if let summary = OverlayRules.summary(readings.map(\.mgdl)) {
                Text("Moyenne \(shown(summary.mean)) \(unit.label) · sous 70 : \(Int((summary.below * 100).rounded())) % · dans la cible : \(Int((summary.inRange * 100).rounded())) % · au-dessus de 180 : \(Int((summary.above * 100).rounded())) %")
                    .font(.caption).foregroundStyle(.secondary)
            }
            band("Profil sur 24 h : médiane, et 8 journées sur 10 dans la zone claire") { profileChart(OverlayRules.profile(readings)) }
            mealOverlay(outcomes, sensor: sensor)
            problemList(OverlayRules.problems(outcomes: outcomes, readings: readings))
        }
    }

    private func profileChart(_ bins: [OverlayRules.ProfileBin]) -> some View {
        let f = unit.fromMgdl
        return Chart {
            RectangleMark(yStart: .value("Bas", store.settings.rangeLow), yEnd: .value("Haut", store.settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.12))
            ForEach(bins) { bin in
                AreaMark(x: .value("Heure", bin.hour), yStart: .value("10 %", bin.p10 * f), yEnd: .value("90 %", bin.p90 * f))
                    .foregroundStyle(Theme.accent.opacity(0.2))
                LineMark(x: .value("Heure", bin.hour), y: .value("Médiane", bin.median * f))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .frame(height: 170)
    }

    @ViewBuilder private func mealOverlay(_ outcomes: [OverlayRules.MealOutcome], sensor: SensorReadings) -> some View {
        let f = unit.fromMgdl
        Picker("Repas", selection: $moment) {
            ForEach(MealMoment.allCases) { Text($0.label).tag($0) }
        }
        let mine = outcomes.filter { $0.meal.resolvedMoment == moment }.suffix(60)
        if mine.isEmpty {
            Text("Aucun \(moment.label.lowercased()) avec des glucides sur la période.").font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(mine.count) \(moment.label.lowercased()) superposés, de l'heure du repas à 4 h après").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Chart {
                    RectangleMark(yStart: .value("Bas", store.settings.rangeLow), yEnd: .value("Haut", store.settings.rangeHigh))
                        .foregroundStyle(Theme.good.opacity(0.12))
                    ForEach(Array(mine)) { outcome in
                        // Un point toutes les 10 min.
                        ForEach(Array(stride(from: 0, through: 240, by: 10)), id: \.self) { minute in
                            if let r = sensor.nearest(to: outcome.meal.date.addingTimeInterval(Double(minute) * 60), within: 300) {
                                LineMark(x: .value("Heures après", Double(minute) / 60), y: .value("Glycémie", r.mgdl * f),
                                         series: .value("Repas", outcome.id.uuidString))
                                    .foregroundStyle(outcome.verdict.color.opacity(0.75))
                                    .lineStyle(StrokeStyle(lineWidth: 1.2))
                            }
                        }
                    }
                }
                .chartXScale(domain: 0...4)
                .frame(height: 180)
                HStack(spacing: 10) {
                    ForEach([OverlayRules.Verdict.inRange, .high, .veryHigh, .low], id: \.self) { verdict in
                        HStack(spacing: 3) {
                            Circle().fill(verdict.color).frame(width: 7, height: 7)
                            Text("\(verdict.label) (\(mine.filter { $0.verdict == verdict }.count))")
                        }
                    }
                }
                .font(.caption2)
            }
            .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder private func problemList(_ problems: [OverlayRules.Problem]) -> some View {
        if problems.isEmpty {
            Label("Aucun problème répété repéré sur cette période.", systemImage: "checkmark.circle")
                .font(.subheadline).foregroundStyle(Theme.good)
        }
        ForEach(problems) { problem in
            VStack(alignment: .leading, spacing: 6) {
                Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
                Text(problem.detail).font(.caption).foregroundStyle(.secondary)
                Text("Correction proposée : \(problem.proposal)").font(.caption)
                if let decision = decisions[problem.id] {
                    HStack {
                        Text((decision.accepted ? "Acceptée" : "Refusée") + " le \(decision.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(decision.accepted ? Theme.good : Color.secondary)
                        Spacer()
                        Button("Revoir") {
                            decisions[problem.id] = nil
                            ReviewDecisionStore.save(decisions)
                        }
                        .font(.caption)
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Accepter") { decide(problem, accepted: true) }
                            .buttonStyle(SoftButtonStyle(filled: true))
                        Button("Refuser") { decide(problem, accepted: false) }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
            .buttonStyle(.borderless)
            .padding(.vertical, 4)
        }
        if !problems.isEmpty {
            Text("Accepter ne change aucun réglage : la décision est notée, pour en parler au diabétologue et pour corriger l'algorithme. Les sécurités ne sont jamais modifiées.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func decide(_ problem: OverlayRules.Problem, accepted: Bool) {
        decisions[problem.id] = ReviewDecision(accepted: accepted, date: .now, title: problem.title, proposal: problem.proposal)
        ReviewDecisionStore.save(decisions)
    }
}
