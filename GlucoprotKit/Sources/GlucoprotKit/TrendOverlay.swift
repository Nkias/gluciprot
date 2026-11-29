import Charts
import SwiftUI

/// Données du graphique superposé de Suivi : glycémie, insuline des bolus, basale et glucides dans un seul cadre,
/// sur le même axe du temps (demande du 18/11/2026). Fonctions pures, testées.
struct TrendOverlayData {
    struct Sample: Identifiable, Equatable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    struct GlucosePoint: Identifiable, Equatable {
        let date: Date
        let value: Double
        let isSensor: Bool
        var id: Date { date }
    }

    /// Glycémie d'une journée : moyenne, plus basse, plus haute.
    struct DayRange: Identifiable, Equatable {
        let day: Date
        let average: Double
        let min: Double
        let max: Double
        var id: Date { day }
    }

    var interval: DateInterval
    /// Nombre de jours affichés (1, 7, 14, 30, 90) : règle les graduations du temps.
    var days: Int
    /// Vrai : une valeur par jour (14 jours et plus). Faux : courbes heure par heure (1 jour, 7 jours).
    var daily: Bool

    /// Heure par heure : mesures du capteur et saisies.
    var glucose: [GlucosePoint] = []
    /// Par jour : moyenne, minimum, maximum.
    var dailyGlucose: [DayRange] = []
    /// Heure par heure : insuline active des bolus (U). Par jour : total des bolus du jour (U).
    var insulin: [Sample] = []
    /// Heure par heure seulement : chaque bolus (U), repéré sur la courbe d'insuline active.
    var boluses: [Sample] = []
    /// Heure par heure : débit de basale (U/h), en escalier. Par jour : total de basale du jour (U).
    var basal: [Sample] = []
    /// Glucides de chaque repas, ou du jour (g).
    var carbs: [Sample] = []

    /// Insuline active des bolus, échantillonnée sur la période. Chaque dose agit selon la courbe en vigueur à sa
    /// date (`Settings.insulinCurve`). Les doses d'avant la période comptent tant qu'elles agissent encore.
    static func activeInsulin(doses: [(date: Date, units: Double)], interval: DateInterval, step: TimeInterval,
                              settings: Settings) -> [Sample] {
        guard step > 0, doses.contains(where: { $0.units > 0 }) else { return [] }
        var samples: [Sample] = []
        var date = interval.start
        while date <= interval.end {
            let active = doses.filter { $0.date <= date && $0.units > 0 }.reduce(0.0) { total, dose in
                total + dose.units * GlucoseModel.insulinRemaining(date.timeIntervalSince(dose.date) / 60,
                                                                   curve: settings.insulinCurve(at: dose.date))
            }
            samples.append(Sample(date: date, value: active))
            date = date.addingTimeInterval(step)
        }
        return samples
    }

    /// Débit de basale en escalier : un point à chaque changement de débit, et un dernier point à la fin, pour que
    /// le trait aille jusqu'au bout. Les segments sont rognés à la période.
    static func basalSteps(_ segments: [(start: Date, end: Date, unitsPerHour: Double)], interval: DateInterval) -> [Sample] {
        let clipped = segments
            .map { (start: max($0.start, interval.start), end: min($0.end, interval.end), rate: $0.unitsPerHour) }
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var samples: [Sample] = []
        for segment in clipped where samples.last?.value != segment.rate || samples.isEmpty {
            samples.append(Sample(date: segment.start, value: segment.rate))
        }
        if let last = clipped.last, let rate = samples.last?.value, last.end > (samples.last?.date ?? last.end) {
            samples.append(Sample(date: last.end, value: rate))
        }
        return samples
    }

    /// Total par jour (à midi du jour, pour être centré sur sa colonne).
    static func dailyTotals(_ items: [(date: Date, value: Double)], calendar: Calendar = .current) -> [Sample] {
        Dictionary(grouping: items) { calendar.startOfDay(for: $0.date) }
            .map { day, items in Sample(date: day.addingTimeInterval(12 * 3600), value: items.reduce(0) { $0 + $1.value }) }
            .filter { $0.value > 0 }
            .sorted { $0.date < $1.date }
    }

    static func dailyRanges(_ points: [GlucosePoint], calendar: Calendar = .current) -> [DayRange] {
        Dictionary(grouping: points) { calendar.startOfDay(for: $0.date) }
            .map { day, points in
                let values = points.map(\.value)
                return DayRange(day: day.addingTimeInterval(12 * 3600), average: values.reduce(0, +) / Double(values.count),
                                min: values.min() ?? 0, max: values.max() ?? 0)
            }
            .sorted { $0.day < $1.day }
    }

    /// Valeur « ronde » juste au-dessus du maximum, pour graduer l'échelle de droite (2, 5, 10, 20, 50…).
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let power = pow(10, floor(log10(value)))
        for step in [1.0, 2, 5, 10] where value <= step * power { return step * power }
        return 10 * power
    }
}

/// Graphique superposé : une courbe pour la glycémie, une pour l'insuline des bolus, une pour la basale, et des
/// bâtons pour les glucides, dans un seul cadre gradué dans le temps, avec sa légende.
/// Les unités diffèrent : l'échelle de gauche est celle de la glycémie, celle de droite celle de l'insuline ; la
/// basale (heure par heure) et les glucides ont leur propre hauteur, avec la valeur écrite sur la vue d'un jour.
struct TrendOverlayChart: View {
    let data: TrendOverlayData
    let settings: Settings

    static let glucoseColor = Theme.accent
    static let insulinColor = Color.blue
    static let basalColor = Color.purple
    static let carbsColor = Theme.carbs

    private var unit: GlucoseUnit { settings.glucoseUnit }
    private var showsValues: Bool { data.days == 1 }

    /// Haut de l'échelle de glycémie.
    private var top: Double {
        let highest = (data.daily ? data.dailyGlucose.map(\.max) : data.glucose.map(\.value)).max() ?? 0
        return max(highest, settings.rangeHigh) * 1.15
    }

    /// Haut de l'échelle de droite (insuline, en U). Par jour, la basale la partage : même unité.
    private var insulinTop: Double {
        let values = data.insulin.map(\.value) + (data.daily ? data.basal.map(\.value) : [])
        return TrendOverlayData.niceCeiling(values.max() ?? 0)
    }

    /// Les courbes d'insuline occupent au plus la moitié basse du cadre, pour laisser la glycémie lisible.
    private var insulinScale: Double { top * 0.5 / insulinTop }
    private var basalScale: Double {
        data.daily ? insulinScale : top * 0.22 / max(data.basal.map(\.value).max() ?? 0, 0.05)
    }
    private var carbsScale: Double { top * 0.3 / max(data.carbs.map(\.value).max() ?? 0, 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Glycémie (\(unit.label))").font(.caption2).foregroundStyle(Self.glucoseColor)
                Spacer()
                Text(data.daily ? "Insuline (U par jour)" : "Insuline active (U)").font(.caption2).foregroundStyle(Self.insulinColor)
            }
            chart
            legend
        }
    }

    private var chart: some View {
        Chart {
            targetMarks
            carbMarks
            basalMarks
            insulinMarks
            glucoseMarks
            labelMarks
        }
        .chartXScale(domain: data.interval.start...data.interval.end)
        .chartYScale(domain: 0...top)
        .chartXAxis { xAxis }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine()
                AxisValueLabel().foregroundStyle(Self.glucoseColor)
            }
            // Échelle de droite : les unités d'insuline, replacées à la hauteur où la courbe les dessine.
            AxisMarks(position: .trailing, values: rightTicks) { value in
                AxisValueLabel { rightLabel(value.as(Double.self) ?? 0) }
            }
        }
        .frame(height: 300)
        .overlay {
            if data.glucose.isEmpty, data.dailyGlucose.isEmpty {
                Text("Aucune glycémie sur cette période").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ChartContentBuilder
    private var targetMarks: some ChartContent {
        RectangleMark(xStart: .value("Début", data.interval.start), xEnd: .value("Fin", data.interval.end),
                      yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
            .foregroundStyle(Theme.good.opacity(0.12))
        RuleMark(y: .value("Hypoglycémie", unit.hypoThreshold))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .foregroundStyle(Theme.danger.opacity(0.6))
    }

    /// Glucides : bâtons, derrière les courbes.
    @ChartContentBuilder
    private var carbMarks: some ChartContent {
        let width: CGFloat = data.daily ? 5 : (showsValues ? 8 : 4)
        let scale = carbsScale
        ForEach(data.carbs) { item in
            BarMark(x: .value("Date", item.date), yStart: .value("Zéro", 0.0), yEnd: .value("Glucides", item.value * scale),
                    width: .fixed(width))
                .foregroundStyle(Self.carbsColor.opacity(0.75))
        }
    }

    /// Basale : trait en pointillés (escalier heure par heure, total par jour sinon).
    @ChartContentBuilder
    private var basalMarks: some ChartContent {
        let scale = basalScale
        let method: InterpolationMethod = data.daily ? .linear : .stepEnd
        ForEach(data.basal) { item in
            LineMark(x: .value("Date", item.date), y: .value("Basale", item.value * scale), series: .value("Série", "basale"))
                .interpolationMethod(method)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(Self.basalColor)
        }
    }

    /// Insuline des bolus : insuline active (heure par heure) ou total du jour, et un triangle par bolus.
    @ChartContentBuilder
    private var insulinMarks: some ChartContent {
        let scale = insulinScale
        ForEach(data.insulin) { item in
            LineMark(x: .value("Date", item.date), y: .value("Insuline", item.value * scale), series: .value("Série", "insuline"))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .foregroundStyle(Self.insulinColor)
        }
        ForEach(data.boluses) { bolus in
            PointMark(x: .value("Bolus", bolus.date), y: .value("Bolus", bolus.value * scale))
                .symbol(.triangle)
                .symbolSize(showsValues ? 50 : 25)
                .foregroundStyle(Self.insulinColor)
        }
    }

    /// Chiffres de la vue d'un jour, dessinés en dernier pour qu'aucune courbe ne passe dessus : glucides à gauche
    /// de leur bâton, bolus à droite de leur triangle, débit de basale au-dessus de son trait.
    @ChartContentBuilder
    private var labelMarks: some ChartContent {
        let shown = showsValues
        ForEach(shown ? data.carbs : []) { item in
            PointMark(x: .value("Date", item.date), y: .value("Glucides", item.value * carbsScale))
                .symbolSize(0)
                .annotation(position: .topLeading, spacing: 3) {
                    valueLabel("\(item.value.fr(0)) g", color: Self.carbsColor).offset(x: -6)
                }
        }
        ForEach(shown ? data.boluses : []) { bolus in
            PointMark(x: .value("Bolus", bolus.date), y: .value("Bolus", bolus.value * insulinScale))
                .symbolSize(0)
                .annotation(position: .topTrailing, spacing: 3) {
                    valueLabel("\(bolus.value.fr(settings.bolusDigits)) U", color: Self.insulinColor).offset(x: 6)
                }
        }
        // Débit écrit à chaque changement (pas sur le dernier point, qui ne fait que finir le trait).
        ForEach(shown ? Array(data.basal.dropLast()) : []) { item in
            PointMark(x: .value("Date", item.date), y: .value("Basale", item.value * basalScale))
                .symbolSize(0)
                .annotation(position: .top, alignment: .leading, spacing: 4) {
                    valueLabel("\(item.value.fr(2)) U/h", color: Self.basalColor)
                }
        }
    }

    /// Chiffre écrit sur le graphique : gras, dans la couleur de sa courbe, sur un fond clair pour qu'aucun trait
    /// ne le traverse.
    private func valueLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
    }

    /// Glycémie, par-dessus tout.
    @ChartContentBuilder
    private var glucoseMarks: some ChartContent {
        let hypo = unit.hypoThreshold
        ForEach(data.dailyGlucose) { day in
            RuleMark(x: .value("Jour", day.day), yStart: .value("Min", day.min), yEnd: .value("Max", day.max))
                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                .foregroundStyle(Self.glucoseColor.opacity(0.25))
            LineMark(x: .value("Jour", day.day), y: .value("Glycémie", day.average), series: .value("Série", "glycémie"))
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .foregroundStyle(Self.glucoseColor)
            PointMark(x: .value("Jour", day.day), y: .value("Glycémie", day.average))
                .symbolSize(20)
                .foregroundStyle(day.min < hypo ? Theme.danger : Self.glucoseColor)
        }
        ForEach(data.glucose.filter(\.isSensor)) { point in
            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value), series: .value("Série", "glycémie"))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .foregroundStyle(Self.glucoseColor)
        }
        ForEach(data.glucose.filter { !$0.isSensor }) { point in
            PointMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value))
                .symbolSize(showsValues ? 50 : 25)
                .foregroundStyle(point.value < hypo ? Theme.danger : Self.glucoseColor)
        }
    }

    /// Hauteurs, sur l'échelle de la glycémie, où s'écrivent 0, la moitié et le haut de l'échelle d'insuline.
    private var rightTicks: [Double] {
        [0, 0.5, 1].map { $0 * insulinTop * insulinScale }
    }

    private func rightLabel(_ position: Double) -> some View {
        Text((position / insulinScale).fr(insulinTop < 5 ? 1 : 0)).foregroundStyle(Self.insulinColor)
    }

    /// Heures sur un jour, jours ensuite : le temps est toujours gradué.
    @AxisContentBuilder
    private var xAxis: some AxisContent {
        switch data.days {
        case 1:
            AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.hour())
            }
        case 2...7:
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.weekday(.abbreviated).day())
            }
        case 8...14:
            AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
            }
        case 15...31:
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        default:
            AxisMarks(values: .stride(by: .day, count: 21)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 5) {
            legendRow(line(Self.glucoseColor, width: 2.5),
                      data.daily ? "Glycémie moyenne du jour (trait clair : de la plus basse à la plus haute) — échelle de gauche"
                                 : "Glycémie (capteur ; points : saisies au doigt) — échelle de gauche")
            legendRow(line(Self.insulinColor, width: 2),
                      data.daily ? "Bolus : total du jour — échelle de droite"
                                 : "Insuline active des bolus : monte à chaque bolus (triangle), puis s'épuise — échelle de droite")
            legendRow(line(Self.basalColor, width: 1.5, dash: [4, 3]),
                      data.daily ? "Basale : total du jour — échelle de droite"
                                 : "Basale : débit en U/h, une marche à chaque changement" + (showsValues ? " (valeur écrite)" : ""))
            legendRow(RoundedRectangle(cornerRadius: 1).fill(Self.carbsColor.opacity(0.75)).frame(width: 6, height: 14).frame(width: 22),
                      data.daily ? "Bâtons : glucides du jour" : "Bâtons : glucides de chaque repas" + (showsValues ? " (grammes écrits)" : ""))
            legendRow(RoundedRectangle(cornerRadius: 2).fill(Theme.good.opacity(0.25)).frame(width: 22, height: 10),
                      "Bande verte : plage cible. Trait rouge : seuil d'hypoglycémie")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendRow(_ symbol: some View, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            symbol.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ color: Color, width: Double, dash: [CGFloat] = []) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 5))
            path.addLine(to: CGPoint(x: 22, y: 5))
        }
        .stroke(color, style: StrokeStyle(lineWidth: width, dash: dash))
        .frame(width: 22, height: 10)
    }
}
