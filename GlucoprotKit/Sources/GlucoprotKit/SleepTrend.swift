import Charts
import SwiftUI

/// Suivi › Sommeil (myAir) : heures de masque nuit par nuit (trait à 4 h, seuil d'observance), IAH de chaque nuit,
/// et les moyennes de la période. Nuits gardées dans les données (`Store.sleepNights`), donc l'historique reste.
struct SleepTrend: View {
    @Environment(Store.self) private var store
    @State private var period = Period.month
    @State private var anchor = Date.now

    enum Period: String, CaseIterable, Identifiable {
        case week, month, year

        var id: String { rawValue }
        var label: String {
            switch self {
            case .week: "Semaine"
            case .month: "Mois"
            case .year: "Année"
            }
        }
        var component: Calendar.Component {
            switch self {
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }
    }

    private struct Night: Identifiable {
        let day: Date
        let hours: Double?
        let ahi: Double?
        var id: Date { day }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .week:
            let end = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated)))"
        case .month: return anchor.formatted(.dateTime.month(.wide).year()).capitalized
        case .year: return anchor.formatted(.dateTime.year())
        }
    }

    private var nights: [Night] {
        store.sleepNights.compactMap { night in
            guard let day = night.day(calendar), interval.contains(day) else { return nil }
            return Night(day: day, hours: night.totalUsage.map { $0 / 60 }, ahi: night.ahi)
        }
    }

    var body: some View {
        let nights = nights
        let stats = SleepStats.make(nights: store.sleepNights, in: interval, calendar: calendar)
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                if let stats {
                    tiles(stats)
                }
                Text("Heures de masque").font(.caption.bold()).foregroundStyle(.secondary)
                Chart {
                    RuleMark(y: .value("Seuil", SleepStats.compliantMinutes / 60))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .annotation(position: .top, alignment: .trailing) {
                            Text("4 h").font(.caption2).foregroundStyle(.orange)
                        }
                    ForEach(nights) { night in
                        if let hours = night.hours {
                            BarMark(x: .value("Nuit", night.day, unit: .day), y: .value("Heures", hours))
                                .foregroundStyle(hours * 60 >= SleepStats.compliantMinutes ? Theme.accent : Theme.warning)
                        }
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis { xAxis }
                .chartYAxisLabel("h")
                .frame(height: 180)
                .overlay {
                    if nights.isEmpty {
                        Text("Aucune nuit sur cette période").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Text("IAH (apnées et hypopnées par heure)").font(.caption.bold()).foregroundStyle(.secondary)
                Chart {
                    RuleMark(y: .value("Seuil", 5))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("5").font(.caption2).foregroundStyle(.orange)
                        }
                    ForEach(nights) { night in
                        if let ahi = night.ahi {
                            PointMark(x: .value("Nuit", night.day, unit: .day), y: .value("IAH", ahi))
                                .foregroundStyle(ahi < 5 ? Theme.good : Theme.warning)
                                .symbolSize(period == .year ? 18 : 50)
                        }
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis { xAxis }
                .frame(height: 140)
            }
        Section {
            SleepPeriodNavigator(period: $period, title: title, canGoForward: !interval.contains(.now)) {
                anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor
            }

            card
            .padding(.vertical, 4)
        } header: {
            TrendExportHeader(rubric: .sleep) {
                TrendExportContent(
                    periodLabel: title, days: period == .week ? 7 : (period == .month ? 30 : 365), chart: AnyView(card),
                    table: TrendTable(headers: ["Nuit du", "Heures de masque", "IAH"],
                                      rows: nights.sorted { $0.day < $1.day }.map {
                                          [TrendCSV.day($0.day), $0.hours?.fr(1) ?? "", $0.ahi?.fr(1) ?? ""]
                                      }))
            } title: {
                Text("Sommeil (myAir)")
            }
        } footer: {
            Text("Une valeur par nuit, telle que myAir la résume. Les nuits sont gardées dans Gluciprote, même après une déconnexion de myAir. Seuils habituels : au moins 4 h de masque, IAH sous 5 ; ton pneumologue peut en fixer d'autres.")
        }
    }

    private func tiles(_ stats: SleepStats) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatTile(title: "Masque", value: stats.averageHours.map { MyAir.usageText(minutes: $0 * 60) } ?? "—",
                         detail: "en moyenne", foreground: Theme.accent, background: Theme.accentSoft)
                StatTile(title: "Nuits ≥ 4 h", value: "\(stats.compliantNights) / \(stats.nights)",
                         detail: "observance",
                         foreground: stats.compliantNights == stats.nights ? Theme.good : Theme.warning,
                         background: stats.compliantNights == stats.nights ? Theme.goodSoft : Theme.warningSoft)
            }
            HStack(spacing: 8) {
                StatTile(title: "IAH", value: stats.averageAHI.map { $0.fr(1) } ?? "—", detail: "en moyenne",
                         foreground: (stats.averageAHI ?? 0) < 5 ? Theme.good : Theme.warning,
                         background: (stats.averageAHI ?? 0) < 5 ? Theme.goodSoft : Theme.warningSoft)
                StatTile(title: "Score", value: stats.averageScore.map { $0.fr(0) } ?? "—",
                         detail: stats.averageLeak.map { "fuites \($0.fr(0)) %" } ?? "en moyenne",
                         foreground: Theme.neutral, background: Theme.neutralSoft)
            }
        }
    }

    @AxisContentBuilder
    private var xAxis: some AxisContent {
        switch period {
        case .week:
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.weekday(.narrow))
            }
        case .month:
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        case .year:
            AxisMarks(values: .stride(by: .month)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.narrow))
            }
        }
    }
}

/// Choix de la période et flèches, comme sur les autres cartes de Suivi.
private struct SleepPeriodNavigator: View {
    @Binding var period: SleepTrend.Period
    let title: String
    let canGoForward: Bool
    let move: (Int) -> Void

    var body: some View {
        Picker("Période", selection: $period) {
            ForEach(SleepTrend.Period.allCases) { Text($0.label).tag($0) }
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
