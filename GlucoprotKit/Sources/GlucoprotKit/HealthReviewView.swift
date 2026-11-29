import SwiftUI
import Charts

/// Bilan de santé : ce qui s'améliore, ce qui se dégrade, puis chaque thème avec ses petites courbes.
struct HealthReviewView: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @State private var period: ReviewPeriod
    @State private var loaded: Loaded?

    init(period: ReviewPeriod = .standard) {
        _period = State(initialValue: period)
    }

    /// Tout ce que l'écran affiche, calculé hors du fil principal.
    private struct Loaded: @unchecked Sendable {
        let period: ReviewPeriod
        let result: HealthReviewResult
        let links: [ObservedLink]
        let longTerm: String?
        let inputs: ReviewInputs
        let now: Date

        var detail: ReviewContext { ReviewContext(period: period, inputs: inputs, now: now, label: result.label) }
    }

    var body: some View {
        List {
            Section {
                Picker("Période", selection: $period) {
                    ForEach(ReviewPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if let loaded, loaded.period == period {
                content(loaded)
            } else {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Calcul du bilan…").foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .themedList()
        .navigationTitle("Bilan de santé")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: period) { await compute() }
    }

    // MARK: Calcul

    private func compute() async {
        let inputs = ReviewInputs.current(store: store)
        let period = period
        let value = await Task.detached(priority: .userInitiated) { () -> Loaded in
            let now = Date.now
            let result = HealthReviewBuilder.review(period: period, inputs: inputs, now: now)
            let links = ObservedLinks.links(inputs: inputs, interval: period.interval(now: now))
            let longTerm = ObservedLinks.longTerm(inputs: inputs, period: period, now: now)
            return Loaded(period: period, result: result, links: links, longTerm: longTerm, inputs: inputs, now: now)
        }.value
        guard !Task.isCancelled else { return }
        loaded = value
    }

    // MARK: Contenu

    @ViewBuilder
    private func content(_ loaded: Loaded) -> some View {
        let result = loaded.result
        if result.themes.isEmpty {
            healthAlertsSection()
            Section {
                Text("Pas encore assez de données pour un bilan.").foregroundStyle(Theme.muted)
            }
        } else {
            headerSection("Ce qui s'améliore", items: result.improving, color: Theme.good, loaded)
            headerSection("Ce qui se dégrade", items: result.worsening, color: Theme.warning, loaded)
            if result.watch.isEmpty {
                healthAlertsSection()
            } else {
                watchSection(result.watch, loaded)
            }

            ForEach(result.themes, id: \.theme) { entry in
                Section(entry.theme.title) {
                    ForEach(entry.items) { item in
                        NavigationLink {
                            ConstantDetailView(item: item, loaded: loaded.detail)
                        } label: {
                            ConstantRow(item: item, loaded: loaded.detail)
                        }
                    }
                }
            }

            linksSection(loaded)

            Section {
                NavigationLink {
                    AnalysisActionsView { [result, loaded] in
                        AnalysisBuilder.make(review: result, links: loaded.links, inputs: loaded.inputs, now: loaded.now)
                    }
                } label: {
                    Label("Demander à l'IA", systemImage: "sparkles").font(.headline)
                }
                NavigationLink {
                    MedicalReportView(initialPeriod: period.reportPeriod)
                } label: {
                    Label("Rapport pour l'équipe médicale", systemImage: "doc.text.fill").font(.headline)
                }
            }
        }
    }

    /// Alertes santé en cours : en tête de « À surveiller », même sans autre ligne.
    @ViewBuilder
    private func healthAlertsSection() -> some View {
        let alerts = monitor.active.filter(\.isHealth)
        if !alerts.isEmpty {
            Section {
                ForEach(alerts) { healthAlertRow($0) }
            } header: {
                Text("À surveiller").foregroundStyle(Theme.muted)
            }
        }
    }

    /// « À surveiller » : alertes santé d'abord, puis les constantes à suivre.
    private func watchSection(_ items: [ConstantReview], _ loaded: Loaded) -> some View {
        Section {
            ForEach(monitor.active.filter(\.isHealth)) { healthAlertRow($0) }
            ForEach(items) { item in
                NavigationLink {
                    ConstantDetailView(item: item, loaded: loaded.detail)
                } label: {
                    Text(HealthReviewBuilder.sentence(item, label: loaded.result.label, settings: store.settings))
                        .font(.subheadline)
                }
            }
        } header: {
            Text("À surveiller").foregroundStyle(Theme.muted)
        }
    }

    private func healthAlertRow(_ alert: ForecastAlert) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).font(.subheadline.bold())
                Text(alert.message).font(.caption).foregroundStyle(Theme.muted)
            }
        } icon: {
            Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.danger)
        }
    }

    @ViewBuilder
    private func headerSection(_ title: String, items: [ConstantReview], color: Color, _ loaded: Loaded) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    NavigationLink {
                        ConstantDetailView(item: item, loaded: loaded.detail)
                    } label: {
                        Text(HealthReviewBuilder.sentence(item, label: loaded.result.label, settings: store.settings))
                            .font(.subheadline)
                    }
                }
            } header: {
                Text(title).foregroundStyle(color)
            }
        }
    }

    @ViewBuilder
    private func linksSection(_ loaded: Loaded) -> some View {
        if loaded.longTerm != nil || !loaded.links.isEmpty {
            Section {
                if let longTerm = loaded.longTerm {
                    Text(longTerm).font(.subheadline)
                }
                ForEach(loaded.links.prefix(ObservedLinks.shownCount)) { link in
                    LinkRow(link: link, settings: store.settings)
                }
                if loaded.links.count > ObservedLinks.shownCount {
                    NavigationLink("Voir tout") {
                        List {
                            Section {
                                ForEach(loaded.links) { LinkRow(link: $0, settings: store.settings) }
                            }
                        }
                        .themedList()
                        .navigationTitle("Liens observés")
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
            } header: {
                Text("Liens observés")
            }
        }
    }
}

private extension ReviewPeriod {
    /// Même durée pour le rapport pour l'équipe médicale.
    var reportPeriod: ReportPeriod {
        switch self {
        case .month: .month
        case .quarter: .quarter
        case .halfYear: .halfYear
        case .year: .year
        }
    }
}

/// Ce dont une ligne ou un détail a besoin en plus de la constante.
fileprivate struct ReviewContext {
    let period: ReviewPeriod
    let inputs: ReviewInputs
    let now: Date
    let label: String
}

// MARK: - Lignes

private extension ConstantReview {
    /// Sans assez de jours avec la mesure, ni courbe ni valeur (un « 0 % » trompeur) : règle commune à la ligne et au détail.
    var hasEnoughData: Bool {
        (current?.coverage ?? 0) >= ReviewRules.minimumCoverage && !series.isEmpty
    }

    /// Valeur de la période précédente, nil si elle n'a pas assez de jours avec la mesure : règle commune à la ligne et au détail.
    var previousText: String? {
        guard let previous, previous.coverage >= ReviewRules.minimumCoverage else { return nil }
        return valueText(previous, constant)
    }
}

private struct LinkRow: View {
    let link: ObservedLink
    let settings: Settings

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(link.sentence(settings: settings)).font(.subheadline)
            Text(ObservedLinks.caution).font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 2)
    }
}

/// Couleur de la tendance : vert amélioration, orange dégradation, gris sinon.
private func trendColor(_ trend: Trend) -> Color {
    switch trend {
    case .improving: Theme.good
    case .worsening: Theme.warning
    case .stable, .notEnoughData: Theme.muted
    }
}

/// Valeur d'une période avec son unité (tension : systolique/diastolique).
private func valueText(_ summary: Summary, _ c: Constant) -> String {
    let unit = c.unit.isEmpty ? "" : (c.unit == "%" ? " %" : " \(c.unit)")
    if c == .bloodPressure, let diastolic = summary.secondary {
        return "\(summary.value.fr(0))/\(diastolic.fr(0)) \(c.unit)"
    }
    if c == .wristTemperature {
        return "écart \(summary.value >= 0 ? "+" : "−")\(abs(summary.value).fr(1)) °C"
    }
    return "\(summary.value.fr(c.digits))\(unit)"
}

/// Repère affiché en entier, jamais vide.
private func referenceText(_ c: Constant, settings: Settings) -> String? {
    let text = ReviewRules.reference(c, settings: settings).text.trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? nil : text
}

private struct Sparkline: View {
    let series: [SeriesPoint]
    let color: Color
    var height: CGFloat = 28

    var body: some View {
        Chart(series, id: \.start) { point in
            LineMark(x: .value("Date", point.start), y: .value("Valeur", point.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if series.count == 1 {
                PointMark(x: .value("Date", point.start), y: .value("Valeur", point.value)).foregroundStyle(color)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(width: 64, height: height)
    }
}

private struct ConstantRow: View {
    @Environment(Store.self) private var store
    let item: ConstantReview
    let loaded: ReviewContext

    var body: some View {
        let c = item.constant
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.label).font(.subheadline.weight(.semibold))
                comparison
                if let reference = referenceText(c, settings: store.settings) {
                    Text(reference).font(.caption2).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 4)
            if item.hasEnoughData {
                Sparkline(series: item.series, color: trendColor(item.trend))
            }
            if item.hasEnoughData, let current = item.current {
                Text(valueText(current, c))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 54, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var comparison: some View {
        if item.trend == .notEnoughData {
            Text("pas assez de données").font(.caption).foregroundStyle(Theme.muted)
        } else if let previous = item.previousText {
            Text("avant : \(previous)").font(.caption).foregroundStyle(trendColor(item.trend))
        }
        if item.constant == .wristTemperature,
           ReviewRules.wristTemperatureUnusual(loaded.inputs.vitals.days, now: loaded.now) {
            Text("inhabituel").font(.caption.weight(.semibold)).foregroundStyle(Theme.warning)
        }
    }
}

// MARK: - Détail d'une constante

private struct ConstantDetailView: View {
    @Environment(Store.self) private var store
    let item: ConstantReview
    let loaded: ReviewContext

    var body: some View {
        let c = item.constant
        List {
            if item.hasEnoughData {
                Section {
                    Chart(item.series, id: \.start) { point in
                        LineMark(x: .value("Date", point.start), y: .value("Valeur", point.value))
                            .foregroundStyle(trendColor(item.trend))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("Date", point.start), y: .value("Valeur", point.value))
                            .foregroundStyle(trendColor(item.trend))
                            .symbolSize(24)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 170)
                    .padding(.vertical, 6)
                } header: {
                    Text("Sur \(loaded.label)")
                } footer: {
                    Text(loaded.period.bucket == .weekOfYear ? "Moyenne par semaine." : "Moyenne par mois.")
                }
            }

            Section {
                row("Actuel", item.hasEnoughData ? item.current.map { valueText($0, c) } ?? "pas assez de données" : "pas assez de données")
                row("Précédent", item.previousText ?? "pas assez de données")
                if let reference = referenceText(c, settings: store.settings) {
                    row("Repère", reference)
                }
                HStack {
                    Text("Tendance")
                    Spacer()
                    Text(trendWords).foregroundStyle(trendColor(item.trend)).multilineTextAlignment(.trailing)
                }
                if c == .wristTemperature,
                   ReviewRules.wristTemperatureUnusual(loaded.inputs.vitals.days, now: loaded.now) {
                    row("Dernières nuits", "inhabituelles")
                }
            }

            if c == .sleep, let stages = HealthReviewBuilder.sleepStages(
                in: loaded.period.interval(now: loaded.now), inputs: loaded.inputs) {
                Section {
                    row("Profond", minutes(stages.deep))
                    row("Paradoxal (REM)", minutes(stages.rem))
                    row("Léger", minutes(stages.core))
                } header: {
                    Text("Phases du sommeil")
                } footer: {
                    Text("Moyenne par nuit sur la période.")
                }
            }
        }
        .themedList()
        .navigationTitle(c.label)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing)
        }
    }

    private var trendWords: String {
        switch item.trend {
        case .improving: "En amélioration"
        case .worsening: "En dégradation"
        case .stable: "Stable"
        case .notEnoughData: "Pas assez de données"
        }
    }

    private func minutes(_ value: Double) -> String {
        let total = Int(value.rounded())
        return "\(total / 60) h \(String(format: "%02d", total % 60))"
    }
}
