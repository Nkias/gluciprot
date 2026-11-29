import Charts
import SwiftUI

/// Courbes de suivi : calories mangées puis dépensées (jour, 7 jours, mois), protéines (mois, année), glycémie
/// et insuline (24 h, 7 jours, mois), cholestérol (bilans, graisses saturées et fibres), cœur (avec une montre), puis poids.
struct TrendsView: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(\.loopBridge) private var loop
    @State private var enteringWeight = false
    /// Énergie active de Santé par jour, lue par la carte Poids et notée avec la pesée.
    @State private var weightActiveKcal: [Date: Double] = [:]

    @AppStorage(AppModule.overlayReview.key) private var overlayReviewConnected = true

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                // 7 jours sans pesée : rappel tout en haut.
                WeightReminderBanner(entering: $enteringWeight)
                // Module « Export et présentation du Suivi » : sa ligne, et plus bas `trendExportHost()`.
                TrendsPresentationRow()
                CaloriesTrend()
                BurnedTrend()
                ProteinTrend()
                if store.settings.tracksGlucose {
                    GlucoseTrend()
                    // Module « Vue superposée » : son seul point de branchement.
                    if overlayReviewConnected {
                        OverlayReviewSections()
                    }
                }
                if store.settings.tracksCholesterol {
                    CholesterolTrend()
                }
                // Sommeil (myAir) : dès qu'une nuit est gardée.
                if !store.sleepNights.isEmpty {
                    SleepTrend()
                        .id("sommeil")
                }
                // Avant-dernier : le cœur, seulement avec une montre.
                HeartTrend()
                // Tout en bas : le poids.
                WeightTrendCard(activeKcal: $weightActiveKcal, entering: $enteringWeight)
            }
            .themedList()
            .trendExportHost()
            #if DEBUG
            // Capture `-GluciproteExport presentation` (simulateur) : ouvre directement la présentation.
            .navigationDestination(isPresented: .constant(UserDefaults.standard.string(forKey: "GluciproteExport") == "presentation")) {
                TrendsPresentationView()
            }
            #endif
            #if DEBUG
            // Capture `-GluciproteCaptures sommeil` : défile jusqu'à la carte Sommeil.
            .task {
                guard PrepareCaptures.screen == "sommeil" else { return }
                try? await Task.sleep(for: .seconds(2))
                proxy.scrollTo("sommeil", anchor: .top)
            }
            #endif
            }
            .sheet(isPresented: $enteringWeight) { WeightEntrySheet(activeKcal: weightActiveKcal) }
            .navigationTitle("Suivi")
            .menuButton()
            .refreshable {
                if let loop {
                    let since = Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
                    let samples = await loop.glucoseSamples(since: since)
                    store.mergeSensorReadings(samples.map { GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .loop) })
                }
                await libre.sync(into: store, force: true)
                await MyAirService.shared.sync(into: store, force: true)
            }
        }
    }
}

/// Période affichée et navigation (‹ ›) d'un graphique.
private struct PeriodNavigator<Period: Hashable & CaseIterable & Identifiable>: View where Period.AllCases: RandomAccessCollection {
    @Binding var period: Period
    let label: (Period) -> String
    let title: String
    let canGoForward: Bool
    let move: (Int) -> Void

    var body: some View {
        Picker("Période", selection: $period) {
            ForEach(Period.allCases) { Text(label($0)).tag($0) }
        }
        .pickerStyle(.segmented)

        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
            Spacer()
            Text(title).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .disabled(!canGoForward)
        }
        .buttonStyle(.borderless)
    }
}

// MARK: - Glycémie

private struct GlucoseTrend: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Bolus et basale de la période, lus dans Loop.
    @State private var deliveries: [InsulinDelivery] = []
    @State private var period = Period.day
    /// Dernier jour de la période affichée (n'importe quelle heure de ce jour).
    @State private var anchor = Date.now

    /// Périodes glissantes : elles se terminent le jour choisi, pas à la fin de la semaine ou du mois du calendrier.
    enum Period: String, CaseIterable, Identifiable {
        case day, week, fortnight, month, quarter

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "1 jour"
            case .week: "7 jours"
            case .fortnight: "14 jours"
            case .month: "30 jours"
            case .quarter: "3 mois"
            }
        }

        /// Nombre de jours affichés, dernier jour compris (« 3 mois » : 90 jours).
        var days: Int {
            switch self {
            case .day: 1
            case .week: 7
            case .fortnight: 14
            case .month: 30
            case .quarter: 90
            }
        }

        /// 14 jours et plus : une valeur par jour, pas la courbe minute par minute.
        var isDaily: Bool { days > 7 }

        /// Du début du premier jour à la fin du dernier jour.
        func interval(endingOn end: Date, calendar: Calendar = .current) -> DateInterval {
            let lastDay = calendar.startOfDay(for: end)
            let start = calendar.date(byAdding: .day, value: -(days - 1), to: lastDay) ?? lastDay
            let stop = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
            return DateInterval(start: start, end: stop)
        }
    }

    /// Moyenne, minimum et maximum d'une journée (vue Mois).
    struct DailyRange: Identifiable {
        let day: Date
        let average: Double
        let min: Double
        let max: Double
        var id: Date { day }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        period.interval(endingOn: anchor, calendar: calendar)
    }

    private var title: String {
        if period == .day {
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        }
        let last = interval.end.addingTimeInterval(-1)
        return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    /// Repas avec glucides de la période.
    private var carbMeals: [Meal] {
        store.meals.filter { $0.carbs > 0 && interval.contains($0.date) }
    }

    private var readings: [GlucoseReading] {
        store.glucoseReadings.filter { interval.contains($0.date) }
    }

    var body: some View {
        let unit = store.settings.glucoseUnit
        let readings = readings
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(readings, unit: unit)

                TrendOverlayChart(data: overlayData(readings, unit: unit), settings: store.settings)

                totals
            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                // Une période entière en arrière ou en avant (7 jours : le même jour de la semaine), jamais après aujourd'hui.
                move: { anchor = min(calendar.date(byAdding: .day, value: $0 * period.days, to: anchor) ?? anchor, .now) }
            )
            DatePicker(period == .day ? "Jour" : "Jusqu'au", selection: $anchor, in: ...Date.now, displayedComponents: .date)

            card
            .padding(.vertical, 4)
            .task(id: DeliveryQuery(
                interval: interval,
                readingCount: store.glucoseReadings.count,
                meals: store.meals.map(\.bolus),
                basalProfile: store.settings.basalProfile,
                basalStart: store.settings.basalProfileStart,
                basalOverrides: store.basalOverrides,
                basalPrograms: store.settings.basalPrograms
            )) {
                deliveries = await InsulinSource.deliveries(store: store, loop: loop, interval: interval)
            }
        } header: {
            TrendExportHeader(rubric: .glucose) {
                TrendExportContent(periodLabel: title, days: period.days, chart: AnyView(card), table: exportTable(readings, unit: unit))
            } title: {
                Text("Glycémie, glucides et insuline")
            }
        } footer: {
            Text(period.isDaily
                 ? "Une valeur par jour. Les courbes n'ont pas la même unité : lis la glycémie sur l'échelle de gauche, l'insuline (bolus et basale du jour) sur celle de droite. Insuline : \(insulinLegend). Les flèches reculent d'une période entière ; « Jusqu'au » choisit le dernier jour."
                 : "Les courbes n'ont pas la même unité : lis la glycémie sur l'échelle de gauche et l'insuline active sur celle de droite ; la basale et les glucides ont leur propre hauteur. Insuline : \(insulinLegend). Les flèches reculent d'une période entière ; la date choisit le dernier jour.")
        }
    }

    /// Tout ce que le graphique superposé dessine, pour la période affichée.
    private func overlayData(_ readings: [GlucoseReading], unit: GlucoseUnit) -> TrendOverlayData {
        var data = TrendOverlayData(interval: interval, days: period.days, daily: period.isDaily)
        let points = readings.sorted { $0.date < $1.date }
            .map { TrendOverlayData.GlucosePoint(date: $0.date, value: $0.value(in: unit), isSensor: $0.source.isSensor) }
        let meals = carbMeals
        if period.isDaily {
            data.dailyGlucose = TrendOverlayData.dailyRanges(points, calendar: calendar)
            data.insulin = TrendOverlayData.dailyTotals(boluses.map { (date: $0.start, value: $0.units) }, calendar: calendar)
            data.basal = TrendOverlayData.dailyTotals(basals.map { (date: $0.start, value: $0.units) }, calendar: calendar)
            data.carbs = TrendOverlayData.dailyTotals(meals.map { (date: $0.date, value: $0.carbs) }, calendar: calendar)
        } else {
            data.glucose = points
            // Bolus de la période, plus ceux d'avant qui agissent encore à son début.
            let before = interval.start.addingTimeInterval(-store.settings.longestInsulinActiveDuration)
            let earlier = store.meals.filter { $0.bolus > 0 && $0.date >= before && $0.date < interval.start }
                .map { (date: $0.date, units: $0.bolus) }
            let doses = earlier + boluses.map { (date: $0.start, units: $0.units) }
            data.insulin = TrendOverlayData.activeInsulin(doses: doses, interval: DateInterval(start: interval.start, end: min(interval.end, .now)),
                                                          step: period == .day ? 300 : 1800, settings: store.settings)
            data.boluses = boluses.map { TrendOverlayData.Sample(date: $0.start, value: $0.units) }
            data.basal = TrendOverlayData.basalSteps(basals.map { (start: $0.start, end: $0.end, unitsPerHour: $0.unitsPerHour) },
                                                     interval: interval)
            data.carbs = meals.map { TrendOverlayData.Sample(date: $0.date, value: $0.carbs) }
        }
        return data
    }

    /// Données de la période pour l'export : une ligne par mesure, repas, bolus ou segment de basale.
    private func exportTable(_ readings: [GlucoseReading], unit: GlucoseUnit) -> TrendTable {
        var rows: [(date: Date, cells: [String])] = []
        rows += readings.map { ($0.date, [TrendCSV.stamp($0.date), "Glycémie", $0.value(in: unit).fr(unit.fractionDigits), unit.label]) }
        rows += carbMeals.map { ($0.date, [TrendCSV.stamp($0.date), "Glucides", $0.carbs.fr(0), "g"]) }
        rows += boluses.map { ($0.start, [TrendCSV.stamp($0.start), "Bolus", $0.units.fr(2), "U"]) }
        rows += basals.map { ($0.start, [TrendCSV.stamp($0.start), "Basale", $0.unitsPerHour.fr(2), "U/h"]) }
        return TrendTable(headers: ["Date et heure", "Type", "Valeur", "Unité"], rows: rows.sorted { $0.date < $1.date }.map(\.cells))
    }

    /// Totaux de la période, sous le graphique.
    @ViewBuilder
    private var totals: some View {
        let carbs = carbMeals.reduce(0) { $0 + $1.carbs }
        let bolusTotal = boluses.reduce(0) { $0 + $1.units }
        let basalTotal = basals.reduce(0) { $0 + $1.units }
        VStack(alignment: .leading, spacing: 2) {
            if carbs > 0 {
                Text(period == .day ? "Glucides : \(carbs.fr(0)) g"
                     : "Glucides : \(carbs.fr(0)) g au total, soit \((carbs / Double(period.days)).fr(0)) g par jour")
            }
            if !deliveries.isEmpty {
                Text("Insuline : \((bolusTotal + basalTotal).fr(1)) U au total, dont \(bolusTotal.fr(1)) U de bolus et \(basalTotal.fr(1)) U de basale")
            }
        }
        .font(.footnote)
    }

    private var insulinLegend: String {
        guard let loop else {
            return store.settings.basalProfile.isEmpty
                ? "bolus enregistrés avec les repas (U) ; saisis ton profil de basale dans la Configuration pour voir aussi la basale"
                : "basale de ton profil, avec tes basales temporaires et suspensions (U/h), et bolus enregistrés (U)"
        }
        return loop.isPumpConfigured
            ? "basale délivrée (U/h) et bolus (U), lus dans Loop"
            : "basale programmée dans Loop (U/h, Réglages thérapeutiques) et bolus enregistrés (U)"
    }

    /// Relance la lecture de l'insuline quand la période change ou que de nouvelles glycémies arrivent.
    private struct DeliveryQuery: Hashable {
        let interval: DateInterval
        let readingCount: Int
        let meals: [Double]
        let basalProfile: [BasalSegment]
        let basalStart: Date
        let basalOverrides: [BasalOverride]
        let basalPrograms: [BasalProgram]
    }

    private var boluses: [InsulinDelivery] {
        deliveries.filter { $0.kind == .bolus && $0.units > 0 }
    }

    private var basals: [InsulinDelivery] {
        deliveries.filter { $0.kind == .basal }
    }

    @ViewBuilder
    private func summary(_ readings: [GlucoseReading], unit: GlucoseUnit) -> some View {
        if !readings.isEmpty {
            let settings = store.settings
            let values = readings.map { $0.value(in: unit) }
            let average = values.reduce(0, +) / Double(values.count)
            let hypos = values.filter { $0 < unit.hypoThreshold }.count
            let inRange = values.filter { $0 >= settings.rangeLow && $0 <= settings.rangeHigh }.count
            HStack(spacing: 8) {
                StatTile(
                    title: "Dans la plage",
                    value: "\((Double(inRange) / Double(values.count) * 100).fr(0)) %",
                    detail: "\(settings.rangeLow.fr(unit.fractionDigits))–\(settings.rangeHigh.fr(unit.fractionDigits))",
                    foreground: Theme.good,
                    background: Theme.goodSoft
                )
                StatTile(
                    title: "Moyenne",
                    value: average.fr(unit.fractionDigits),
                    detail: "\(values.count) mesure\(values.count > 1 ? "s" : "")",
                    foreground: Theme.neutral,
                    background: Theme.neutralSoft
                )
                StatTile(
                    title: "Hypos",
                    value: "\(hypos)",
                    detail: "sous \(unit.hypoThreshold.fr(unit.fractionDigits))",
                    foreground: hypos > 0 ? Theme.danger : Theme.neutral,
                    background: hypos > 0 ? Theme.dangerSoft : Theme.neutralSoft
                )
            }
        }
    }
}

// MARK: - Calories

private struct CaloriesTrend: View {
    @Environment(Store.self) private var store
    @State private var period = Period.week
    @State private var anchor = Date.now

    enum Period: String, CaseIterable, Identifiable {
        case day, week, month

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "Jour"
            case .week: "7 jours"
            case .month: "Mois"
            }
        }

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            }
        }
    }

    /// Calories d'un moment de repas sur une journée (plusieurs repas au même moment sont additionnés).
    struct MomentKcal: Identifiable {
        let day: Date
        let moment: MealMoment
        let kcal: Double
        var id: String { "\(day.timeIntervalSince1970)-\(moment.rawValue)" }
    }

    /// Une couleur par moment, dans l'ordre de la journée.
    private static let momentColors: [Color] = [0xF2B867, 0x7FC8A9, 0x3C9C93, 0xE58A5E, 0x8B85E0, 0xC77BA0].map { Color(UIColor(hex: $0)) }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year()).capitalized
        }
    }

    private var meals: [Meal] {
        store.meals.filter { interval.contains($0.date) }
    }

    /// Calories par jour et par moment, triées pour empiler les barres dans l'ordre de la journée.
    private func momentKcals(_ meals: [Meal]) -> [MomentKcal] {
        let order = MealMoment.allCases
        return Dictionary(grouping: meals) { MealKey(day: calendar.startOfDay(for: $0.date), moment: $0.resolvedMoment) }
            .map { MomentKcal(day: $0.key.day, moment: $0.key.moment, kcal: $0.value.reduce(0) { $0 + $1.kcal }) }
            .sorted {
                $0.day != $1.day
                    ? $0.day < $1.day
                    : (order.firstIndex(of: $0.moment) ?? 0) < (order.firstIndex(of: $1.moment) ?? 0)
            }
    }

    private struct MealKey: Hashable {
        let day: Date
        let moment: MealMoment
    }

    var body: some View {
        let goal = store.settings.energyNeeds?.goal
        let meals = meals
        let entries = momentKcals(meals)
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(meals, goal: goal)

                Group {
                    if period == .day {
                        dayChart(entries)
                    } else {
                        periodChart(entries, goal: goal, basal: store.settings.energyNeeds?.basal)
                    }
                }
                .frame(height: 220)
                .overlay {
                    if entries.isEmpty {
                        Text("Aucun repas sur cette période")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
            )

            card
            .padding(.vertical, 4)
        } header: {
            TrendExportHeader(rubric: .calories) {
                TrendExportContent(
                    periodLabel: title, days: period == .day ? 1 : (period == .week ? 7 : 30), chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Moment", "Calories (kcal)"],
                                      rows: entries.map { [TrendCSV.day($0.day), $0.moment.label, $0.kcal.fr(0)] }))
            } title: {
                IconTitle(title: "Calories par repas et par jour", icon: .eaten)
            }
        } footer: {
            Text(period == .day
                 ? "Une barre par moment de la journée. Les calories sont enregistrées avec chaque repas."
                 : "Chaque barre est une journée, découpée par repas. Trait orange : objectif du profil. Trait rouge : métabolisme de base, les calories brûlées au repos (Configuration › Mon profil).")
        }
    }

    /// Une barre par moment de la journée affichée, avec ses calories.
    private func dayChart(_ entries: [MomentKcal]) -> some View {
        Chart(entries) { entry in
            BarMark(
                x: .value("Repas", entry.moment.label),
                y: .value("Calories", entry.kcal)
            )
            .foregroundStyle(by: .value("Moment", entry.moment.label))
            .annotation(position: .top) {
                Text("\(entry.kcal.fr(0))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .chartForegroundStyleScale(domain: MealMoment.allCases.map(\.label), range: Self.momentColors)
        .chartLegend(.hidden)
        .chartYAxisLabel("kcal")
    }

    /// Une barre empilée par jour : chaque couleur est un moment de repas.
    private func periodChart(_ entries: [MomentKcal], goal: Double?, basal: Double?) -> some View {
        Chart {
            // Métabolisme de base en rouge : l'objectif ne descend jamais en dessous.
            if let basal {
                RuleMark(y: .value("Métabolisme de base", basal))
                    .foregroundStyle(Theme.danger)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    .annotation(position: .bottom, alignment: .trailing) {
                        Text("Métabolisme de base \(basal.fr(0))").font(.caption2).foregroundStyle(Theme.danger)
                    }
            }
            if let goal {
                RuleMark(y: .value("Objectif", goal))
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("\(goal.fr(0)) kcal").font(.caption2).foregroundStyle(.orange)
                    }
            }
            ForEach(entries) { entry in
                BarMark(
                    x: .value("Jour", entry.day, unit: .day),
                    y: .value("Calories", entry.kcal)
                )
                .foregroundStyle(by: .value("Moment", entry.moment.label))
            }
        }
        .chartForegroundStyleScale(domain: MealMoment.allCases.map(\.label), range: Self.momentColors)
        .chartXScale(domain: interval.start...interval.end)
        .chartXAxis {
            if period == .week {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).day())
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
        .chartYAxisLabel("kcal")
        .chartLegend(position: .bottom)
    }

    @ViewBuilder
    private func summary(_ meals: [Meal], goal: Double?) -> some View {
        if !meals.isEmpty {
            let byDay = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }
            let dailyTotals = byDay.values.map { $0.reduce(0) { $0 + $1.kcal } }
            let unknown = meals.contains { $0.hasUnknownKcal }
            HStack(spacing: 8) {
                if period == .day {
                    let total = dailyTotals.first ?? 0
                    StatTile(
                        title: "Total",
                        value: "\(unknown ? "≥ " : "")\(total.fr(0))",
                        detail: "kcal",
                        foreground: Theme.kcal,
                        background: Theme.kcalSoft,
                        icon: .eaten
                    )
                    if let goal {
                        StatTile(
                            title: "Objectif",
                            value: goal.fr(0),
                            detail: total > goal * 1.05 ? "dépassé" : "encore \(max(0, goal - total).fr(0))",
                            foreground: total > goal * 1.05 ? Theme.warning : Theme.neutral,
                            background: total > goal * 1.05 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                } else {
                    let average = dailyTotals.reduce(0, +) / Double(dailyTotals.count)
                    StatTile(
                        title: "Moyenne par jour",
                        value: average.fr(0),
                        detail: "sur \(dailyTotals.count) jour\(dailyTotals.count > 1 ? "s" : "")",
                        foreground: Theme.kcal,
                        background: Theme.kcalSoft,
                        icon: .eaten
                    )
                    if let goal {
                        // Même seuil que l'onglet Journée : au-delà de l'objectif + 5 %.
                        let above = dailyTotals.filter { $0 > goal * 1.05 }.count
                        StatTile(
                            title: "Au-dessus",
                            value: "\(above) j",
                            detail: "objectif \(goal.fr(0))",
                            foreground: above > 0 ? Theme.warning : Theme.neutral,
                            background: above > 0 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                }
            }
            if unknown {
                Text("Certains aliments n'ont pas de calories connues : les totaux sont des minimums.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Calories dépensées

/// Calories dépensées par jour : énergie au repos et énergie active lues dans Santé (à défaut, estimées d'après le
/// profil et l'activité habituelle), avec l'apport du jour pour comparer et l'effet sur le poids.
/// Mêmes périodes et même navigation que les calories mangées.
private struct BurnedTrend: View {
    @Environment(Store.self) private var store
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var reader = HealthActivity()
    @State private var activeKcal: [Date: Double] = [:]
    @State private var restingKcal: [Date: Double] = [:]
    @State private var period = CaloriesTrend.Period.week
    @State private var anchor = Date.now

    /// Une part de barre : le repos, ou l'activité (lue dans Santé ou estimée).
    struct Part: Identifiable {
        let day: Date
        let kind: String
        let kcal: Double
        /// Part estimée plutôt que lue dans Santé : dessinée en plus pâle.
        let estimated: Bool
        var id: String { "\(day.timeIntervalSince1970)-\(kind)" }
    }

    struct Intake: Identifiable {
        let day: Date
        let kcal: Double
        var id: Date { day }
    }

    private static let resting = "Au repos"
    private static let activity = "Activité"
    private static let restingEstimated = "Au repos (estimé)"
    private static let activityEstimated = "Activité (estimée)"
    /// Deux tons de la même couleur : repos plus clair, activité plus foncée ; une part estimée est encore plus pâle.
    private static let restingColor = Theme.accent.opacity(0.55)
    private static let activityColor = Theme.accent

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year()).capitalized
        }
    }

    /// Jours de la période, jusqu'à aujourd'hui.
    private var days: [Date] {
        var days: [Date] = []
        var day = interval.start
        let today = calendar.startOfDay(for: .now)
        while day < interval.end && day <= today {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? interval.end
        }
        return days
    }

    var body: some View {
        let settings = store.settings
        let spent = days.compactMap { day in
            WeightTrend.expenditure(day: day, settings: settings,
                                    weightKg: WeightTrend.weight(on: day, entries: store.weights, fallback: settings.weightKg),
                                    activeKcal: activeKcal[day], restingKcal: restingKcal[day])
        }
        let parts = spent.flatMap { [
            Part(day: $0.day, kind: $0.restingFromHealth ? Self.resting : Self.restingEstimated, kcal: $0.resting,
                 estimated: !$0.restingFromHealth),
            Part(day: $0.day, kind: $0.fromHealth ? Self.activity : Self.activityEstimated, kcal: $0.activity,
                 estimated: !$0.fromHealth),
        ] }
        let intakes = Dictionary(grouping: store.meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
            .map { Intake(day: $0.key, kcal: $0.value.reduce(0) { $0 + $1.kcal }) }
            .sorted { $0.day < $1.day }
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(spent, intakes: intakes)
                chart(parts, intakes: intakes)
                    .frame(height: 220)
                    .overlay {
                        if settings.basalMetabolism(weightKg: settings.weightKg) == nil {
                            Text("Renseigne ta taille, ton poids, ton année de naissance et ton sexe dans Configuration")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        } else if spent.isEmpty {
                            Text("Aucun jour sur cette période")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                legend(parts)
            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
            )

            card
            .padding(.vertical, 4)
            // Sans lecture de Santé, seule l'activité habituelle compte : on propose de l'activer ici.
            if !settings.readEnabled {
                Button {
                    store.settings.readEnabled = true
                    Task { await health?.requestAuthorization() }
                } label: {
                    Label("Lire mon activité dans Santé", systemImage: "figure.run")
                }
            }
        } header: {
            TrendExportHeader(rubric: .burned) {
                TrendExportContent(
                    periodLabel: title, days: period == .day ? 1 : (period == .week ? 7 : 30), chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Repos (kcal)", "Activité (kcal)", "Mangé (kcal)"],
                                      rows: spent.map { day in
                                          [TrendCSV.day(day.day), day.resting.fr(0), day.activity.fr(0),
                                           intakes.first { $0.day == day.day }.map { $0.kcal.fr(0) } ?? ""]
                                      }))
            } title: {
                IconTitle(title: "Calories dépensées", icon: .burned)
            }
        } footer: {
            Text("Dépensé = ce que ton corps brûle au repos (même assis ou en dormant) + ton activité. Lu dans Santé (montre et téléphone) ; sans montre, la part au repos est estimée d'après ton profil. Trait rose : ce que tu as mangé. 7 700 kcal ≈ 1 kg.")
        }
        // Relue au changement de période, d'option, au retour dans l'app et quand l'autorisation vient d'être demandée.
        .task(id: ReloadKey(start: interval.start, enabled: settings.readEnabled,
                            active: scenePhase == .active, requests: health?.accessRequests ?? 0)) {
            // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
            guard UIApplication.shared.applicationState != .background else { return }
            activeKcal = settings.readEnabled ? await reader.dailyActiveKcal(in: interval) : [:]
            restingKcal = settings.readEnabled ? await reader.dailyRestingKcal(in: interval) : [:]
        }
    }

    private struct ReloadKey: Equatable {
        var start: Date
        var enabled: Bool
        var active: Bool
        var requests: Int
    }

    /// Barres empilées par jour (repos, activité), et l'apport du jour en ligne.
    private func chart(_ parts: [Part], intakes: [Intake]) -> some View {
        Chart {
            ForEach(parts) { part in
                BarMark(
                    x: .value("Jour", part.day, unit: .day),
                    y: .value("Calories", part.kcal)
                )
                .foregroundStyle(by: .value("Dépense", part.kind))
            }
            if period == .day {
                if let intake = intakes.first {
                    RuleMark(y: .value("Apport", intake.kcal))
                        .foregroundStyle(Theme.kcal)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .annotation(position: .top, alignment: .leading) {
                            Text("🍜 Mangé \(intake.kcal.fr(0)) kcal").font(.caption2).foregroundStyle(Theme.kcal)
                        }
                }
            } else {
                ForEach(intakes) { intake in
                    LineMark(
                        x: .value("Jour", intake.day, unit: .day),
                        y: .value("Apport", intake.kcal),
                        series: .value("Courbe", "apport")
                    )
                    .foregroundStyle(Theme.kcal)
                    PointMark(
                        x: .value("Jour", intake.day, unit: .day),
                        y: .value("Apport", intake.kcal)
                    )
                    .foregroundStyle(Theme.kcal)
                    .symbolSize(20)
                }
            }
        }
        .chartForegroundStyleScale(domain: [Self.resting, Self.activity, Self.restingEstimated, Self.activityEstimated],
                                   range: [Self.restingColor, Self.activityColor,
                                           Self.restingColor.opacity(0.4), Self.activityColor.opacity(0.4)])
        .chartXScale(domain: interval.start...interval.end)
        .chartXAxis {
            if period == .day {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.wide))
                }
            } else if period == .week {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).day())
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
        .chartYAxisLabel("kcal")
        .chartLegend(.hidden)
    }

    /// Légende en clair : « Au repos », « Activité », et « Estimé » seulement s'il y a une part estimée.
    private func legend(_ parts: [Part]) -> some View {
        HStack(spacing: 12) {
            legendItem("Au repos", color: Self.restingColor)
            legendItem("Activité", color: Self.activityColor)
            if parts.contains(where: \.estimated) {
                legendItem("Estimé", color: Self.activityColor.opacity(0.4))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text)
        }
    }

    /// Nombre signé au format français : « −803 », « +120 ».
    private static func signed(_ value: Double, digits: Int = 0) -> String {
        let rounded = (value * pow(10, Double(digits))).rounded() / pow(10, Double(digits)) + 0
        return "\(rounded > 0 ? "+" : "")\(rounded.fr(digits))"
    }

    @ViewBuilder
    private func summary(_ spent: [WeightTrend.Expenditure], intakes: [Intake]) -> some View {
        if !spent.isEmpty {
            let count = Double(spent.count)
            let average = spent.reduce(0) { $0 + $1.total } / count
            let resting = spent.reduce(0) { $0 + $1.resting } / count
            let activity = spent.reduce(0) { $0 + $1.activity } / count
            let eaten = intakes.isEmpty ? nil : intakes.reduce(0) { $0 + $1.kcal } / Double(intakes.count)
            let byDay = Dictionary(uniqueKeysWithValues: spent.map { ($0.day, $0.total) })
            // Écart des seuls jours avec repas : mangé moins dépensé. Sur plusieurs jours, aujourd'hui est exclu
            // (apport du matin contre la dépense d'une journée entière), comme dans la prévision.
            let balances = intakes
                .filter { period == .day || !Calendar.current.isDateInToday($0.day) }
                .compactMap { intake in byDay[intake.day].map { intake.kcal - $0 } }
            let unit = period == .day ? "kcal" : "kcal par jour"
            HStack(spacing: 8) {
                if let eaten {
                    StatTile(title: "Mangé", value: eaten.fr(0), detail: unit, foreground: Theme.kcal, background: Theme.kcalSoft,
                             icon: .eaten)
                }
                StatTile(title: "Dépensé", value: average.fr(0), detail: unit, foreground: Theme.accent, background: Theme.accentSoft,
                         icon: .burned)
                if !balances.isEmpty {
                    let balance = balances.reduce(0, +) / Double(balances.count)
                    StatTile(
                        title: "Écart",
                        value: Self.signed(balance),
                        detail: unit,
                        foreground: balance > 0 ? Theme.warning : Theme.good,
                        background: balance > 0 ? Theme.warningSoft : Theme.goodSoft
                    )
                }
            }
            let restingNote = "dont \(resting.fr(0)) au repos" + (spent.allSatisfy(\.restingFromHealth) ? "" : " (estimé)")
            let activityNote = "\(activity.fr(0)) en activité" + (spent.allSatisfy(\.fromHealth) ? "" : " (estimé)")
            Text("\(restingNote) · \(activityNote)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !balances.isEmpty {
                let total = balances.reduce(0, +)
                let kg = Self.signed(WeightTrend.kgEquivalent(kcal: total), digits: 1)
                if period == .day {
                    let when = Calendar.current.isDateInToday(anchor) ? "Aujourd'hui" : "Ce jour-là"
                    Text("\(when) : environ \(kg) kg")
                        .font(.subheadline.bold())
                } else {
                    Text("Sur ces \(balances.count) jours : \(Self.signed(total)) kcal, soit environ \(kg) kg")
                        .font(.subheadline.bold())
                }
            }
        }
    }
}

// MARK: - Protéines

private struct ProteinTrend: View {
    @Environment(Store.self) private var store
    @State private var period = Period.month
    @State private var anchor = Date.now

    enum Period: String, CaseIterable, Identifiable {
        case month, year

        var id: String { rawValue }
        var label: String { self == .month ? "Mois" : "Année" }
        var component: Calendar.Component { self == .month ? .month : .year }
    }

    /// Total de protéines d'une journée ayant au moins un repas.
    struct DailyProtein: Identifiable {
        let day: Date
        let protein: Double
        var id: Date { day }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        period == .month
            ? anchor.formatted(.dateTime.month(.wide).year()).capitalized
            : anchor.formatted(.dateTime.year())
    }

    private var dailyProtein: [DailyProtein] {
        Dictionary(grouping: store.meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
            .map { DailyProtein(day: $0.key, protein: $0.value.reduce(0) { $0 + $1.protein }) }
            .sorted { $0.day < $1.day }
    }

    var body: some View {
        let goal = store.settings.proteinGoal
        let days = dailyProtein
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                if !days.isEmpty {
                    let average = days.reduce(0) { $0 + $1.protein } / Double(days.count)
                    let above = days.filter { $0.protein > goal * 1.1 }.count
                    HStack(spacing: 8) {
                        StatTile(
                            title: "Moyenne par jour",
                            value: "\(average.fr(0)) g",
                            detail: "sur \(days.count) jour\(days.count > 1 ? "s" : "")",
                            foreground: Theme.protein,
                            background: Theme.proteinSoft
                        )
                        StatTile(
                            title: "Au-delà",
                            value: "\(above) j",
                            detail: "\(goal.fr(0)) g + 10 %",
                            foreground: above > 0 ? Theme.warning : Theme.neutral,
                            background: above > 0 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                }

                Chart {
                    RuleMark(y: .value("Apport conseillé", goal))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("\(goal.fr(0)) g").font(.caption2).foregroundStyle(.orange)
                        }
                    ForEach(days) { day in
                        PointMark(
                            x: .value("Jour", day.day, unit: .day),
                            y: .value("Protéines", day.protein)
                        )
                        .foregroundStyle(proteinColor(day.protein, goal: goal))
                        .symbolSize(period == .month ? 50 : 18)
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    if period == .month {
                        AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    } else {
                        AxisMarks(values: .stride(by: .month)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.narrow))
                        }
                    }
                }
                .chartYAxisLabel("g")
                .frame(height: 220)
                .overlay {
                    if days.isEmpty {
                        Text("Aucun repas sur cette période")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
            )

            card
            .padding(.vertical, 4)
        } header: {
            TrendExportHeader(rubric: .protein) {
                TrendExportContent(
                    periodLabel: title, days: period == .month ? 30 : 365, chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Protéines (g)"],
                                      rows: days.map { [TrendCSV.day($0.day), $0.protein.fr(0)] }))
            } title: {
                Text("Protéines par jour")
            }
        }
    }

    /// Même code couleur que l'onglet Journée : vert à ±10 %, orange au-delà.
    private func proteinColor(_ protein: Double, goal: Double) -> Color {
        switch ProteinStatus(protein: protein, goal: goal) {
        case .below: Theme.protein
        case .onTarget: Theme.good
        case .above: Theme.warning
        }
    }
}

// MARK: - Cœur

/// Pouls lu directement dans Santé : une journée (moyenne par 5 min) ou 7 jours (par 30 min), cœur au repos moyen en
/// pointillé, séances en vert. Seulement avec une montre (mesures du cœur des 30 derniers jours) et « Lire l'activité »
/// activé : sans montre, rien du tout. N'entre dans aucun calcul.
private struct HeartTrend: View {
    @Environment(Store.self) private var store
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var period = Period.day
    @State private var anchor = Date.now
    @State private var curve: (points: [StatBucket], resting: Double?) = ([], nil)
    @State private var workouts: [Workout] = []
    @State private var loaded = false

    enum Period: String, CaseIterable, Identifiable {
        case day, week

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "24 h"
            case .week: "7 jours"
            }
        }

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            }
        }

        /// Tranche de la moyenne : 5 min sur un jour, 30 min sur 7 jours (assez fin, et une courbe lisible).
        var minutes: Int { self == .day ? 5 : 30 }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
        }
    }

    private var hasWatch: Bool {
        let present = HealthVitals.shared.present(settings: store.settings)
        return !present.isDisjoint(with: [.restingHeartRate, .nightHeartRate, .heartRateVariability])
    }

    var body: some View {
        if store.settings.readEnabled && hasWatch {
            Section {
                PeriodNavigator(
                    period: $period,
                    label: \.label,
                    title: title,
                    canGoForward: !interval.contains(.now),
                    move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
                )
                if let caption = HeartCurve.caption(points: curve.points, resting: curve.resting) {
                    chart
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                } else if loaded {
                    Text(period == .day ? "Pas de pouls enregistré ce jour-là." : "Pas de pouls enregistré cette semaine.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                TrendExportHeader(rubric: .heart) {
                    TrendExportContent(
                        periodLabel: title, days: period == .day ? 1 : 7,
                        chart: AnyView(VStack(alignment: .leading, spacing: 8) {
                            chart
                            if let caption = HeartCurve.caption(points: curve.points, resting: curve.resting) {
                                Text(caption).font(.caption)
                            }
                        }),
                        table: TrendTable(headers: ["Début", "Pouls moyen (bpm)", "Minimum", "Maximum"],
                                          rows: curve.points.map {
                                              [TrendCSV.stamp($0.start), $0.average.fr(0), $0.minimum?.fr(0) ?? "", $0.maximum?.fr(0) ?? ""]
                                          }))
                } title: {
                    Label {
                        Text("Cœur")
                    } icon: {
                        Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.danger)
                    }
                }
            } footer: {
                Text("Pouls de la montre, lu dans Santé. Pointillé : cœur au repos\(period == .week ? " moyen de la semaine" : ""). Vert : séances de sport.")
            }
            // Relue au changement de période, au retour dans l'app et quand l'autorisation vient d'être demandée.
            .task(id: ReloadKey(start: interval.start, minutes: period.minutes, active: scenePhase == .active,
                                requests: health?.accessRequests ?? 0)) {
                // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
                guard UIApplication.shared.applicationState != .background else { return }
                let shown = interval
                let newCurve = await HealthVitals.shared.heartCurve(in: shown, every: period.minutes)
                let newWorkouts = newCurve.points.isEmpty ? [] : Self.clipped(await HealthActivity().workouts(in: shown), to: shown)
                // Lecture complète puis une seule affectation : une période quittée entre-temps n'écrase rien.
                guard !Task.isCancelled else { return }
                curve = newCurve
                workouts = newWorkouts
                loaded = true
            }
        }
    }

    /// Séances gardées dans les bornes de la période affichée.
    private static func clipped(_ workouts: [Workout], to interval: DateInterval) -> [Workout] {
        workouts.compactMap { workout in
            let start = max(workout.start, interval.start), end = min(workout.end, interval.end)
            guard start < end else { return nil }
            var part = workout
            part.start = start
            part.end = end
            return part
        }
    }

    private var chart: some View {
        Chart {
            ForEach(workouts) { workout in
                RectangleMark(xStart: .value("Début", workout.start), xEnd: .value("Fin", workout.end))
                    .foregroundStyle(Theme.good.opacity(0.12))
            }
            // Une série par tronçon : pas de trait sur les heures sans mesure (2 h sur 7 jours, la tranche y est de 30 min).
            let gap: TimeInterval = period == .day ? 30 * 60 : 2 * 3600
            ForEach(Array(HeartCurve.segments(points: curve.points, maxGap: gap).enumerated()), id: \.offset) { index, segment in
                ForEach(segment, id: \.start) { point in
                    LineMark(x: .value("Heure", point.start), y: .value("bpm", point.average),
                             series: .value("Tronçon", index))
                        .foregroundStyle(Theme.danger)
                        .interpolationMethod(.monotone)
                    // Un tronçon d'un seul point n'a pas de trait : on le marque d'un point.
                    if segment.count == 1 {
                        PointMark(x: .value("Heure", point.start), y: .value("bpm", point.average))
                            .symbolSize(12)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            if let resting = curve.resting {
                RuleMark(y: .value("Repos", resting))
                    .foregroundStyle(Theme.muted)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
        .chartXScale(domain: interval.start...interval.end)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            if period == .day {
                AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            } else {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.narrow))
                }
            }
        }
        .frame(height: 160)
    }

    private struct ReloadKey: Equatable {
        var start: Date
        var minutes: Int
        var active: Bool
        var requests: Int
    }
}
