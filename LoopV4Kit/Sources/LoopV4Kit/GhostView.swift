import SwiftUI
import Charts

// Onglet Fantôme (tâche 8, spec § 11 bis) : ce que la boucle fermée simulée aurait fait, repas par repas, débrief
// du soir et réglages de l'algorithme. Affichage seulement : aucun bouton de cet écran ne peut envoyer d'insuline.
// Seules actions : demander le débrief à Claude, coller sa réponse, revenir à une version des réglages (fantôme).

public struct GhostView: View {
    @StateObject private var model: GhostViewModel
    private let initialSection: GhostSection?
    private let ownNavigation: Bool

    /// - Parameter ownNavigation: `false` quand l'écran est déjà dans une barre de navigation (onglet « Plus »).
    public init(model: @autoclosure @escaping () -> GhostViewModel = GhostViewModel(),
                initialSection: GhostSection? = nil, ownNavigation: Bool = true) {
        _model = StateObject(wrappedValue: model())
        self.initialSection = initialSection
        self.ownNavigation = ownNavigation
    }

    public var body: some View {
        if ownNavigation {
            NavigationStack { content }
        } else {
            content
        }
    }

    private var content: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        GhostHeader(model: model)
                        if !model.journalReadable {
                            Label("Journal du fantôme illisible pour l'instant (iPhone verrouillé depuis le démarrage ?).",
                                  systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        if let report = model.report {
                            TodaySection(report: report).id(GhostSection.today)
                            MealsSection(report: report).id(GhostSection.meals)
                        }
                        ActionsSection(actions: model.stats?.actions ?? [], timeZone: model.timeZone)
                        DebriefSection(model: model).id(GhostSection.debrief)
                        if let report = model.report {
                            DecisionsSection(report: report).id(GhostSection.decisions)
                        }
                        SettingsSection(model: model).id(GhostSection.settings)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background(GhostStyle.background)
                .refreshable { await model.reload() }
                .task {
                    await model.reload()
                    if let initialSection {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        proxy.scrollTo(initialSection, anchor: .top)
                    }
                }
            }
            .navigationTitle("Fantôme")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil },
                                                               set: { if !$0 { model.message = nil } })) {
                Button("OK", role: .cancel) {}
            }
    }
}

// MARK: - Style commun

enum GhostStyle {
    static let ghost = Color.purple
    static let real = Color.gray
    static var background: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
    static var card: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func dayTitle(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        f.dateFormat = "EEEE d MMMM"
        let text = f.string(from: date)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func n(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return MealReview.number(value)
    }

    static func units(_ value: Double?) -> String { value.map { n($0) + " U" } ?? "—" }

    static func signed(_ value: Double?, _ unit: String) -> String {
        guard let value, value.isFinite else { return "—" }
        return (value > 0 ? "+" : value < 0 ? "−" : "") + MealReview.number(abs(value)) + unit
    }

    static func moment(_ m: MealMoment) -> String {
        switch m {
        case .breakfast: return "Petit-déjeuner"
        case .morningSnack: return "Collation du matin"
        case .lunch: return "Déjeuner"
        case .afternoonSnack: return "Goûter"
        case .dinner: return "Dîner"
        case .eveningSnack: return "Collation du soir"
        }
    }
}

/// Carte de section : titre, icône, contenu.
struct GhostCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(GhostStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Étiquette courte (« historique insuffisant », « manqué »…).
struct GhostTag: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - En-tête

struct GhostHeader: View {
    @ObservedObject var model: GhostViewModel

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 4) {
                Label("Simulation : rien n'est injecté", systemImage: "eye")
                    .font(.subheadline.weight(.semibold))
                // Mode de boucle joué par le fantôme (choisi dans les réglages de Loop).
                let rules = GhostRules.rules(for: model.loopMode)
                GhostTag(text: rules.label, color: model.loopMode.tint.color)
                    .accessibilityLabel("Mode joué : " + rules.label)
                Text(rules.explanation)
                    .font(.caption)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(GhostStyle.ghost)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(GhostStyle.ghost.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Button { model.move(days: -1) } label: {
                    Image(systemName: "chevron.left").padding(8)
                }
                .accessibilityLabel("Jour précédent")
                Spacer()
                VStack(spacing: 2) {
                    Text(model.isToday ? "Aujourd'hui" : GhostStyle.dayTitle(model.day, model.timeZone))
                        .font(.headline)
                    if let label = model.report?.reconstructionLabel {
                        GhostTag(text: label, color: .orange)
                            .accessibilityLabel(label + " après coup, prévision estimée")
                    }
                }
                Spacer()
                Button { model.move(days: 1) } label: {
                    Image(systemName: "chevron.right").padding(8)
                }
                .disabled(!model.canGoForward)
                .accessibilityLabel("Jour suivant")
            }
            if let progress = model.reconstructionProgress {
                Label(progress, systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - (a) Aujourd'hui

struct TodaySection: View {
    let report: GhostDayReport

    var body: some View {
        GhostCard(title: "Insuline et glycémie", systemImage: "chart.xyaxis.line") {
            HStack(alignment: .top, spacing: 12) {
                total("Ce qui a été fait", report.comparison.realUnits, GhostStyle.real)
                total("Ce que la boucle fermée aurait fait, seule", report.comparison.ghostUnits, GhostStyle.ghost)
            }
            if report.comparison.validationsRequested > 0 {
                Text("Et \(report.comparison.validationsRequested) correction(s) de plus de 5 U qui auraient demandé "
                     + "une validation (non comptées).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if report.decisions.isEmpty {
                Text("Aucune décision du fantôme ce jour-là.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                GlucoseDayChart(report: report)
            }
        }
    }

    private func total(_ title: String, _ units: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(GhostStyle.units(units)).font(.title2.weight(.semibold)).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Glycémies sur 24 h, puis doses réelles (gris) et du fantôme (violet) sur le même axe des heures.
struct GlucoseDayChart: View {
    let report: GhostDayReport

    private var domain: ClosedRange<Date> {
        report.day...report.day.addingTimeInterval(86400)
    }

    private var hours: [Date] {
        stride(from: 0, through: 24, by: 6).map { report.day.addingTimeInterval(Double($0) * 3600) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                RuleMark(y: .value("Bas", 70)).foregroundStyle(.red.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                RuleMark(y: .value("Haut", 180)).foregroundStyle(.orange.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(Array(report.glucose.enumerated()), id: \.offset) { _, point in
                    LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.mgdl))
                        .foregroundStyle(.blue)
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: 40...max(300, (report.glucose.map(\.mgdl).max() ?? 0) + 20))
            .chartXAxis { hourAxis }
            .chartYAxis { AxisMarks(position: .leading, values: [70, 180, 250]) }
            .frame(height: 170)

            Chart {
                ForEach(Array(report.realDoses.enumerated()), id: \.offset) { _, dose in
                    BarMark(x: .value("Heure", dose.date, unit: .minute), y: .value("U", dose.units), width: 3)
                        .foregroundStyle(by: .value("Doses", "Doses réelles"))
                        .position(by: .value("Doses", "Doses réelles"))
                }
                ForEach(Array(report.ghostDoses.enumerated()), id: \.offset) { _, dose in
                    BarMark(x: .value("Heure", dose.date, unit: .minute), y: .value("U", dose.units), width: 3)
                        .foregroundStyle(by: .value("Doses", "Doses du fantôme"))
                        .position(by: .value("Doses", "Doses du fantôme"))
                }
            }
            .chartForegroundStyleScale(["Doses réelles": GhostStyle.real, "Doses du fantôme": GhostStyle.ghost])
            .chartXScale(domain: domain)
            .chartXAxis { hourAxis }
            .chartYAxis { AxisMarks(position: .leading) }
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 90)
        }
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: hours) { value in
            AxisGridLine()
            AxisValueLabel {
                if let date = value.as(Date.self) {
                    Text("\(SafeNumbers.text(date.timeIntervalSince(report.day) / 3600)) h")
                }
            }
        }
    }
}

// MARK: - (b) Repas

struct MealsSection: View {
    let report: GhostDayReport

    var body: some View {
        GhostCard(title: "Repas", systemImage: "fork.knife") {
            if report.meals.isEmpty {
                Text("Aucun repas prévu ni saisi ce jour-là.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(report.meals.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                MealRowView(row: row, timeZone: report.timeZone)
            }
        }
    }
}

struct MealRowView: View {
    let row: GhostMealRow
    let timeZone: TimeZone

    private func t(_ date: Date?) -> String { date.map { GhostStyle.time($0, timeZone) } ?? "—" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let forecast = row.forecast, let review = row.review {
                comparison(forecast, review)
                gaps(review)
                Text(sentence(review.analysis)).font(.subheadline).italic()
            } else if let meal = row.entered {
                Text("Repas saisi à \(t(meal.date)) (\(GhostStyle.n(meal.carbs)) g), ni prévu ni repéré par le fantôme.")
                    .font(.subheadline)
                Text("Doses réelles \(GhostStyle.units(row.realUnits)) ; données par le fantôme \(GhostStyle.units(row.ghostUnits)).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !row.blockers.isEmpty {
                Label("Bloqué : " + row.blockers.joined(separator: ", "), systemImage: "lock")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .foregroundStyle(row.insufficientHistory ? .secondary : .primary)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(GhostStyle.moment(row.forecast?.moment ?? row.entered?.moment ?? .lunch)).font(.subheadline.weight(.semibold))
            Text(t(row.forecast?.expectedStart ?? row.entered?.date)).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let f = row.forecast {
                GhostTag(text: f.anticipated ? "pré-bolus" : "montée repérée", color: GhostStyle.ghost)
            } else if row.blockers.contains(where: { $0.contains("petit-déjeuner manuel") }) {
                GhostTag(text: "manuel")
            } else {
                GhostTag(text: "manqué", color: .orange)
            }
            if row.insufficientHistory { GhostTag(text: "historique insuffisant") }
        }
    }

    private func comparison(_ f: MealForecast, _ r: MealReviewResult) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("")
                Text("Fantôme").font(.caption.weight(.semibold)).foregroundStyle(GhostStyle.ghost)
                Text("Réel").font(.caption.weight(.semibold))
            }
            line("Heure", "prévue " + t(f.expectedStart),
                 r.entered(t) ?? r.riseStart.map { "montée " + t($0) } ?? "—")
            line("Glucides", GhostStyle.n(f.estimatedCarbs) + " g estimés",
                 r.enteredCarbs.map { GhostStyle.n($0) + " g saisis" } ?? "non saisi")
            line("Donné", given(row.ghostDoses, total: r.ghostUnits), GhostStyle.units(r.realUnits))
            line("Prévu", doses(f.plannedDoses), "")
            if f.expectedGlucose.isEmpty {
                line("Glycémie", "prévision indisponible", "")
            } else {
                ForEach(r.checkpoints, id: \.minutes) { c in
                    line("+\(GhostStyle.n(c.minutes)) min", mgdl(c.expected), mgdl(c.actual))
                }
            }
        }
        .font(.caption)
    }

    private func line(_ label: String, _ planned: String, _ actual: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(planned)
            Text(actual)
        }
    }

    private func mgdl(_ v: Double?) -> String { v.map { GhostStyle.n($0.rounded()) } ?? "—" }

    /// Doses données : détaillées jusqu'à 3, sinon nombre, total et heures de la première et de la dernière.
    private func given(_ doses: [PlannedDose], total: Double) -> String {
        guard doses.count > 3, let first = doses.first, let last = doses.last else { return self.doses(doses) }
        return "\(doses.count) doses, \(GhostStyle.units(total)) (\(t(first.date)) → \(t(last.date)))"
    }

    private func doses(_ doses: [PlannedDose]) -> String {
        guard !doses.isEmpty else { return "aucune" }
        return doses.map { "\(GhostStyle.units($0.units)) à \(t($0.date))" }.joined(separator: ", ")
    }

    private func gaps(_ r: MealReviewResult) -> some View {
        var parts: [String] = []
        if let d = r.startDelayMinutes { parts.append("heure " + GhostStyle.signed(d.rounded(), " min")) }
        if let c = r.carbError { parts.append("glucides " + GhostStyle.signed(c, " g")) }
        if let p = r.peakError { parts.append("pic " + GhostStyle.signed(p, " mg/dL")) }
        if let low = r.lowestAfter, low < 70 { parts.append("plus bas \(GhostStyle.n(low))") }
        return Text("Écarts : " + (parts.isEmpty ? "—" : parts.joined(separator: " ; ")))
            .font(.caption.weight(.medium))
    }

    private func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst() + "."
    }
}

private extension MealReviewResult {
    /// Heure du repas saisi, si un repas a été saisi.
    func entered(_ format: (Date?) -> String) -> String? {
        guard enteredCarbs != nil, let actualStart else { return nil }
        return "saisi " + format(actualStart)
    }
}

// MARK: - Actions du jour

/// Actions de la boucle du jour (semi-fermée et fermée) : quoi, quand, combien et pourquoi.
struct ActionsSection: View {
    let actions: [LoopAction]
    let timeZone: TimeZone

    var body: some View {
        GhostCard(title: "Actions du jour", systemImage: "list.bullet.rectangle") {
            if actions.isEmpty {
                Text("Aucune action automatique aujourd'hui (boucle ouverte, ou rien à faire).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(actions) { action in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(LoopActions.time(action.date, timeZone)).font(.caption.monospacedDigit())
                        Text(action.summary).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(action.simulated ? "simulée" : "réelle")
                            .font(.caption2).foregroundStyle(action.simulated ? Color.secondary : Color.orange)
                    }
                    Text(action.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - (c) Débrief du soir

struct DebriefSection: View {
    @ObservedObject var model: GhostViewModel

    var body: some View {
        GhostCard(title: "Débrief du soir", systemImage: "moon.stars") {
            if let stats = model.stats { LocalStatsGrid(stats: stats) }
            Divider()
            Text("Analyse de l'IA").font(.subheadline.weight(.semibold))
            if let record = model.debrief {
                ClaudeDebriefView(record: record)
            } else {
                if let failed = model.debriefError, let error = failed.error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Text(model.isToday ? "Envoyée à l'IA après 22 h, avec la notification du soir."
                     : "Pas d'analyse de l'IA pour ce jour.")
                    .font(.caption).foregroundStyle(.secondary)
                actions
            }
            Divider()
            exportButton
        }
        #if os(iOS)
        .sheet(item: $model.exportedFile) { file in
            ShareSheet(items: [file.url])
        }
        #endif
    }

    /// Un fichier Markdown (prompt du débrief, données, consigne) à envoyer dans un chat, Fichiers, AirDrop, Mail…
    @ViewBuilder private var exportButton: some View {
        if model.exporting {
            ProgressView("Préparation du fichier…").font(.caption)
        } else {
            Button { Task { await model.exportForChat() } } label: {
                Label("Exporter pour un chat", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            Text("Un fichier avec le prompt du débrief et toutes les données du jour, à donner à ChatGPT, Claude… "
                 + "Aucune clé dedans, seulement le prénom.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        if model.sending {
            ProgressView("Analyse en cours…").font(.caption)
        } else if model.hasKey {
            Button { Task { await model.analyze() } } label: {
                Label("Analyser avec l'IA", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)
        } else {
            Text("Aucune clé d'IA (Claude ou OpenAI) dans Loop (Configuration › IA) : passe par le copier-coller.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { model.copyRequest() } label: {
                    Label("Copier le rapport et le prompt", systemImage: "doc.on.doc")
                }
                Button { Task { await model.pasteResponse() } } label: {
                    Label("Coller la réponse de l'IA", systemImage: "doc.on.clipboard")
                }
            }
            .buttonStyle(.bordered)
            .font(.caption)
        }
    }
}

/// Statistiques locales : jour et 7 derniers jours côte à côte.
struct LocalStatsGrid: View {
    let stats: DebriefStats

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("")
                Text("Jour").font(.caption.weight(.semibold))
                Text("7 jours").font(.caption.weight(.semibold))
            }
            row("Temps 70–180", pct(stats.today.timeInRange), pct(stats.week.timeInRange))
            row("Pic", GhostStyle.n(stats.today.peak), GhostStyle.n(stats.week.peak))
            row("Glycémies sous 70", "\(stats.today.lows)", "\(stats.week.lows)")
            row("Repas repérés / saisis", "\(stats.today.mealsDetected) / \(stats.today.mealsEntered)",
                "\(stats.week.mealsDetected) / \(stats.week.mealsEntered)")
            row("Détections sans repas saisi", "\(stats.today.falseDetections)", "\(stats.week.falseDetections)")
            row("Écart moyen du pic", GhostStyle.n(stats.today.meanAbsPeakError), GhostStyle.n(stats.week.meanAbsPeakError))
            row("Alertes repas", "\(stats.today.alerts)", "\(stats.week.alerts)")
            row("Insuline réelle", GhostStyle.units(stats.today.realUnits), GhostStyle.units(stats.week.realUnits))
            row("Insuline du fantôme", GhostStyle.units(stats.today.ghostUnits), GhostStyle.units(stats.week.ghostUnits))
        }
        .font(.caption)
    }

    private func pct(_ v: Double?) -> String { v.map { MealReview.number($0 * 100) + " %" } ?? "—" }

    private func row(_ label: String, _ day: String, _ week: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(day)
            Text(week)
        }
    }
}

struct ClaudeDebriefView: View {
    let record: DebriefRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(attributed(record.text)).font(.subheadline)
            if record.proposals.isEmpty {
                Text("Aucune correction proposée.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Corrections proposées").font(.caption.weight(.semibold))
                ForEach(record.proposals) { SettingsRecordRow(record: $0) }
            }
            Text(source).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var source: String {
        switch record.source {
        case .automatic: return "Envoyé à l'IA automatiquement après 22 h."
        case .manual: return "Demandé avec « Analyser avec l'IA »."
        case .pasted: return "Réponse collée à la main."
        }
    }

    private func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: - (d) Décisions

struct DecisionsSection: View {
    let report: GhostDayReport
    @State private var showAll = false

    var body: some View {
        GhostCard(title: "Décisions", systemImage: "list.bullet.rectangle") {
            locks
            proposals
            Divider()
            let shown = showAll ? report.decisions : report.notableDecisions
            HStack {
                Text(showAll ? "Toutes les décisions" : "Décisions marquantes").font(.subheadline.weight(.semibold))
                Spacer()
                Button(showAll ? "Marquantes" : "Toutes (\(report.decisions.count))") { showAll.toggle() }
                    .font(.caption)
            }
            if shown.isEmpty {
                Text("Rien de marquant : aucune dose, aucun repas, aucune alerte.").font(.caption).foregroundStyle(.secondary)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(shown, id: \.sequence) { DecisionRow(decision: $0, timeZone: report.timeZone) }
            }
        }
    }

    @ViewBuilder private var locks: some View {
        Text("Verrous (boucles où chacun était actif)").font(.subheadline.weight(.semibold))
        let counts = SafetyLock.allCases.compactMap { l in report.comparison.lockCounts[l].map { (l, $0) } }
        if counts.isEmpty {
            Text("Aucun verrou actif.").font(.caption).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                ForEach(counts, id: \.0) { lock, count in
                    GridRow {
                        Text(lock.rawValue).font(.caption.monospaced())
                        Text(GhostDayReport.lockLabel(lock).dropFirst(lock.rawValue.count + 1)).font(.caption)
                        Text("\(count)").font(.caption.monospacedDigit())
                    }
                }
            }
        }
    }

    @ViewBuilder private var proposals: some View {
        Text("Basales temporaires proposées").font(.subheadline.weight(.semibold))
        if report.proposals.isEmpty {
            Text("Aucune proposition.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(report.proposals) { row in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(GhostStyle.time(row.proposal.date, report.timeZone)).font(.caption.monospacedDigit())
                    Text(row.proposal.title).font(.caption.weight(.medium))
                    Spacer()
                    GhostTag(text: row.outcomeText, color: row.outcome == .applied ? .green
                             : row.outcome == .failed ? .red : .secondary)
                }
                Text(row.proposal.message).font(.caption2).foregroundStyle(.secondary)
                if let detail = row.detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

struct DecisionRow: View {
    let decision: GhostDecision
    let timeZone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(GhostStyle.time(decision.date, timeZone)).font(.caption.monospacedDigit())
                Text(decision.glucose.map { GhostStyle.n($0) + " mg/dL" } ?? "—").font(.caption)
                Spacer()
                if let mode = decision.loopMode, mode != .open {
                    GhostTag(text: mode.title.lowercased(), color: mode.tint.color)
                }
                if decision.totalUnits > 0 {
                    Text("fantôme " + GhostStyle.units(decision.totalUnits)).font(.caption.weight(.medium))
                        .foregroundStyle(GhostStyle.ghost)
                }
                if decision.proposedMealUnits > 0 {
                    Text("proposé " + GhostStyle.units(decision.proposedMealUnits)).font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
                if decision.realBolusUnits > 0 {
                    Text("réel " + GhostStyle.units(decision.realBolusUnits)).font(.caption).foregroundStyle(GhostStyle.real)
                }
            }
            Text(decision.reason).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - (e) Réglages de l'algorithme

struct SettingsSection: View {
    @ObservedObject var model: GhostViewModel
    @State private var rollbackTarget: Int?

    var body: some View {
        GhostCard(title: "Réglages de l'algorithme", systemImage: "slider.horizontal.3") {
            Text("Version \(model.settings.version) en vigueur pour le fantôme")
                .font(.subheadline.weight(.semibold))
            Text("Les corrections ne s'appliquent qu'au fantôme : rien n'est changé pour une injection.")
                .font(.caption).foregroundStyle(.secondary)
            values
            Divider()
            VacationsView(model: model)
            Divider()
            frozen
            Divider()
            historyView
        }
        .confirmationDialog("Revenir aux valeurs de la version \(rollbackTarget ?? 0) ?",
                            isPresented: Binding(get: { rollbackTarget != nil }, set: { if !$0 { rollbackTarget = nil } }),
                            titleVisibility: .visible) {
            Button("Revenir à la version \(rollbackTarget ?? 0)") {
                if let v = rollbackTarget { model.rollback(to: v) }
                rollbackTarget = nil
            }
            Button("Annuler", role: .cancel) { rollbackTarget = nil }
        } message: {
            Text("Une nouvelle version est créée avec ces valeurs, toujours dans les bornes. Fantôme seulement.")
        }
    }

    private var values: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(AlgorithmSettings.parameterNames, id: \.self) { name in
                GridRow {
                    Text(SettingsText.label(name)).font(.caption)
                    Text(SettingsText.value(name, model.settings.value(of: name))).font(.caption.weight(.medium))
                    Text(SettingsText.bounds(name)).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var frozen: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Sécurités gelées", systemImage: "lock.fill").font(.subheadline.weight(.semibold))
            Text("Jamais modifiées par le débrief ni par l'IA.").font(.caption).foregroundStyle(.secondary)
            ForEach(SettingsText.frozen, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lock").font(.caption2).foregroundStyle(.secondary)
                    Text(line).font(.caption)
                    Spacer(minLength: 4)
                    GhostTag(text: "gelée")
                }
            }
        }
    }

    @ViewBuilder private var historyView: some View {
        Text("Historique des corrections").font(.subheadline.weight(.semibold))
        if model.history.isEmpty {
            Text("Aucune correction pour l'instant : réglages d'origine (version 1).").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(model.history.reversed()) { SettingsRecordRow(record: $0) }
        let previous = model.versions.filter { $0.version != model.settings.version }
        if !previous.isEmpty {
            Text("Retour arrière").font(.subheadline.weight(.semibold)).padding(.top, 4)
            ForEach(previous.reversed(), id: \.version) { v in
                Button { rollbackTarget = v.version } label: {
                    Label("Revenir à la version \(v.version)", systemImage: "arrow.uturn.backward")
                }
                .font(.caption)
            }
        }
    }
}

/// Petit-déjeuner manuel : règle du week-end et périodes de vacances (modifiables tant qu'elles ne sont pas
/// terminées, gardées ensuite dans l'historique).
struct VacationsView: View {
    @ObservedObject var model: GhostViewModel
    @State private var editing: VacationPeriod?
    @State private var start = Date()
    @State private var end = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Petit-déjeuner manuel", systemImage: "sun.horizon").font(.subheadline.weight(.semibold))
            Text("Le samedi et le dimanche, et pendant les vacances, le petit-déjeuner n'est jamais automatique "
                 + "(ni pré-bolus ni fraction). Les autres repas restent automatiques.")
                .font(.caption).foregroundStyle(.secondary)
            let today = model.todayName
            let current = model.vacations.filter { $0.end >= today }
            let past = model.vacations.filter { $0.end < today }
            ForEach(current) { period in
                HStack {
                    Text(text(period)).font(.caption)
                    Spacer()
                    Button("Modifier") { open(period) }.font(.caption)
                    Button(role: .destructive) { model.removeVacation(period.id) } label: { Image(systemName: "trash") }
                        .font(.caption)
                }
            }
            Button { open(nil) } label: { Label("Ajouter des vacances", systemImage: "plus") }.font(.caption)
            if !past.isEmpty {
                Text("Vacances passées").font(.caption.weight(.semibold)).padding(.top, 2)
                ForEach(past.reversed()) { Text(text($0)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .sheet(item: $editing) { period in
            NavigationStack {
                Form {
                    DatePicker("Début", selection: $start, displayedComponents: .date)
                    DatePicker("Fin", selection: $end, in: start..., displayedComponents: .date)
                }
                .navigationTitle(model.vacations.contains { $0.id == period.id } ? "Modifier les vacances" : "Vacances")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Enregistrer") {
                            model.saveVacation(id: period.id, start: start, end: end)
                            editing = nil
                        }
                    }
                }
            }
            .environment(\.locale, Locale(identifier: "fr_FR"))
        }
    }

    private func open(_ period: VacationPeriod?) {
        start = period.flatMap { model.date(fromDay: $0.start) } ?? Date()
        end = period.flatMap { model.date(fromDay: $0.end) } ?? start
        editing = period ?? VacationPeriod(start: "", end: "")
    }

    private func text(_ p: VacationPeriod) -> String {
        guard let a = model.date(fromDay: p.start), let b = model.date(fromDay: p.end) else { return p.start + " – " + p.end }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = model.timeZone
        f.dateFormat = "d MMMM yyyy"
        return p.start == p.end ? "Le " + f.string(from: a) : "Du " + f.string(from: a) + " au " + f.string(from: b)
    }
}

/// Une proposition (ou un retour arrière) et son verdict.
struct SettingsRecordRow: View {
    let record: SettingsVersionRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: record.accepted ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(record.accepted ? .green : .red)
                Text(title).font(.caption.weight(.medium))
                Spacer()
                Text(date).font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(Array(record.changes.enumerated()), id: \.offset) { _, c in
                Text("\(SettingsText.label(c.parameter)) : \(SettingsText.value(c.parameter, c.from)) → "
                     + "\(SettingsText.value(c.parameter, c.to))" + (c.reason.isEmpty || record.origin == .rollback ? "" : " (\(c.reason))"))
                    .font(.caption2)
            }
            Text(record.verdict).font(.caption2).foregroundStyle(.secondary)
            if record.accepted && record.appliedToGhostOnly {
                Text("Appliquée au fantôme seulement.").font(.caption2).foregroundStyle(GhostStyle.ghost)
            }
        }
    }

    private var title: String {
        switch record.origin {
        case .claude:
            return record.accepted ? "Version \(record.settings.version) adoptée" : "Correction refusée"
        case .rollback:
            return "Retour à la version \(record.rollbackTarget ?? 0)" + (record.accepted ? " (version \(record.settings.version))" : "")
        }
    }

    private var date: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d MMM HH:mm"
        return f.string(from: record.date)
    }
}

/// Libellés des réglages et des sécurités gelées (valeurs lues dans les constantes du moteur).
enum SettingsText {
    static func label(_ name: String) -> String {
        switch name {
        case "riseSlope": return "Pente de montée, hors heures habituelles"
        case "riseSlopeInWindow": return "Pente de montée, aux heures habituelles"
        case "preBolusLead": return "Avance du pré-bolus"
        case "preBolusShare": return "Part du pré-bolus"
        case "totalShare": return "Part totale (fractions comprises)"
        case "carbPercentile": return "Centile des glucides estimés"
        default:
            if name.hasPrefix(AlgorithmSettings.offsetPrefix),
               let m = MealMoment(rawValue: String(name.dropFirst(AlgorithmSettings.offsetPrefix.count))) {
                return "Heure habituelle : " + GhostStyle.moment(m).lowercased()
            }
            return name + " (inconnu ou gelé)"
        }
    }

    static func value(_ name: String, _ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        switch name {
        case "riseSlope", "riseSlopeInWindow": return MealReview.number(v) + " mg/dL/min"
        case "preBolusLead": return MealReview.number(v) + " min"
        case "preBolusShare", "totalShare": return MealReview.number(v * 100) + " %"
        case "carbPercentile": return MealReview.number(v * 100) + "e centile"
        default:
            guard name.hasPrefix(AlgorithmSettings.offsetPrefix) else { return MealReview.number(v) }
            return v == 0 ? "0 min" : GhostStyle.signed(v, " min")
        }
    }

    static func bounds(_ name: String) -> String {
        guard let r = AlgorithmSettings.bounds[name] else { return "" }
        switch name {
        case "preBolusShare", "totalShare", "carbPercentile":
            return "\(MealReview.number(r.lowerBound * 100)) à \(MealReview.number(r.upperBound * 100)) %"
        case "riseSlope", "riseSlopeInWindow":
            return "\(MealReview.number(r.lowerBound)) à \(MealReview.number(r.upperBound))"
        case "preBolusLead":
            return "\(MealReview.number(r.lowerBound)) à \(MealReview.number(r.upperBound)) min"
        default:
            return "\(GhostStyle.signed(r.lowerBound, "")) à \(GhostStyle.signed(r.upperBound, "")) min"
        }
    }

    static var frozen: [String] {
        let n = MealReview.number
        return [
            "Verrous V1 à V10 (glycémie < \(n(SafetyLocks.lowGlucoseLimit)), prévision < \(n(SafetyLocks.lowPredictionLimit)), "
                + "baisse rapide, insuline active > \(n(SafetyLocks.highIOBLimit)) U, glycémie de plus de \(n(SafetyLocks.staleMinutes)) min, "
                + "capteur, pompe, activité, nuit, alcool \(n(SafetyLocks.alcoholHours)) h)",
            "Nuit 0 h – 6 h : aucune dose automatique",
            "Plancher anti-hypo sans repas : \(n(MealPlanner.noMealFloor)) mg/dL sur \(n(MealPlanner.noMealHours)) h",
            "Correction : \(n(CorrectionPolicy.maxPerDose)) U par dose, \(n(CorrectionPolicy.maxPerHour)) U par heure",
            "Repas : \(n(MealPlanner.maxPerDose)) U par dose, \(n(MealPlanner.maxPerHour)) U par heure ; "
                + "\(n(GhostEngine.maxPerLoop)) U par boucle",
            "Validation au-delà de \(n(CorrectionPolicy.validationLimit)) U",
            "Jamais plus de \(n(MealPlanner.maxTotalShare * 100)) % du bolus estimé",
            "\(MealHabits.minKnownMeals) repas connus avant de s'y fier",
            "Réglages du diabétologue : sensibilité, ratio, cible",
        ]
    }
}

#if os(iOS)
/// Feuille de partage d'iOS (Fichiers, AirDrop, Mail, ChatGPT, Claude…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
