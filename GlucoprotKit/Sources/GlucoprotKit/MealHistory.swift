import Charts
import SwiftUI

/// Glycémie d'un repas, pour la lire à côté des glucides et du bolus (Journée, archive, export).
/// Fonctions pures : la glycémie saisie au repas d'abord, sinon la mesure la plus proche (capteur ou doigt).
enum MealGlucose {
    /// Une mesure compte pour le repas à 15 min près.
    static let tolerance: TimeInterval = 15 * 60
    /// La glycémie « après » est lue 2 h après le repas.
    static let afterDelay: TimeInterval = 2 * 3600

    /// Glycémie au moment du repas, dans l'unité affichée ; nil si rien n'a été mesuré autour.
    static func before(_ meal: Meal, readings: [GlucoseReading], unit: GlucoseUnit) -> Double? {
        meal.glucose ?? nearest(to: meal.date, in: readings)?.value(in: unit)
    }

    /// Glycémie 2 h après le repas, dans l'unité affichée ; nil tant que les 2 h ne sont pas passées.
    static func after(_ meal: Meal, readings: [GlucoseReading], unit: GlucoseUnit, now: Date = .now) -> Double? {
        let date = meal.date.addingTimeInterval(afterDelay)
        guard date <= now else { return nil }
        return nearest(to: date, in: readings)?.value(in: unit)
    }

    /// Mesures utiles aux repas d'un jour (de minuit à 2 h 15 après la fin du jour) : évite de reparcourir des mois
    /// de capteur pour chaque ligne.
    static func readings(around day: Date, in readings: [GlucoseReading]) -> [GlucoseReading] {
        let start = Calendar.current.startOfDay(for: day).addingTimeInterval(-tolerance)
        let end = start.addingTimeInterval(24 * 3600 + afterDelay + 2 * tolerance)
        return readings.filter { $0.date >= start && $0.date <= end }
    }

    private static func nearest(to date: Date, in readings: [GlucoseReading]) -> GlucoseReading? {
        readings
            .filter { abs($0.date.timeIntervalSince(date)) <= tolerance }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// Glycémie, glucides et bolus d'un repas sur une seule ligne, puis la glycémie 2 h après.
struct MealCorrelationLine: View {
    let meal: Meal
    /// Mesures autour du jour du repas (`MealGlucose.readings(around:in:)`).
    let readings: [GlucoseReading]
    let settings: Settings

    var body: some View {
        let before = MealGlucose.before(meal, readings: readings, unit: settings.glucoseUnit)
        let after = MealGlucose.after(meal, readings: readings, unit: settings.glucoseUnit)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let before {
                    Pill(text: settings.formatGlucose(before),
                         foreground: color(before), background: soft(before))
                } else {
                    Pill(text: "Glycémie non mesurée", foreground: Theme.muted, background: Theme.neutralSoft)
                }
                if !meal.items.isEmpty {
                    Pill(text: "\(meal.carbs.fr()) g gluc.", foreground: Theme.carbs, background: Theme.carbsSoft)
                }
                Pill(text: "\(meal.bolus.fr(settings.bolusDigits)) U",
                     foreground: Theme.accent, background: Theme.accentSoft)
            }
            if let after {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.turn.down.right")
                    Text("2 h après : \(settings.formatGlucose(after))")
                        .bold()
                    if let before {
                        let change = after - before
                        Text("(\(change >= 0 ? "+" : "−")\(abs(change).fr(settings.glucoseUnit.fractionDigits)))")
                    }
                }
                .font(.caption)
                .foregroundStyle(color(after))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Vert dans la plage cible, rouge en dessous, orange au-dessus.
    private func color(_ value: Double) -> Color {
        if value < settings.rangeLow { return Theme.danger }
        return value > settings.rangeHigh ? Theme.warning : Theme.good
    }

    private func soft(_ value: Double) -> Color {
        color(value).opacity(0.15)
    }
}

/// Export de l'historique des repas en tableau (CSV), pour une nutritionniste ou une diététicienne :
/// une ligne par repas, avec la glycémie avant et 2 h après, les glucides et le bolus.
enum MealHistoryExport {
    /// Point-virgule et virgule décimale : s'ouvre tel quel dans Excel et Numbers en français.
    static func csv(meals: [Meal], readings: [GlucoseReading], settings: Settings, now: Date = .now) -> String {
        let unit = settings.glucoseUnit
        let sorted = readings.sorted { $0.date < $1.date }
        var lines = [[
            "Date", "Heure", "Moment", "Glycémie avant (\(unit.label))", "Glucides (g)", "Bolus (U)",
            "Glycémie 2 h après (\(unit.label))", "Protéines (g)", "Calories (kcal)", "Aliments",
        ].joined(separator: ";")]
        var day: Date?
        var dayReadings: [GlucoseReading] = []
        for meal in meals.sorted(by: { $0.date < $1.date }) {
            let mealDay = Calendar.current.startOfDay(for: meal.date)
            if mealDay != day {
                day = mealDay
                dayReadings = MealGlucose.readings(around: mealDay, in: sorted)
            }
            let before = MealGlucose.before(meal, readings: dayReadings, unit: unit)
            let after = MealGlucose.after(meal, readings: dayReadings, unit: unit, now: now)
            let foods = meal.items.isEmpty
                ? "Bolus de correction"
                : meal.items.map { "\($0.foodName) (\($0.quantityText))" }.joined(separator: ", ")
            lines.append([
                meal.date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year()),
                meal.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)),
                meal.resolvedMoment.title,
                before.map { $0.fr(unit.fractionDigits) } ?? "",
                meal.carbs.fr(),
                meal.bolus.fr(settings.bolusDigits),
                after.map { $0.fr(unit.fractionDigits) } ?? "",
                meal.protein.fr(),
                meal.kcal.fr(0),
                field(foods),
            ].joined(separator: ";"))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Texte libre : entre guillemets, pour qu'un point-virgule dans un nom d'aliment ne décale pas les colonnes.
    /// Un texte qui commence par « = », « + », « - » ou « @ » serait lu comme une formule par un tableur :
    /// une apostrophe devant le garde en simple texte.
    static func field(_ text: String) -> String {
        let risky: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]
        let safe = text.first.map(risky.contains) == true ? "'" + text : text
        return "\"\(safe.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    /// Écrit le fichier dans le dossier temporaire ; nil si l'écriture échoue.
    static func write(_ csv: String, name: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).csv")
        // BOM UTF-8 : sans lui, Excel lit les accents de travers.
        guard let data = ("\u{FEFF}" + csv).data(using: .utf8) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// Période glissante de l'historique : une durée (7 jours, 30 jours, 3 mois) et un dernier jour au choix.
/// « 7 jours jusqu'à aujourd'hui », « 7 jours jusqu'au même jour de la semaine dernière », etc.
enum MealPeriod: String, CaseIterable, Identifiable {
    case week, month, quarter

    var id: String { rawValue }

    /// Nombre de jours de la période, dernier jour compris. « 3 mois » compte 90 jours, pour reculer à pas égaux.
    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 90
        }
    }

    var title: String {
        switch self {
        case .week: "7 jours"
        case .month: "30 jours"
        case .quarter: "3 mois"
        }
    }

    /// Du début du premier jour à la fin du dernier jour (`end`, n'importe quelle heure de ce jour).
    func interval(endingOn end: Date, calendar: Calendar = .current) -> DateInterval {
        let lastDay = calendar.startOfDay(for: end)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: lastDay) ?? lastDay
        let stop = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        return DateInterval(start: start, end: stop)
    }

    /// Dernier jour de la période d'avant (`periods` = -1) ou d'après (+1) : même jour de la semaine pour 7 jours.
    /// Jamais après aujourd'hui.
    func shifted(_ end: Date, by periods: Int, now: Date = .now, calendar: Calendar = .current) -> Date {
        let moved = calendar.date(byAdding: .day, value: periods * days, to: calendar.startOfDay(for: end)) ?? end
        return min(moved, calendar.startOfDay(for: now))
    }
}

/// Un repas (ou un jour entier) de l'état des lieux : glycémie avant, 2 h après, glucides, bolus.
struct MealPoint: Identifiable, Equatable {
    let date: Date
    var before: Double?
    var after: Double?
    var carbs: Double
    var bolus: Double

    var id: Date { date }
}

/// État des lieux d'une période : chiffres et points du schéma. Fonctions pures.
struct MealPeriodSummary: Equatable {
    var mealCount = 0
    /// Jours de la période où au moins un repas ou un bolus est noté.
    var dayCount = 0
    var averageBefore: Double?
    var averageAfter: Double?
    /// Hausse moyenne entre le repas et 2 h après, sur les repas qui ont les deux mesures.
    var averageRise: Double?
    /// Moyennes par jour noté (pas par jour de la période : un jour sans saisie ne compte pas pour zéro).
    var carbsPerDay = 0.0
    var bolusPerDay = 0.0
    /// Part des glycémies avant repas dans la plage cible ; nil si aucune n'est mesurée.
    var inRangeShare: Double?

    /// Un point par repas de la période, du plus ancien au plus récent.
    static func points(meals: [Meal], readings: [GlucoseReading], unit: GlucoseUnit, interval: DateInterval,
                       now: Date = .now, calendar: Calendar = .current) -> [MealPoint] {
        let sorted = readings.sorted { $0.date < $1.date }
        var day: Date?
        var dayReadings: [GlucoseReading] = []
        return meals.filter { $0.date >= interval.start && $0.date < interval.end }.sorted { $0.date < $1.date }.map { meal in
            let mealDay = calendar.startOfDay(for: meal.date)
            if mealDay != day {
                day = mealDay
                dayReadings = MealGlucose.readings(around: mealDay, in: sorted)
            }
            return MealPoint(date: meal.date,
                             before: MealGlucose.before(meal, readings: dayReadings, unit: unit),
                             after: MealGlucose.after(meal, readings: dayReadings, unit: unit, now: now),
                             carbs: meal.carbs, bolus: meal.bolus)
        }
    }

    /// Un point par jour (à midi) : glycémies moyennes, glucides et bolus additionnés. Pour 30 jours et 3 mois.
    static func daily(_ points: [MealPoint], calendar: Calendar = .current) -> [MealPoint] {
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        let groups: [Date: [MealPoint]] = Dictionary(grouping: points) { calendar.startOfDay(for: $0.date) }
        var days: [MealPoint] = []
        for (day, items) in groups {
            let carbs: Double = items.reduce(0) { $0 + $1.carbs }
            let bolus: Double = items.reduce(0) { $0 + $1.bolus }
            days.append(MealPoint(date: day.addingTimeInterval(12 * 3600),
                                  before: mean(items.compactMap(\.before)), after: mean(items.compactMap(\.after)),
                                  carbs: carbs, bolus: bolus))
        }
        return days.sorted { $0.date < $1.date }
    }

    init(points: [MealPoint], rangeLow: Double, rangeHigh: Double, calendar: Calendar = .current) {
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        mealCount = points.count
        dayCount = Set(points.map { calendar.startOfDay(for: $0.date) }).count
        let before = points.compactMap(\.before)
        averageBefore = mean(before)
        averageAfter = mean(points.compactMap(\.after))
        averageRise = mean(points.compactMap { point in
            guard let before = point.before, let after = point.after else { return nil }
            return after - before
        })
        if dayCount > 0 {
            carbsPerDay = points.reduce(0) { $0 + $1.carbs } / Double(dayCount)
            bolusPerDay = points.reduce(0) { $0 + $1.bolus } / Double(dayCount)
        }
        if !before.isEmpty {
            inRangeShare = Double(before.filter { $0 >= rangeLow && $0 <= rangeHigh }.count) / Double(before.count)
        }
    }
}

/// Schéma de la période : glycémie, glucides et bolus l'un sous l'autre, sur le même axe des dates, pour lire
/// d'un coup d'œil ce qui s'est passé à chaque repas.
struct MealCorrelationChart: View {
    /// Un point par repas (7 jours) ou par jour (30 jours, 3 mois).
    let points: [MealPoint]
    let interval: DateInterval
    let perDay: Bool
    let settings: Settings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Text("Glycémie (\(settings.glucoseUnit.label))").font(.caption.bold())
                    legend("au repas", color: Theme.accent, symbol: "circle.fill")
                    legend("2 h après", color: Theme.warning, symbol: "diamond.fill")
                }
                Chart {
                    RectangleMark(xStart: .value("Début", interval.start), xEnd: .value("Fin", interval.end),
                                  yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                        .foregroundStyle(Theme.good.opacity(0.12))
                    ForEach(points) { point in
                        if let before = point.before {
                            LineMark(x: .value("Date", point.date), y: .value("Glycémie", before), series: .value("Série", "repas"))
                                .foregroundStyle(Theme.accent.opacity(0.5))
                            PointMark(x: .value("Date", point.date), y: .value("Glycémie", before))
                                .foregroundStyle(Theme.accent)
                                .symbolSize(30)
                        }
                        if let after = point.after {
                            PointMark(x: .value("Date", point.date), y: .value("Glycémie", after))
                                .foregroundStyle(Theme.warning)
                                .symbol(.diamond)
                                .symbolSize(30)
                        }
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .frame(height: 150)
            }
            bars(title: "Glucides (g)", color: Theme.carbs, value: \.carbs)
            bars(title: "Bolus (U)", color: Theme.accent, value: \.bolus)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Schéma de la période : glycémie au repas et 2 h après, glucides et bolus.")
    }

    private func bars(title: String, color: Color, value: KeyPath<MealPoint, Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold())
            Chart(points) { point in
                BarMark(x: .value("Date", point.date), y: .value(title, point[keyPath: value]), width: .fixed(perDay ? 3 : 5))
                    .foregroundStyle(color)
            }
            .chartXScale(domain: interval.start...interval.end)
            .frame(height: 80)
        }
    }

    private func legend(_ text: String, color: Color, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 7)).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Menu ☰ › Historique des repas : état des lieux d'une période glissante (7 jours, 30 jours, 3 mois, dernier jour
/// au choix), schéma glycémie / glucides / bolus, jours de la période, et export pour la nutritionniste.
struct MealHistoryView: View {
    @Environment(Store.self) private var store
    @State private var period = MealPeriod.week
    /// Dernier jour de la période affichée.
    @State private var end = Calendar.current.startOfDay(for: .now)
    @State private var periodFile: URL?
    @State private var allFile: URL?

    private var interval: DateInterval { period.interval(endingOn: end) }

    private var periodMeals: [Meal] {
        store.meals.filter { $0.date >= interval.start && $0.date < interval.end }
    }

    /// Jours de la période où quelque chose est noté, du plus récent au plus ancien.
    private var days: [Date] {
        Set(periodMeals.map { Calendar.current.startOfDay(for: $0.date) }).sorted(by: >)
    }

    private var rangeLabel: String {
        let last = interval.end.addingTimeInterval(-1)
        return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    var body: some View {
        let settings = store.settings
        let today = Calendar.current.startOfDay(for: .now)
        let points = MealPeriodSummary.points(meals: store.meals, readings: store.glucoseReadings,
                                              unit: settings.glucoseUnit, interval: interval)
        let summary = MealPeriodSummary(points: points, rangeLow: settings.rangeLow, rangeHigh: settings.rangeHigh)
        NavigationStack {
            List {
                Section {
                    Picker("Durée", selection: $period) {
                        ForEach(MealPeriod.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Button {
                            end = period.shifted(end, by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("Période précédente")
                        Spacer()
                        Text(rangeLabel).font(.subheadline.bold())
                        Spacer()
                        Button {
                            end = period.shifted(end, by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(end >= today)
                        .accessibilityLabel("Période suivante")
                    }
                    .buttonStyle(.borderless)
                    DatePicker("Jusqu'au", selection: $end, in: ...today, displayedComponents: .date)
                    if end < today {
                        Button("Revenir à aujourd'hui") { end = today }
                    }
                } header: {
                    Text("Période")
                } footer: {
                    Text("Les flèches reculent ou avancent d'une période entière : avec 7 jours, tu retombes sur le même jour de la semaine d'avant. « Jusqu'au » choisit n'importe quel dernier jour.")
                }

                Section {
                    if points.isEmpty {
                        Text("Aucun repas sur cette période.").foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Repas et bolus notés", value: "\(summary.mealCount) sur \(summary.dayCount) j")
                        if settings.tracksGlucose {
                            LabeledContent("Glycémie moyenne au repas",
                                           value: summary.averageBefore.map(settings.formatGlucose) ?? "non mesurée")
                            LabeledContent("Glycémie moyenne 2 h après",
                                           value: summary.averageAfter.map(settings.formatGlucose) ?? "non mesurée")
                            if let rise = summary.averageRise {
                                LabeledContent("Écart moyen après le repas",
                                               value: "\(rise >= 0 ? "+" : "−")\(abs(rise).fr(settings.glucoseUnit.fractionDigits)) \(settings.glucoseUnit.label)")
                            }
                            if let share = summary.inRangeShare {
                                LabeledContent("Repas commencés dans la cible", value: "\((share * 100).fr(0)) %")
                            }
                        }
                        LabeledContent("Glucides par jour", value: "\(summary.carbsPerDay.fr(0)) g")
                        if settings.tracksGlucose {
                            LabeledContent("Bolus par jour", value: "\(summary.bolusPerDay.fr(1)) U")
                        }
                    }
                } header: {
                    Text("État des lieux")
                } footer: {
                    if !points.isEmpty {
                        Text("Moyennes par jour calculées sur les jours où quelque chose est noté. Glycémie au repas : celle saisie, sinon la mesure la plus proche (à 15 min près).")
                    }
                }

                if !points.isEmpty, settings.tracksGlucose {
                    Section {
                        MealCorrelationChart(points: period == .week ? points : MealPeriodSummary.daily(points),
                                             interval: interval, perDay: period != .week, settings: settings)
                            .padding(.vertical, 4)
                    } header: {
                        Text("Schéma")
                    } footer: {
                        Text(period == .week
                             ? "Un point et une barre par repas. Bande verte : ta plage cible. Les trois schémas ont le même axe des dates : lis-les de haut en bas."
                             : "Un point et une barre par jour : glycémies moyennes, glucides et bolus additionnés. Bande verte : ta plage cible.")
                    }
                }

                if !days.isEmpty {
                    Section("Jours de la période") {
                        ForEach(days, id: \.self) { day in
                            NavigationLink(value: day) {
                                PastDayRow(day: day, totals: DayTotals(meals: store.meals(on: day)), goal: settings.proteinGoal)
                            }
                        }
                    }
                }

                Section {
                    if let periodFile, !periodMeals.isEmpty {
                        ShareLink(item: periodFile) {
                            Label("Exporter cette période (\(periodMeals.count) repas)", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let allFile {
                        ShareLink(item: allFile) {
                            Label("Exporter tout l'historique (\(store.meals.count) repas)", systemImage: "square.and.arrow.up.on.square")
                        }
                    }
                    if store.meals.isEmpty {
                        Text("Aucun repas à exporter.").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Exporter")
                } footer: {
                    Text("Un tableau à ouvrir dans Excel ou Numbers, à envoyer par exemple à la nutritionniste : pour chaque repas, la glycémie avant, les glucides, le bolus, la glycémie 2 h après et les aliments.")
                }
            }
            .themedList()
            .navigationTitle("Historique des repas")
            .navigationBarTitleDisplayMode(.inline)
            .menuButton()
            .navigationDestination(for: Date.self) { PastDayView(day: $0) }
            // Fichiers réécrits quand la période, les repas ou les mesures changent.
            .task(id: ExportKey(period: period, end: end, meals: store.meals.count, readings: store.glucoseReadings.count)) {
                let stamp = Date.now.formatted(.iso8601.year().month().day())
                let last = interval.end.addingTimeInterval(-1).formatted(.iso8601.year().month().day())
                let first = interval.start.formatted(.iso8601.year().month().day())
                periodFile = periodMeals.isEmpty ? nil : MealHistoryExport.write(
                    MealHistoryExport.csv(meals: periodMeals, readings: store.glucoseReadings, settings: store.settings),
                    name: "Gluciprote-repas-\(first)-au-\(last)")
                allFile = store.meals.isEmpty ? nil : MealHistoryExport.write(
                    MealHistoryExport.csv(meals: store.meals, readings: store.glucoseReadings, settings: store.settings),
                    name: "Gluciprote-repas-tout-\(stamp)")
            }
        }
    }

    private struct ExportKey: Hashable {
        let period: MealPeriod
        let end: Date
        let meals: Int
        let readings: Int
    }
}
