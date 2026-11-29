import Charts
import SwiftUI
import UIKit

/// Module « Export et présentation du Suivi » (demande du 21/11/2026) : ses écrans.
/// - `TrendExportHeader` : le bouton d'export posé dans l'en-tête de chaque carte de Suivi ;
/// - `TrendsPresentationRow` et `TrendsPresentationView` : la présentation d'ensemble, en haut de Suivi ;
/// - `trendExportHost()` : le seul point de branchement dans `TrendsView` (feuille de partage, étude par IA).
/// Déconnecté dans Configuration › Modules : aucun bouton, aucune ligne.

// MARK: Ce qu'une carte donne à exporter

/// Contenu d'une carte de Suivi, pris au moment de l'appui : ce qui est affiché, pas autre chose.
struct TrendExportContent {
    /// Période affichée, telle que la carte l'écrit (« 15 nov. – 21 nov. 2026 »).
    var periodLabel: String
    /// Jours affichés, pour choisir la période d'analyse la plus proche.
    var days: Int
    /// Chiffres, graphe et totaux de la carte, avec leurs données déjà chargées.
    var chart: AnyView
    /// Phrases à écrire sous le graphe dans le PDF (ce que l'image ne dit pas déjà).
    var sentences: [String] = []
    var table: TrendTable
}

/// Étude par IA demandée depuis Suivi.
struct TrendStudy: Identifiable, Hashable {
    let id = UUID()
    let topic: AnalysisTopic
    let period: AnalysisPeriod
    /// Texte de la présentation automatique, joint au contexte (export global seulement).
    var presentation: String?
}

struct TrendShareRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

enum TrendExportRoute {
    case share([URL])
    case failed
    case study(TrendStudy)
}

private struct TrendExportKey: EnvironmentKey {
    static let defaultValue: ((TrendExportRoute) -> Void)? = nil
}

extension EnvironmentValues {
    /// Posé par `trendExportHost()` : les cartes y envoient leurs demandes d'export.
    var trendExport: ((TrendExportRoute) -> Void)? {
        get { self[TrendExportKey.self] }
        set { self[TrendExportKey.self] = newValue }
    }
}

enum TrendPrivacy {
    private static let key = "trendsExport.privacyShown"
    static let message = "Ce fichier contient des données de santé. Une fois partagé, l'app n'en a plus la maîtrise."

    static var shown: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: Bouton d'une carte

/// En-tête d'une carte de Suivi : son titre d'origine, puis le bouton d'export si le module est connecté.
struct TrendExportHeader<Title: View>: View {
    let rubric: TrendRubric
    let content: () -> TrendExportContent
    @ViewBuilder let title: () -> Title

    var body: some View {
        HStack(alignment: .center) {
            title()
            Spacer(minLength: 8)
            TrendExportMenu(rubric: rubric, content: content)
        }
    }
}

/// Menu partage d'une carte : PDF de la rubrique, données en CSV, étude par IA.
struct TrendExportMenu: View {
    let rubric: TrendRubric
    let content: () -> TrendExportContent

    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @Environment(\.trendExport) private var route
    @AppStorage(AppModule.trendsExport.key) private var connected = true

    var body: some View {
        if connected, let route {
            Menu {
                Button { route(pdf()) } label: { Label("PDF de la rubrique", systemImage: "doc.richtext") }
                Button { route(csv()) } label: { Label("Données (CSV)", systemImage: "tablecells") }
                Button { route(study()) } label: { Label("Étudier avec une IA", systemImage: "sparkles") }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.body)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 28)
                    .contentShape(Rectangle())
            }
            .textCase(nil)
            .accessibilityLabel("Exporter \(rubric.title)")
            #if DEBUG
            // Capture `-GluciproteExport pdf-<rubrique>` (simulateur) : fabrique le PDF de la carte une fois ses données chargées.
            .task {
                guard UserDefaults.standard.string(forKey: "GluciproteExport") == "pdf-\(rubric.rawValue)" else { return }
                try? await Task.sleep(for: .seconds(3))
                route(pdf())
            }
            #endif
        }
    }

    private func pdf() -> TrendExportRoute {
        let content = content()
        // Le graphe est redessiné hors écran : il lui faut les mêmes données que la carte.
        let chart = content.chart.environment(store).environment(\.loopBridge, loop)
        let image = TrendsPDF.snapshot(chart)
        let url = TrendsPDF.rubricPage(rubric: rubric, firstName: store.settings.firstName, periodLabel: content.periodLabel,
                                       chart: image, sentences: content.sentences)
        return url.map { .share([$0]) } ?? .failed
    }

    private func csv() -> TrendExportRoute {
        let content = content()
        let url = TrendCSV.write(TrendCSV.make(content.table), stem: rubric.fileStem, end: .now)
        return url.map { .share([$0]) } ?? .failed
    }

    private func study() -> TrendExportRoute {
        .study(TrendStudy(topic: rubric.topic, period: TrendCSV.analysisPeriod(days: content().days)))
    }
}

// MARK: Branchement dans Suivi

extension View {
    /// À poser une seule fois, sur la liste de Suivi : reçoit les demandes des cartes.
    func trendExportHost() -> some View { modifier(TrendExportHost()) }

    /// Partage de fichiers, avec le rappel de confidentialité la première fois.
    func trendShare(_ pending: Binding<TrendShareRequest?>, failed: Binding<Bool>) -> some View {
        modifier(TrendShareModifier(pending: pending, failed: failed))
    }

    /// Ouvre l'écran « Demander à l'IA / Préparer pour une autre IA » déjà utilisé par Analyse.
    func trendStudyDestination(_ study: Binding<TrendStudy?>) -> some View {
        modifier(TrendStudyModifier(study: study))
    }
}

private struct TrendExportHost: ViewModifier {
    @State private var pending: TrendShareRequest?
    @State private var failed = false
    @State private var study: TrendStudy?

    func body(content: Content) -> some View {
        content
            .environment(\.trendExport) { route in
                switch route {
                case .share(let urls): pending = TrendShareRequest(urls: urls)
                case .failed: failed = true
                case .study(let request): study = request
                }
            }
            .trendShare($pending, failed: $failed)
            .trendStudyDestination($study)
    }
}

private struct TrendStudyModifier: ViewModifier {
    @Binding var study: TrendStudy?
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content.navigationDestination(item: $study) { request in
            AnalysisActionsView {
                AnalysisBuilder.make(topic: request.topic, period: request.period, day: .now, store: store,
                                     vitals: HealthVitals.shared.cache,
                                     present: HealthVitals.shared.present(settings: store.settings),
                                     presentation: request.presentation)
            }
        }
    }
}

private struct TrendShareModifier: ViewModifier {
    @Binding var pending: TrendShareRequest?
    @Binding var failed: Bool
    @State private var sharing: TrendShareRequest?
    @State private var askingPrivacy = false

    func body(content: Content) -> some View {
        content
            .onChange(of: pending?.id) { _, id in
                guard id != nil else { return }
                if TrendPrivacy.shown { present() } else { askingPrivacy = true }
            }
            .alert("Données de santé", isPresented: $askingPrivacy) {
                Button("Continuer") {
                    TrendPrivacy.shown = true
                    present()
                }
                Button("Annuler", role: .cancel) { pending = nil }
            } message: {
                Text(TrendPrivacy.message)
            }
            .alert("L'export n'a pas pu être créé.", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
            .sheet(item: $sharing) { TrendShareSheet(urls: $0.urls) }
    }

    /// Laisse le menu ou l'alerte se refermer avant d'ouvrir la feuille de partage.
    private func present() {
        guard let request = pending else { return }
        pending = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            sharing = request
        }
    }
}

/// Feuille de partage d'iOS : rien n'est envoyé par l'app elle-même.
private struct TrendShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: Insuline de la période

/// Bolus et basale d'une période : même règle pour la carte Glycémie et pour la présentation.
@MainActor
enum InsulinSource {
    static func deliveries(store: Store, loop: GlucoprotLoopBridge?, interval: DateInterval) async -> [InsulinDelivery] {
        // Bolus enregistrés dans Glucoprot (dose injectée, modifiable dans Journée).
        let mealBoluses = store.meals
            .filter { $0.bolus > 0 && interval.contains($0.date) }
            .map { InsulinDelivery(kind: .bolus, start: $0.date, end: $0.date, units: $0.bolus, unitsPerHour: 0) }
        // Basale du profil saisi, corrigée par les basales temporaires et les suspensions.
        let manualBasal = store.basalDeliveries(in: interval)
        guard let loop else { return manualBasal + mealBoluses }
        let fromLoop = await loop.insulinDeliveries(start: interval.start, end: interval.end)
        let loopBasal = fromLoop.filter { $0.kind == .basal }
        // Pompe connectée : Loop connaît chaque bolus. Sinon, nos bolus et la basale de Loop
        // (ou celle du profil saisi si Loop n'en a pas).
        return loop.isPumpConfigured ? fromLoop : (loopBasal.isEmpty ? manualBasal : loopBasal) + mealBoluses
    }
}

// MARK: Présentation

/// Ligne en haut de Suivi ; absente si le module est déconnecté.
struct TrendsPresentationRow: View {
    @AppStorage(AppModule.trendsExport.key) private var connected = true

    var body: some View {
        if connected {
            Section {
                NavigationLink {
                    TrendsPresentationView()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Présentation et export").font(.headline)
                            Text("Lecture d'ensemble, recoupements, PDF et étude par IA")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                    } icon: {
                        Image(systemName: "doc.text.magnifyingglass").foregroundStyle(Theme.accent)
                    }
                }
            }
        }
    }
}

/// Présentation automatique du Suivi : des faits et des chiffres, sans IA et sans avis médical.
struct TrendsPresentationView: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @State private var period = PresentationPeriod.week
    @State private var end = Date.now
    @State private var presentation: Presentation?
    @State private var pending: TrendShareRequest?
    @State private var failed = false
    @State private var study: TrendStudy?

    private struct Query: Hashable {
        let period: PresentationPeriod
        let day: Date
        let readings: Int
        let meals: Int
    }

    /// Résultat du calcul fait hors du fil principal.
    private struct Box: @unchecked Sendable { let value: Presentation }

    var body: some View {
        List {
            Section {
                Picker("Période", selection: $period) {
                    ForEach(PresentationPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                DatePicker("Jusqu'au", selection: $end, in: ...Date.now, displayedComponents: .date)
            } footer: {
                Text("Calculée par l'app à partir des données enregistrées : des faits et des chiffres, comparés à la période précédente. Ce n'est pas un avis médical.")
            }

            if let presentation, presentation.period == period {
                sections(presentation)
            } else {
                Section { ProgressView("Préparation…").frame(maxWidth: .infinity) }
            }
        }
        .themedList()
        .navigationTitle("Présentation")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Query(period: period, day: Calendar.current.startOfDay(for: end),
                        readings: store.glucoseReadings.count, meals: store.meals.count)) {
            await load()
        }
        .trendShare($pending, failed: $failed)
        .trendStudyDestination($study)
    }

    @ViewBuilder
    private func sections(_ p: Presentation) -> some View {
        Section("En bref") {
            ForEach(p.summary, id: \.self) { Text($0).font(.subheadline) }
        }
        ForEach(p.sections) { section in
            Section(section.title) {
                if section.series.count > 1 {
                    MiniChart(points: section.series, label: section.seriesLabel, height: 90, axisFont: .caption2)
                        .padding(.vertical, 4)
                }
                ForEach(section.figures) { figure in
                    HStack(alignment: .firstTextBaseline) {
                        Text(figure.label).font(.subheadline)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(figure.value).font(.subheadline.weight(.semibold))
                            if let previous = figure.previous {
                                Text("avant : \(previous)").font(.caption2).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                ForEach(section.sentences.dropFirst(), id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.muted) }
            }
        }
        Section {
            if let note = p.linksEmptyNote {
                Text(note).font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                ForEach(p.linkSentences, id: \.self) { Text($0).font(.subheadline) }
            }
        } header: {
            Text("Recoupements")
        } footer: {
            Text(p.linksEmptyNote == nil ? "\(p.linksLabel). \(ObservedLinks.caution)" : "\(p.linksLabel).")
        }
        if !p.missing.isEmpty {
            Section("Sans donnée sur la période") {
                ForEach(p.missing, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.muted) }
            }
        }
        Section {
            Button {
                share(TrendsPDF.presentation(p, firstName: store.settings.firstName).map { [$0] })
            } label: {
                Label("Exporter en PDF", systemImage: "doc.richtext")
            }
            Button {
                let last = p.interval.end.addingTimeInterval(-1)
                let urls = p.sections.filter { !$0.table.rows.isEmpty }.compactMap {
                    TrendCSV.write(TrendCSV.make($0.table), stem: "presentation-\($0.kind.fileStem)", end: last)
                }
                share(urls.isEmpty ? nil : urls)
            } label: {
                Label("Exporter les données (CSV)", systemImage: "tablecells")
            }
            .disabled(p.sections.allSatisfy { $0.table.rows.isEmpty })
            Button {
                study = TrendStudy(topic: .all, period: period.analysis, presentation: PresentationBuilder.plainText(p))
            } label: {
                Label("Étudier avec une IA", systemImage: "sparkles")
            }
        } footer: {
            Text("L'étude par IA porte sur la même durée, terminée aujourd'hui. Rien n'est envoyé tant que tu n'appuies pas sur un bouton dans l'écran suivant.")
        }
    }

    private func share(_ urls: [URL]?) {
        if let urls { pending = TrendShareRequest(urls: urls) } else { failed = true }
    }

    private func load() async {
        let period = period, end = end
        let calendar = Calendar.current
        let inputs = ReviewInputs.current(store: store)
        let lipids = store.lipidResults
        let span = DateInterval(start: period.previous(end: end, calendar: calendar).start,
                                end: period.interval(end: end, calendar: calendar).end)
        let deliveries = store.settings.tracksGlucose
            ? await InsulinSource.deliveries(store: store, loop: loop, interval: span) : []
        // Trois mois de capteur, ce sont des dizaines de milliers de mesures : le calcul reste hors du fil principal.
        let box = await Task.detached(priority: .userInitiated) {
            Box(value: PresentationBuilder.make(inputs: inputs, deliveries: deliveries, lipids: lipids,
                                                period: period, end: end, calendar: calendar))
        }.value
        guard !Task.isCancelled else { return }
        presentation = box.value
        #if DEBUG
        // Capture `-GluciproteExport presentation` (simulateur) : écrit aussi le PDF, pour le relire sur le Mac.
        if UserDefaults.standard.string(forKey: "GluciproteExport") == "presentation" {
            _ = TrendsPDF.presentation(box.value, firstName: store.settings.firstName)
        }
        #endif
    }
}
