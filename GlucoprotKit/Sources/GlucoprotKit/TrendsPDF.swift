import Charts
import SwiftUI
import UIKit

/// PDF du module « Export et présentation du Suivi » : une page par rubrique exportée seule, ou la présentation
/// complète paginée en A4. Toujours sur fond clair, pour l'impression.
enum TrendsPDF {
    static let disclaimer = "Document généré automatiquement par Gluciprote à partir des données enregistrées. Il décrit des faits et ne remplace pas un avis médical."

    /// Hauteur utile d'une page, en-tête et pied de page déduits.
    static var usable: CGFloat { MedicalPDF.page.height - 2 * MedicalPDF.margin - 30 - 40 }

    // MARK: Fichiers

    /// Une page A4 : titre, prénom, période, graphe de la carte, puis ses chiffres et ses phrases.
    @MainActor
    static func rubricPage(rubric: TrendRubric, firstName: String, periodLabel: String, chart: UIImage?,
                           sentences: [String], now: Date = .now) -> URL? {
        let header = Header(title: rubric.title, firstName: firstName, subtitle: periodLabel, now: now)
        let blocks: [Block] = [.chart(chart), .sentences(sentences)]
        return write(pages: [blocks], header: header, title: "Suivi · \(rubric.title)",
                     fileName: TrendCSV.fileName(rubric.fileStem, end: now) + ".pdf")
    }

    /// Présentation complète : En bref, rubriques avec mini-graphe, recoupements, rubriques sans donnée.
    @MainActor
    static func presentation(_ presentation: Presentation, firstName: String, now: Date = .now) -> URL? {
        let header = Header(title: "Présentation du Suivi", firstName: firstName,
                            subtitle: PresentationBuilder.periodLabel(presentation.interval), now: now)
        let pages = paginate(blocks(presentation)) { height(of: $0) }
        return write(pages: pages, header: header, title: "Présentation du Suivi",
                     fileName: TrendCSV.fileName("presentation", end: presentation.interval.end.addingTimeInterval(-1)) + ".pdf")
    }

    /// Image d'une vue SwiftUI sur fond clair (le graphe d'une carte, tel qu'affiché).
    @MainActor
    static func snapshot<V: View>(_ view: V, width: CGFloat = 500) -> UIImage? {
        let content = view
            .frame(width: width)
            .padding(8)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "fr_FR"))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        return renderer.uiImage
    }

    // MARK: Blocs et pagination

    enum Block: Equatable {
        case summary([String])
        case section(PresentationSection)
        case links(label: String, sentences: [String], emptyNote: String?)
        case missing([String])
        case chart(UIImage?)
        case sentences([String])
    }

    static func blocks(_ p: Presentation) -> [Block] {
        var blocks: [Block] = [.summary(p.summary)]
        blocks += p.sections.map(Block.section)
        blocks.append(.links(label: p.linksLabel, sentences: p.linkSentences, emptyNote: p.linksEmptyNote))
        if !p.missing.isEmpty { blocks.append(.missing(p.missing)) }
        return blocks
    }

    /// Range les blocs page par page sans en couper un ; un bloc plus haut qu'une page a sa page à lui.
    static func paginate(_ blocks: [Block], usable: CGFloat = usable, spacing: CGFloat = 14,
                         height: (Block) -> CGFloat) -> [[Block]] {
        var pages: [[Block]] = [], current: [Block] = [], used: CGFloat = 0
        for block in blocks {
            let h = height(block)
            if !current.isEmpty && used + spacing + h > usable {
                pages.append(current)
                current = []
                used = 0
            }
            used += (current.isEmpty ? 0 : spacing) + h
            current.append(block)
        }
        if !current.isEmpty || pages.isEmpty { pages.append(current) }
        return pages
    }

    @MainActor
    private static func height(of block: Block) -> CGFloat {
        let host = UIHostingController(rootView: BlockView(block: block).frame(width: MedicalPDF.contentWidth))
        return ceil(host.sizeThatFits(in: CGSize(width: MedicalPDF.contentWidth, height: .greatestFiniteMagnitude)).height)
    }

    struct Header {
        let title: String
        let firstName: String
        let subtitle: String
        let now: Date
    }

    @MainActor
    private static func write(pages: [[Block]], header: Header, title: String, fileName: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let page = MedicalPDF.page
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Gluciprote"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: page), format: format)
        do {
            try renderer.writePDF(to: url) { context in
                for (index, blocks) in pages.enumerated() {
                    context.beginPage()
                    let view = PageView(header: header, blocks: blocks, number: index + 1, total: pages.count)
                    let image = ImageRenderer(content: view)
                    image.proposedSize = ProposedViewSize(page)
                    let cg = context.cgContext
                    image.render { _, draw in
                        // Le contexte de UIKit a l'origine en haut ; SwiftUI dessine avec l'origine en bas.
                        cg.saveGState()
                        cg.translateBy(x: 0, y: page.height)
                        cg.scaleBy(x: 1, y: -1)
                        draw(cg)
                        cg.restoreGState()
                    }
                }
            }
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - Page

private struct PageView: View {
    let header: TrendsPDF.Header
    let blocks: [TrendsPDF.Block]
    let number: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(header.title).font(.system(size: 13, weight: .bold))
                Spacer()
                Text(headerDetail).font(.system(size: 8)).foregroundStyle(MedicalPDF.Ink.muted)
            }
            Rectangle().fill(MedicalPDF.Ink.rule).frame(height: 0.6).padding(.top, 5).padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    BlockView(block: block)
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 3) {
                Text(TrendsPDF.disclaimer).multilineTextAlignment(.center)
                Text("Gluciprote · page \(number) / \(total)")
            }
            .font(.system(size: 7.5))
            .foregroundStyle(MedicalPDF.Ink.muted)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(MedicalPDF.margin)
        .frame(width: MedicalPDF.page.width, height: MedicalPDF.page.height, alignment: .topLeading)
        .background(Color.white)
        .foregroundStyle(MedicalPDF.Ink.text)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: "fr_FR"))
    }

    private var headerDetail: String {
        let made = header.now.formatted(Date.FormatStyle.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "fr_FR")))
        let who = header.firstName.isEmpty ? "" : "\(header.firstName) · "
        return "\(who)\(header.subtitle) · édité le \(made)"
    }
}

private struct BlockView: View {
    let block: TrendsPDF.Block

    var body: some View {
        switch block {
        case .summary(let lines):
            titled("En bref") { bullets(lines) }
        case .section(let section):
            titled(section.title) {
                if section.series.count > 1 {
                    MiniChart(points: section.series, label: section.seriesLabel)
                }
                ForEach(section.figures) { figure in
                    HStack(alignment: .firstTextBaseline) {
                        Text(figure.label).font(.system(size: 9))
                        Spacer()
                        if let previous = figure.previous {
                            Text("période précédente : \(previous)").font(.system(size: 7.5)).foregroundStyle(MedicalPDF.Ink.muted)
                        }
                        Text(figure.value).font(.system(size: 9, weight: .semibold)).frame(minWidth: 70, alignment: .trailing)
                    }
                }
                bullets(Array(section.sentences.dropFirst()))
            }
        case .links(let label, let sentences, let emptyNote):
            titled("Recoupements") {
                Text(label).font(.system(size: 8)).foregroundStyle(MedicalPDF.Ink.muted)
                if let emptyNote {
                    Text(emptyNote).font(.system(size: 9))
                } else {
                    bullets(sentences)
                    Text(ObservedLinks.caution).font(.system(size: 8, weight: .semibold))
                }
            }
        case .missing(let lines):
            titled("Sans donnée sur la période") { bullets(lines) }
        case .chart(let image):
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: MedicalPDF.contentWidth, maxHeight: 400)
            } else {
                Text("Graphe indisponible").font(.system(size: 9)).foregroundStyle(MedicalPDF.Ink.muted)
            }
        case .sentences(let lines):
            if !lines.isEmpty { titled("Chiffres de la période") { bullets(lines) } }
        }
    }

    private func titled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(MedicalPDF.Ink.accent)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullets(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text("• \(line)").font(.system(size: 9)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Petite courbe d'une valeur par jour, sans décor.
struct MiniChart: View {
    let points: [PresentationPoint]
    let label: String
    var height: CGFloat = 70
    /// Taille des graduations : petite sur le papier, celle des légendes à l'écran.
    var axisFont: Font = .system(size: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Chart(points) { point in
                LineMark(x: .value("Jour", point.day), y: .value(label, point.value))
                    .interpolationMethod(.monotone)
                PointMark(x: .value("Jour", point.day), y: .value(label, point.value))
                    .symbolSize(10)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated)).font(axisFont)
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel().font(axisFont)
                }
            }
            .foregroundStyle(MedicalPDF.Ink.accent)
            .frame(height: height)
            Text(label).font(.system(size: 7.5)).foregroundStyle(MedicalPDF.Ink.muted)
        }
    }
}
