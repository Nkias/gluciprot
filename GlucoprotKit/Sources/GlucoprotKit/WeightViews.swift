import Charts
import SwiftUI

/// Saisie d'une pesée : le dernier poids et la date du jour sont proposés. Une pesée du même jour est remplacée.
struct WeightEntrySheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Énergie active de Santé par jour, pour noter dans le journal le pointillé tel qu'il est affiché.
    var activeKcal: [Date: Double] = [:]
    @State private var kg: Double = 0
    @State private var date = Date.now

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NumberRow(title: "Poids", value: $kg, unit: "kg")
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                } footer: {
                    Text("Une seule pesée par jour : une nouvelle saisie le même jour remplace la précédente.")
                }
            }
            .navigationTitle("Saisir mon poids")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        store.recordWeight(kg, on: date, activeKcal: activeKcal)
                        dismiss()
                    }
                    .bold()
                    .disabled(kg <= 0)
                }
            }
            .onAppear {
                kg = WeightTrend.latest(store.weights)?.kg ?? store.settings.weightKg
            }
        }
    }
}

/// Liste des pesées, la plus récente en haut ; on en supprime une en balayant la ligne.
private struct WeightListView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let entries = store.weights.sorted { $0.date > $1.date }
        List {
            ForEach(entries) { entry in
                LabeledContent(entry.date.formatted(date: .long, time: .omitted), value: "\(entry.kg.fr(1)) kg")
            }
            .onDelete { offsets in
                store.deleteWeights(Set(offsets.map { entries[$0].id }))
            }
        }
        .themedList()
        .navigationTitle("Pesées")
        .overlay {
            if entries.isEmpty {
                Text("Aucune pesée").foregroundStyle(.secondary)
            }
        }
    }
}

/// Carte Poids de Suivi : courbe réelle (dernier poids reporté chaque jour), prévision en pointillé
/// qui repart de chaque pesée, prolongée sur 28 jours, et poids cible.
struct WeightTrendCard: View {
    @Environment(Store.self) private var store
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var reader = HealthActivity()
    /// Énergie active de Santé par jour, depuis 14 jours avant la première pesée. Gardée par Suivi, qui la
    /// passe à la feuille de saisie.
    @Binding var activeKcal: [Date: Double]
    /// Ouvre la feuille de saisie, attachée à la liste de Suivi : posée sur cette rubrique, elle serait
    /// présentée par chaque ligne à la fois et se refermerait aussitôt.
    @Binding var entering: Bool
    @State private var period = Period.month

    enum Period: String, CaseIterable, Identifiable {
        case week, twoWeeks, month, quarter, year

        var id: String { rawValue }

        var label: String {
            switch self {
            case .week: "1 sem."
            case .twoWeeks: "2 sem."
            case .month: "1 mois"
            case .quarter: "3 mois"
            case .year: "1 an"
            }
        }

        /// Jours affichés avant aujourd'hui.
        var days: Int {
            switch self {
            case .week: 7
            case .twoWeeks: 14
            case .month: 30
            case .quarter: 91
            case .year: 365
            }
        }

        /// Prolongement affiché : pas plus long que la période, pour que le passé reste lisible.
        var projectionDays: Int { min(days, WeightTrend.projectionDays) }

        /// Graduations de l'axe des jours.
        var axisStride: (component: Calendar.Component, count: Int) {
            switch self {
            case .week: (.day, 2)
            case .twoWeeks: (.day, 4)
            case .month: (.weekOfYear, 2)
            case .quarter: (.weekOfYear, 4)
            case .year: (.month, 1)
            }
        }
    }

    private var calendar: Calendar { .current }

    /// De la période choisie jusqu'à aujourd'hui, plus le prolongement (28 jours au plus).
    private var domain: ClosedRange<Date> {
        let today = calendar.startOfDay(for: .now)
        let start = calendar.date(byAdding: .day, value: -period.days, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: period.projectionDays + 1, to: today) ?? today
        return start...end
    }

    /// Période lue dans Santé : les 14 jours avant la première pesée servent à la moyenne du prolongement.
    private var activityInterval: DateInterval? {
        guard let first = store.weights.map(\.date).min() else { return nil }
        let start = calendar.date(byAdding: .day, value: -WeightTrend.averageDays, to: calendar.startOfDay(for: min(first, .now))) ?? first
        return DateInterval(start: start, end: max(start, .now))
    }

    var body: some View {
        let settings = store.settings
        let entries = store.weights
        let domain = domain
        let real = WeightTrend.carried(entries: entries, through: .now).filter { $0.day >= domain.lowerBound }
        let weighIns = entries.filter { $0.date >= domain.lowerBound }
        let segments = WeightTrend.forecast(entries: entries, meals: store.meals, settings: settings, activeKcal: activeKcal,
                                            goal: settings.energyNeeds?.goal ?? 0, now: .now)
        let projected = segments.last { $0.isProjection }?.points.last
        let target = settings.targetWeightKg > 0 ? settings.targetWeightKg : nil
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                if let last = WeightTrend.latest(entries) {
                    HStack(spacing: 8) {
                        StatTile(
                            title: "Dernière pesée",
                            value: "\(last.kg.fr(1)) kg",
                            detail: last.date.formatted(.dateTime.day().month(.abbreviated)),
                            foreground: Theme.accent,
                            background: Theme.accentSoft
                        )
                        if let projected {
                            StatTile(
                                title: "Dans 28 jours",
                                value: "\(projected.kg.fr(1)) kg",
                                detail: "prévision",
                                foreground: Theme.neutral,
                                background: Theme.neutralSoft
                            )
                        }
                    }
                }

                chart(real: real, weighIns: weighIns, segments: segments, target: target, domain: domain)
                    .frame(height: 220)
                    .overlay {
                        if entries.isEmpty {
                            Text("Aucune pesée pour l'instant")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        Section {
            Picker("Période", selection: $period) {
                ForEach(Period.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            card
            .padding(.vertical, 4)

            Button {
                entering = true
            } label: {
                Label("Saisir mon poids", systemImage: "scalemass")
            }
            NavigationLink("Pesées (\(entries.count))") { WeightListView() }
        } header: {
            TrendExportHeader(rubric: .weight) {
                TrendExportContent(
                    periodLabel: "\(period.label), jusqu'à aujourd'hui", days: period.days, chart: AnyView(card),
                    table: TrendTable(headers: ["Date et heure", "Poids (kg)"],
                                      rows: weighIns.sorted { $0.date < $1.date }.map { [TrendCSV.stamp($0.date), $0.kg.fr(1)] }))
            } title: {
                Text("Poids")
            }
        } footer: {
            Text("Trait plein : poids pesé, reporté chaque jour jusqu'à la pesée suivante. Pointillé : poids prévu par tes repas et tes calories dépensées (7 700 kcal = 1 kg), qui repart de chaque pesée, puis prolongé sur 28 jours avec la moyenne des 14 derniers jours. Un jour sans repas saisi compte ton objectif calorique. Trait vert : poids cible.")
        }
        // Relue au retour dans l'app, quand la lecture est activée ou autorisée, et à chaque nouvelle première pesée.
        .task(id: ReloadKey(start: activityInterval?.start, enabled: settings.readEnabled,
                            active: scenePhase == .active, requests: health?.accessRequests ?? 0)) {
            // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
            guard UIApplication.shared.applicationState != .background else { return }
            guard settings.readEnabled, let interval = activityInterval else {
                activeKcal = [:]
                return
            }
            activeKcal = await reader.dailyActiveKcal(in: interval)
        }
    }

    private struct ReloadKey: Equatable {
        var start: Date?
        var enabled: Bool
        var active: Bool
        var requests: Int
    }

    private func chart(real: [WeightTrend.WeightPoint], weighIns: [WeightEntry], segments: [WeightTrend.Segment],
                       target: Double?, domain: ClosedRange<Date>) -> some View {
        let forecast = segments.enumerated().flatMap { index, segment in
            segment.points.filter { domain.contains($0.day) }.map { (index, $0) }
        }
        let values = real.map(\.kg) + weighIns.map(\.kg) + forecast.map(\.1.kg) + (target.map { [$0] } ?? [])
        let low = ((values.min() ?? 60) - 1).rounded(.down)
        let high = ((values.max() ?? 80) + 1).rounded(.up)
        return Chart {
            if let target {
                RuleMark(y: .value("Poids cible", target))
                    .foregroundStyle(Theme.good)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("Cible \(target.fr(1)) kg").font(.caption2).foregroundStyle(Theme.good)
                    }
            }
            // Les segments se touchent (fin de l'un, début du suivant) : identifiés par leur rang.
            ForEach(Array(forecast.enumerated()), id: \.offset) { _, item in
                let (index, point) = item
                LineMark(
                    x: .value("Jour", point.day, unit: .day),
                    y: .value("Prévu", point.kg),
                    series: .value("Courbe", "prévision \(index)")
                )
                .foregroundStyle(Theme.muted)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
            ForEach(real, id: \.day) { point in
                LineMark(
                    x: .value("Jour", point.day, unit: .day),
                    y: .value("Poids", point.kg),
                    series: .value("Courbe", "réel")
                )
                .foregroundStyle(Theme.accent)
                .interpolationMethod(.stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            ForEach(weighIns) { entry in
                PointMark(
                    x: .value("Jour", calendar.startOfDay(for: entry.date), unit: .day),
                    y: .value("Poids", entry.kg)
                )
                .foregroundStyle(Theme.accent)
                .symbolSize(40)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: low...high)
        .chartXAxis {
            AxisMarks(values: .stride(by: period.axisStride.component, count: period.axisStride.count)) { _ in
                AxisGridLine()
                AxisValueLabel(format: period == .year ? .dateTime.month(.narrow) : .dateTime.day().month(.abbreviated))
            }
        }
        .chartYAxisLabel("kg")
    }
}
