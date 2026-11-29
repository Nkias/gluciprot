import SwiftUI
import UIKit

/// Écran « Rapport pour l'équipe médicale » : période, prénom, aperçu, export en PDF (synthèse, graphiques,
/// annexes), rédaction par Claude (même PDF, précédé du texte rédigé) et fichier texte pour une autre IA.
struct MedicalReportView: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @State private var period: ReportPeriod
    @State private var preview: ReportPreview?
    @State private var answer: String?
    @State private var answerPDF: URL?
    @State private var error: String?
    @State private var asking = false
    /// Ce qui vient d'être copié (« consigne » ou « tout »), pour le confirmer à l'écran.
    @State private var copied: String?

    init(initialPeriod: ReportPeriod = .standard) {
        _period = State(initialValue: initialPeriod)
    }

    /// Ce qui relance le calcul : la période et le prénom.
    private struct Key: Equatable {
        let period: ReportPeriod
        let firstName: String
        let diabetesType: DiabetesType
        let pumpManagedBy: PumpManagement
    }

    var body: some View {
        @Bindable var store = store
        let hasKey = AIConfig.current(store.settings) != nil
        List {
            Section {
                Picker("Période", selection: $period) {
                    ForEach(ReportPeriod.allCases) { Text($0.shortLabel).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Période")
            }

            Section {
                TextField("Prénom (facultatif)", text: $store.settings.firstName)
                    .textContentType(.givenName)
                if store.settings.tracksGlucose {
                    Picker("Type de diabète", selection: $store.settings.diabetesType) {
                        ForEach(DiabetesType.allCases) { Text($0.label).tag($0) }
                    }
                    if loop?.pilotsRealPump != true {
                        Picker("Pompe gérée par", selection: $store.settings.pumpManagedBy) {
                            ForEach(PumpManagement.allCases) { Text($0.label).tag($0) }
                        }
                    }
                }
            } header: {
                Text("Identité")
            } footer: {
                Text(store.settings.tracksGlucose && store.settings.diabetesType == .unspecified
                     ? "Précise le type de diabète : sans lui, le rapport écrit « type non précisé ». Seul ton prénom figure dans le rapport : ni nom, ni e-mail, ni numéro d'appareil."
                     : "Seul ton prénom figure dans le rapport : ni nom, ni e-mail, ni numéro d'appareil.")
            }

            Section {
                if let preview {
                    ForEach(preview.sections, id: \.section) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: entry.included ? "checkmark.circle.fill" : "minus.circle")
                                .font(.title3)
                                .foregroundStyle(entry.included ? Theme.good : Theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.section.title).font(.headline)
                                Text(entry.detail).font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        .foregroundStyle(entry.included ? Color.primary : Theme.muted)
                    }
                } else {
                    ProgressView("Préparation du rapport…")
                }
            } header: {
                Text("Ce qui est inclus")
            }

            Section {
                if let preview, let pdf = preview.pdfURL {
                    ShareLink(item: pdf) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Exporter en PDF")
                                Text("Synthèse, graphiques et \(preview.annexCount) annexe\(preview.annexCount > 1 ? "s" : "")")
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                        } icon: {
                            Image(systemName: "doc.richtext")
                        }
                    }
                } else if preview != nil {
                    Label("Le PDF n'a pas pu être créé.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Button {
                    Task { await ask() }
                } label: {
                    if asking {
                        HStack { ProgressView(); Text("L'IA rédige… (1 à 3 min)") }
                    } else {
                        Label(answer == nil ? "Rédiger avec l'IA" : "Rédiger à nouveau", systemImage: "sparkles")
                    }
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                .disabled(asking || preview == nil || !hasKey)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Le PDF se lit sans IA : synthèse chiffrée, graphiques (profil par heure, glycémie et temps dans la cible, insuline, alimentation, poids, nuits) et tableaux détaillés en annexe.")
                    if !hasKey {
                        Text("Pour faire rédiger le rapport par l'IA, ajoute ta clé d'API dans Configuration › Intelligence artificielle.")
                    }
                }
            }

            if let answer {
                Section("Rapport rédigé par l'IA") {
                    if let answerPDF {
                        ShareLink(item: answerPDF) {
                            Label("Partager le rapport rédigé (PDF, avec graphiques et annexes)", systemImage: "square.and.arrow.up")
                        }
                    }
                    ForEach(Array(ReportText.lines(answer).enumerated()), id: \.offset) { _, line in
                        Text(line.text)
                            .font(line.heading > 0 ? .headline : line.table ? .system(size: 10, design: .monospaced) : .subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let preview {
                externalSection(preview)
            }
        }
        .themedList()
        .navigationTitle("Rapport pour l'équipe médicale")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Key(period: period, firstName: store.settings.firstName, diabetesType: store.settings.diabetesType,
                          pumpManagedBy: store.settings.pumpManagedBy)) {
            await refresh()
        }
        .onChange(of: period) {
            answer = nil
            answerPDF = nil
            error = nil
        }
    }

    /// Rédaction par une IA externe (ChatGPT, Gemini…) : fichiers à joindre, consigne à coller, ou tout en texte.
    @ViewBuilder
    private func externalSection(_ preview: ReportPreview) -> some View {
        let prompt = MedicalReport.externalPrompt(period: period, firstName: store.settings.firstName,
                                                  fileName: preview.externalURL.lastPathComponent,
                                                  pdfName: preview.pdfURL?.lastPathComponent)
        Section {
            ShareLink(items: [preview.externalURL] + (preview.pdfURL.map { [$0] } ?? [])) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("1. Envoyer les fichiers à l'IA")
                        Text(preview.pdfURL == nil ? "Données et consignes (.md)" : "Données et consignes (.md) + PDF avec graphiques")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                } icon: {
                    Image(systemName: "square.and.arrow.up.on.square")
                }
            }
            Button {
                UIPasteboard.general.string = prompt
                copied = "consigne"
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("2. Copier la consigne à coller")
                        Text(copied == "consigne" ? "Copiée : colle-la dans l'IA, avec les fichiers joints" : "Le message qui accompagne les fichiers")
                            .font(.caption).foregroundStyle(copied == "consigne" ? Theme.good : Theme.muted)
                    }
                } icon: {
                    Image(systemName: copied == "consigne" ? "checkmark.circle.fill" : "doc.on.clipboard")
                }
            }
            DisclosureGroup("Voir la consigne") {
                Text(prompt).font(.footnote).textSelection(.enabled)
            }
            Button {
                UIPasteboard.general.string = prompt + "\n\n---\n\n" + preview.externalMarkdown
                copied = "tout"
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tout copier en texte")
                        Text(copied == "tout" ? "Copié : consigne + données, à coller tel quel" : "Si l'IA ne prend pas de pièce jointe (\(preview.externalMarkdown.utf8.count / 1000) Ko)")
                            .font(.caption).foregroundStyle(copied == "tout" ? Theme.good : Theme.muted)
                    }
                } icon: {
                    Image(systemName: copied == "tout" ? "checkmark.circle.fill" : "doc.on.doc")
                }
            }
        } header: {
            Text("Faire rédiger par une autre IA (ChatGPT, Gemini…)")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Dans ChatGPT : nouvelle conversation, joins les fichiers (trombone ou bouton +), colle la consigne, envoie. Le fichier contient toutes les données de la période et les consignes complètes (plan par soignant, seuils, règles de prudence, graphiques à tracer, rapport final en PDF).")
                Text("Ces données de santé partent chez ce service : n'envoie le fichier qu'à une IA de confiance. Dans ChatGPT, tu peux couper « Améliorer le modèle pour tous » (Réglages › Contrôle des données) pour qu'elles ne servent pas à l'entraîner.")
            }
        }
    }

    /// Calcule le rapport hors du fil principal (sur un an, des dizaines de milliers de mesures),
    /// puis dessine le PDF (les graphiques se dessinent sur le fil principal).
    private func refresh() async {
        // Petite attente : tant que le prénom se tape, on ne recalcule pas à chaque lettre.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        preview = nil
        var inputs = ReportInputs.current(store: store)
        let period = period
        let now = Date.now
        inputs.pump = Self.pumpSetup(loop, settings: store.settings)
        if let loop, loop.isPumpConfigured {
            let interval = period.interval(now: now)
            inputs.deliveries = await loop.insulinDeliveries(start: interval.start, end: interval.end)
        }
        // Le type de diabète relance aussi le calcul (il figure dans le profil du rapport).
        let computed = await Task.detached(priority: .userInitiated) { () -> (String, String, [ReportPreview.Entry], MedicalExport.Charts) in
            let text = MedicalReport.markdown(inputs, period: period, now: now)
            let external = MedicalReport.markdown(inputs, period: period, now: now, audience: .external)
            let sections = MedicalReport.included(inputs, period: period, now: now)
                .map { ReportPreview.Entry(section: $0.section, included: $0.included, detail: $0.detail) }
            return (text, external, sections, MedicalExport.charts(inputs, period: period, now: now))
        }.value
        guard !Task.isCancelled else { return }
        let (text, external, sections, charts) = computed
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(MedicalReport.externalFileName(period: period, now: now))
        guard (try? external.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        let pdf = MedicalPDF.make(charts, title: "Rapport pour l'équipe médicale · \(period.label)",
                                  fileName: ReportPDF.fileName(period, claude: false, now: now))
        copied = nil
        preview = ReportPreview(markdown: text, externalMarkdown: external, externalURL: url, sections: sections,
                                charts: charts, pdfURL: pdf)
    }

    /// Vraie pompe pilotée par Loop ; sinon gérée hors de Loop si Loop a une pompe simulée, est en mode PDM,
    /// ou si l'utilisateur a dit qui pilote la pompe.
    static func pumpSetup(_ loop: GlucoprotLoopBridge?, settings: Settings) -> PumpSetup {
        MedicalReport.pumpSetup(pilotsRealPump: loop?.pilotsRealPump == true, pumpInLoop: loop?.isPumpConfigured == true,
                                pdmMode: loop?.pumpStatus == "Pilotée par le PDM", settings: settings)
    }

    private func ask() async {
        guard let config = AIConfig.current(store.settings, tier: .sonnet), let preview else { return }
        asking = true
        error = nil
        let title = "Rapport pour l'équipe médicale · \(period.label)"
        switch await MedicalReportAI.write(markdown: preview.markdown, config: config) {
        case .success(let text):
            answer = text
            answerPDF = MedicalPDF.make(preview.charts, text: text, title: title,
                                        fileName: ReportPDF.fileName(period, claude: true))
            let request = AnalysisRequest(title: title, instructions: "Rapport rédigé à partir du fichier d'export (\(period.label)).",
                                          rules: "", data: [:], contents: [])
            ClaudeHistory.shared.add(.analysis(text, request: request, provider: config.provider))
        case .failure(let failure):
            error = failure.text
        }
        asking = false
    }
}

/// Aperçu calculé : le texte pour une IA, ce qui est inclus, les données du PDF et le PDF.
private struct ReportPreview {
    struct Entry: Sendable {
        let section: ReportSection
        let included: Bool
        let detail: String
    }
    /// Fichier pour Claude dans l'app.
    let markdown: String
    /// Fichier pour une IA externe : mêmes données, consignes de livrable complètes (graphiques, PDF).
    let externalMarkdown: String
    let externalURL: URL
    let sections: [Entry]
    let charts: MedicalExport.Charts
    let pdfURL: URL?

    var annexCount: Int { charts.annexes.count }
}

// MARK: - Rédaction par Claude

enum MedicalReportAI {
    static func write(markdown: String, config: AIConfig) async -> Result<String, AIError> {
        await AnalysisAI.send(
            system: "Tu rédiges un rapport médical de suivi, en français, pour des soignants. Suis exactement les instructions en tête du fichier.",
            texts: [markdown],
            config: config,
            // Place pour la réflexion ET 3 à 5 pages de texte : à 16 000, la réflexion prenait tout.
            maxTokens: 32000
        )
    }
}

// MARK: - Texte du rapport

/// Découpe un texte Markdown en lignes : titres, listes, paragraphes et tableaux, pour l'écran et le PDF.
enum ReportText {
    struct Line {
        /// 0 = texte, 1 à 3 = niveau de titre.
        let heading: Int
        let text: AttributedString
        /// Ligne de tableau, colonnes alignées : à écrire en police à chasse fixe.
        var table = false
    }

    static func lines(_ source: String) -> [Line] {
        var result: [Line] = []
        var tableRows: [[String]] = []
        func flushTable() {
            guard !tableRows.isEmpty else { return }
            result += alignedTable(tableRows).enumerated().map { index, text in
                var line = AttributedString(text)
                if index == 0 { line.inlinePresentationIntent = .stronglyEmphasized }
                return Line(heading: 0, text: line, table: true)
            }
            tableRows = []
        }
        for raw in source.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("|") {
                let cells = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "") }
                // Ligne de séparation « |---|:--:| » : ignorée.
                if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { tableRows.append(cells) }
                continue
            }
            flushTable()
            guard !trimmed.isEmpty else { continue }
            let level = trimmed.prefix { $0 == "#" }.count
            if (1...3).contains(level), trimmed.dropFirst(level).first == " " {
                result.append(Line(heading: level, text: markdown(String(trimmed.dropFirst(level + 1)))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                result.append(Line(heading: 0, text: markdown("• " + trimmed.dropFirst(2))))
            } else {
                result.append(Line(heading: 0, text: markdown(trimmed)))
            }
        }
        flushTable()
        return result
    }

    /// Colonnes complétées par des espaces ; une colonne trop large est coupée (38 caractères au plus).
    static func alignedTable(_ rows: [[String]]) -> [String] {
        let count = rows.map(\.count).max() ?? 0
        let cut = rows.map { row in (0..<count).map { $0 < row.count ? String(row[$0].prefix(38)) : "" } }
        let widths = (0..<count).map { column in cut.map { $0[column].count }.max() ?? 0 }
        return cut.map { row in
            row.enumerated().map { $1.padding(toLength: widths[$0], withPad: " ", startingAt: 0) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }
    }
}

// MARK: - PDF du texte

enum ReportPDF {
    /// Mise en page A4 du texte (titres, gras, tableaux en chasse fixe), prête à dessiner page par page.
    static func textRenderer(_ source: String) -> UIPrintPageRenderer {
        let text = NSMutableAttributedString()
        for line in ReportText.lines(source) {
            let size: CGFloat = line.heading == 1 ? 18 : line.heading > 1 ? 14 : line.table ? 8 : 11
            let base: UIFont = line.table ? .monospacedSystemFont(ofSize: size, weight: .regular)
                : line.heading > 0 ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacingBefore = line.heading > 0 ? 10 : 0
            paragraph.paragraphSpacing = line.table ? 1 : 4
            let piece = NSMutableAttributedString()
            for run in line.text.runs {
                let part = String(line.text[run.range].characters)
                var font = base
                if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                    font = line.table ? .monospacedSystemFont(ofSize: size, weight: .bold) : .boldSystemFont(ofSize: size)
                }
                piece.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: UIColor.black]))
            }
            piece.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: piece.length))
            text.append(piece)
            text.append(NSAttributedString(string: "\n"))
        }
        let printRenderer = A4PageRenderer(paper: CGRect(origin: .zero, size: MedicalPDF.page), margin: 40)
        printRenderer.addPrintFormatter(UISimpleTextPrintFormatter(attributedText: text), startingAtPageAt: 0)
        return printRenderer
    }

    /// Pied de page des pages de texte.
    static func drawFooter(_ text: String, in bounds: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 7.5), .foregroundColor: UIColor.gray]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: bounds.height - 30), withAttributes: attributes)
    }

    /// Nom du fichier, sans espace ni accent.
    static func fileName(_ period: ReportPeriod, claude: Bool, now: Date = .now) -> String {
        let date = now.formatted(.iso8601.year().month().day())
        return "Gluciprote-rapport-\(claude ? "redige-" : "")\(period.rawValue)-\(date).pdf"
    }
}

/// Page A4 avec marges, pour le rendu du texte en PDF (marge du bas agrandie pour le pied de page).
private final class A4PageRenderer: UIPrintPageRenderer {
    private let paper: CGRect
    private let margin: CGFloat

    init(paper: CGRect, margin: CGFloat) {
        self.paper = paper
        self.margin = margin
        super.init()
    }

    override var paperRect: CGRect { paper }
    override var printableRect: CGRect {
        CGRect(x: margin, y: margin, width: paper.width - 2 * margin, height: paper.height - 2 * margin - 14)
    }
}
