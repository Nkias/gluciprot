import Charts
import SwiftUI
import UIKit

/// Pages A4 du rapport pour l'équipe médicale : synthèse, graphiques suivis de leur tableau, puis annexes.
/// Chaque page est une vue SwiftUI dessinée en vectoriel dans le PDF (texte sélectionnable).
enum MedicalPDF {
    static let page = CGSize(width: 595.2, height: 841.8)
    static let margin: CGFloat = 36
    static var contentWidth: CGFloat { page.width - 2 * margin }
    /// Hauteur utile, en-tête et pied de page déduits.
    static var usable: CGFloat { page.height - 2 * margin - 34 - 18 }

    // MARK: Blocs et pagination

    enum ChartKind: Equatable {
        case agp, dailyGlucose, timeInRangeByDay, insulin, nutrition, weight, nights
        case day(MedicalExport.DayTrace)

        var height: CGFloat {
            switch self {
            case .agp: 250
            case .dailyGlucose: 210
            case .timeInRangeByDay, .insulin, .nutrition: 185
            case .weight, .nights: 170
            case .day: 158
            }
        }
    }

    enum Block: Equatable {
        case heading(String, String)
        case synthesis
        case chart(ChartKind)
        case table(MedicalExport.Table, rows: Range<Int>, continued: Bool)
        case pageBreak

        static let rowHeight: CGFloat = 11.5
        static let headerHeight: CGFloat = 15

        var height: CGFloat {
            switch self {
            case .heading(_, let subtitle): subtitle.isEmpty ? 30 : 46
            case .synthesis: 0 // seul sur sa page
            case .chart(let kind): kind.height
            case .table(let table, let rows, let continued):
                Self.tableTop(table, continued: continued) + Self.headerHeight + CGFloat(rows.count) * Self.rowHeight
            case .pageBreak: 0
            }
        }

        /// Titre et note d'un tableau (la note n'est répétée que sur la première partie).
        static func tableTop(_ table: MedicalExport.Table, continued: Bool) -> CGFloat {
            let noteLines = continued || table.note.isEmpty ? 0 : ceil(Double(table.note.count) / 120)
            return 20 + CGFloat(noteLines) * 11
        }
    }

    /// Ordre du rapport, sans la pagination.
    static func blocks(_ charts: MedicalExport.Charts) -> [Block] {
        var blocks: [Block] = [.heading(charts.title, charts.subtitle), .synthesis, .pageBreak]
        if let table = charts.pumpComparison {
            blocks.append(.table(table, rows: 0..<table.rows.count, continued: false))
        }
        if charts.tracksGlucose, !charts.hourly.isEmpty {
            blocks.append(.heading("Glycémie", "Profil glycémique ambulatoire (AGP) : toutes les journées superposées, heure par heure."))
            blocks.append(.chart(.agp))
            if let table = charts.hourlyTable { blocks.append(.table(table, rows: 0..<table.rows.count, continued: false)) }
            blocks.append(.chart(.dailyGlucose))
            blocks.append(.chart(.timeInRangeByDay))
            if !charts.dailyTraces.isEmpty {
                blocks.append(.heading("Courbes jour par jour", "Ligne : capteur (mg/dL). Losanges orange : repas (g de glucides). Traits bleus : bolus (U)."))
                blocks += charts.dailyTraces.map { .chart(.day($0)) }
            }
        }
        var other: [Block] = []
        if !charts.insulin.isEmpty { other.append(.chart(.insulin)) }
        if !charts.nutrition.isEmpty { other.append(.chart(.nutrition)) }
        if charts.weights.count > 1 { other.append(.chart(.weight)) }
        if !charts.nights.isEmpty { other.append(.chart(.nights)) }
        if !other.isEmpty {
            blocks.append(.heading(charts.tracksGlucose ? "Insuline, alimentation, poids et sommeil" : "Alimentation, poids et sommeil", ""))
            blocks += other
        }
        if !charts.annexes.isEmpty {
            blocks += [.pageBreak, .heading("Annexes", "Données détaillées de la période, jour par jour et événement par événement.")]
            for (index, table) in charts.annexes.enumerated() {
                var titled = table
                titled.title = "Annexe \(annexLetter(index)) — \(table.title)"
                blocks.append(.table(titled, rows: 0..<table.rows.count, continued: false))
            }
        }
        return blocks
    }

    static func annexLetter(_ index: Int) -> String {
        String(UnicodeScalar(UInt8(65 + index % 26)))
    }

    /// Range les blocs dans des pages. Un tableau trop long se coupe, sa suite repart avec ses en-têtes.
    static func paginate(_ blocks: [Block], usable: CGFloat = usable, spacing: CGFloat = 10) -> [[Block]] {
        var pages: [[Block]] = []
        var current: [Block] = []
        var used: CGFloat = 0
        func flush() {
            if !current.isEmpty { pages.append(current) }
            current = []
            used = 0
        }
        for block in blocks {
            switch block {
            case .pageBreak:
                flush()
            case .synthesis:
                current.append(block)
                used = usable
            case .table(let table, let rows, _):
                var start = rows.lowerBound
                var continued = false
                while start < rows.upperBound {
                    let top = Block.tableTop(table, continued: continued) + Block.headerHeight
                    let room = usable - used - (current.isEmpty ? 0 : spacing) - top
                    var fit = Int(room / Block.rowHeight)
                    // Pas de tableau commencé avec moins de 4 lignes en bas de page.
                    if fit < min(4, rows.upperBound - start) {
                        if current.isEmpty { fit = max(1, fit) } else { flush(); continue }
                    }
                    let end = min(rows.upperBound, start + fit)
                    let part = Block.table(table, rows: start..<end, continued: continued)
                    used += (current.isEmpty ? 0 : spacing) + part.height
                    current.append(part)
                    start = end
                    continued = true
                    if start < rows.upperBound { flush() }
                }
            default:
                // Un titre ne reste jamais seul en bas de page : il part avec le bloc qui le suit.
                if !current.isEmpty, used + spacing + block.height > usable { flush() }
                used += (current.isEmpty ? 0 : spacing) + block.height
                current.append(block)
            }
        }
        flush()
        // Titre orphelin en fin de page : on le pousse sur la suivante.
        var index = 0
        while index < pages.count - 1 {
            if case .heading = pages[index].last, pages[index].count > 1 {
                pages[index + 1].insert(pages[index].removeLast(), at: 0)
            }
            index += 1
        }
        return pages
    }

    // MARK: Fichier

    /// PDF complet : le texte rédigé par Claude (s'il y en a un), puis les pages chiffrées.
    @MainActor
    static func make(_ charts: MedicalExport.Charts, text: String? = nil, title: String, fileName: String) -> URL? {
        let pages = paginate(blocks(charts))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let bounds = CGRect(origin: .zero, size: page)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Gluciprote"]
        let renderer = UIGraphicsPDFRenderer(bounds: bounds, format: format)
        let textRenderer = text.map { ReportPDF.textRenderer($0) }
        let textPages = textRenderer.map { max($0.numberOfPages, 1) } ?? 0
        let total = textPages + pages.count
        do {
            try renderer.writePDF(to: url) { context in
                if let textRenderer {
                    for index in 0..<textPages {
                        context.beginPage()
                        textRenderer.drawPage(at: index, in: context.pdfContextBounds)
                        ReportPDF.drawFooter("\(charts.title) · page \(index + 1) / \(total)", in: context.pdfContextBounds)
                    }
                }
                for (index, blocks) in pages.enumerated() {
                    context.beginPage()
                    let view = PageView(charts: charts, blocks: blocks, number: textPages + index + 1, total: total,
                                        annexes: text != nil && index == 0)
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

    // MARK: Couleurs (papier blanc, lisibles en noir et blanc)

    enum Ink {
        static let text = Color(red: 0.10, green: 0.12, blue: 0.12)
        static let muted = Color(red: 0.40, green: 0.43, blue: 0.42)
        static let rule = Color(red: 0.82, green: 0.84, blue: 0.83)
        static let stripe = Color(red: 0.95, green: 0.96, blue: 0.96)
        static let accent = Color(red: 0.05, green: 0.49, blue: 0.45)
        static let target = Color(red: 0.23, green: 0.65, blue: 0.46)
        static let veryLow = Color(red: 0.62, green: 0.10, blue: 0.10)
        static let low = Color(red: 0.89, green: 0.33, blue: 0.29)
        static let high = Color(red: 0.95, green: 0.70, blue: 0.20)
        static let veryHigh = Color(red: 0.86, green: 0.45, blue: 0.07)
        static let bolus = Color(red: 0.18, green: 0.43, blue: 0.86)
        static let basal = Color(red: 0.58, green: 0.73, blue: 0.95)
        static let carbs = Color(red: 0.88, green: 0.55, blue: 0.16)
        static let protein = Color(red: 0.55, green: 0.36, blue: 0.80)
        static let zones = [veryLow, low, target, high, veryHigh]
        static let zoneNames = ["< 54", "54–69", "70–180", "181–250", "> 250"]
    }
}

// MARK: - Page

private struct PageView: View {
    let charts: MedicalExport.Charts
    let blocks: [MedicalPDF.Block]
    let number: Int
    let total: Int
    /// Première page chiffrée après le texte de Claude : marquée « Annexe ».
    let annexes: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(annexes ? "Données chiffrées et graphiques" : charts.title).font(.system(size: 8, weight: .semibold))
                Spacer()
                Text(charts.subtitle).font(.system(size: 7.5))
            }
            .foregroundStyle(MedicalPDF.Ink.muted)
            Rectangle().fill(MedicalPDF.Ink.rule).frame(height: 0.6).padding(.top, 4).padding(.bottom, 20)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    BlockView(charts: charts, block: block)
                }
            }
            Spacer(minLength: 0)
            Text("Gluciprote · page \(number) / \(total)")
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
}

private struct BlockView: View {
    let charts: MedicalExport.Charts
    let block: MedicalPDF.Block

    var body: some View {
        switch block {
        case .heading(let title, let subtitle):
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(MedicalPDF.Ink.accent)
                if !subtitle.isEmpty { Text(subtitle).font(.system(size: 9)).foregroundStyle(MedicalPDF.Ink.muted) }
            }
        case .synthesis:
            SynthesisView(charts: charts)
        case .chart(let kind):
            ChartCard(charts: charts, kind: kind).frame(height: kind.height)
        case .table(let table, let rows, let continued):
            TableView(table: table, rows: rows, continued: continued)
        case .pageBreak:
            EmptyView()
        }
    }
}

// MARK: - Synthèse

private struct SynthesisView: View {
    let charts: MedicalExport.Charts

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("En bref").font(.system(size: 12, weight: .semibold))
                ForEach(charts.summary, id: \.self) { line in
                    Text("• " + line).font(.system(size: 9.5)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !charts.timeInRanges.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Temps passé dans chaque zone").font(.system(size: 12, weight: .semibold))
                    ZoneBar(shares: charts.timeInRanges).frame(height: 26)
                    HStack(spacing: 12) {
                        ForEach(0..<5, id: \.self) { index in
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2).fill(MedicalPDF.Ink.zones[index]).frame(width: 9, height: 9)
                                Text("\(MedicalPDF.Ink.zoneNames[index]) : \(MedicalExport.fr(charts.timeInRanges[index], 1)) %")
                                    .font(.system(size: 8.5))
                            }
                        }
                    }
                    Text("Objectifs du consensus international : 70–180 > 70 %, < 70 < 4 %, < 54 < 1 %, > 180 < 25 %, > 250 < 5 %.")
                        .font(.system(size: 8)).foregroundStyle(MedicalPDF.Ink.muted)
                }
            }
            if !charts.indicators.isEmpty {
                TableView(table: MedicalExport.Table(title: "Indicateurs de glycémie (capteur)",
                                                     note: "Période précédente : même durée, juste avant.",
                                                     header: ["Indicateur", "Période", "Période précédente"],
                                                     rows: charts.indicators.map { [$0.label, $0.current, $0.previous] },
                                                     widths: [3, 1, 1.4]),
                          rows: 0..<charts.indicators.count, continued: false, large: true)
            }
            if !charts.annexes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Contenu").font(.system(size: 12, weight: .semibold))
                    Text("Graphiques : " + chartList.joined(separator: ", ") + ".").font(.system(size: 9))
                    ForEach(Array(charts.annexes.enumerated()), id: \.offset) { index, table in
                        Text("Annexe \(MedicalPDF.annexLetter(index)) : \(table.title) (\(table.rows.count) lignes)").font(.system(size: 9))
                    }
                }
            }
        }
    }

    private var chartList: [String] {
        var list: [String] = []
        if !charts.hourly.isEmpty { list += ["profil par heure (AGP)", "glycémie et temps dans la cible \(charts.weekly ? "par semaine" : "par jour")"] }
        if !charts.dailyTraces.isEmpty { list.append("courbe de chaque journée") }
        if !charts.insulin.isEmpty { list.append("insuline par jour") }
        if !charts.nutrition.isEmpty { list.append("glucides et protéines par jour") }
        if charts.weights.count > 1 { list.append("poids") }
        if !charts.nights.isEmpty { list.append("nuits de PPC") }
        return list
    }
}

private struct ZoneBar: View {
    let shares: [Double]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { index in
                    MedicalPDF.Ink.zones[index].frame(width: geometry.size.width * shares[index] / max(1, shares.reduce(0, +)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

// MARK: - Tableau

private struct TableView: View {
    let table: MedicalExport.Table
    let rows: Range<Int>
    let continued: Bool
    var large = false

    private var fontSize: CGFloat { large ? 9.5 : 7.5 }
    private var rowHeight: CGFloat { large ? 16 : MedicalPDF.Block.rowHeight }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(table.title + (continued ? " (suite)" : "")).font(.system(size: 10.5, weight: .semibold)).padding(.bottom, 3)
            if !continued, !table.note.isEmpty {
                Text(table.note).font(.system(size: 7.5)).foregroundStyle(MedicalPDF.Ink.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
            }
            row(table.header, bold: true).frame(height: MedicalPDF.Block.headerHeight)
                .overlay(alignment: .bottom) { Rectangle().fill(MedicalPDF.Ink.text).frame(height: 0.6) }
            ForEach(Array(rows), id: \.self) { index in
                row(table.rows[index], bold: false)
                    .frame(height: rowHeight)
                    .background(index % 2 == 1 ? MedicalPDF.Ink.stripe : Color.clear)
            }
        }
    }

    private func row(_ cells: [String], bold: Bool) -> some View {
        let weights = table.widths.count == table.header.count ? table.widths : Array(repeating: 1, count: table.header.count)
        let sum = weights.reduce(0, +)
        return HStack(spacing: 0) {
            ForEach(0..<table.header.count, id: \.self) { column in
                Text(column < cells.count ? cells[column] : "")
                    .font(.system(size: fontSize, weight: bold ? .semibold : .regular).monospacedDigit())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 3)
                    .frame(width: MedicalPDF.contentWidth * weights[column] / sum, alignment: column == 0 || weights[column] > 1.5 ? .leading : .trailing)
            }
        }
    }
}

// MARK: - Graphiques

private struct ChartCard: View {
    let charts: MedicalExport.Charts
    let kind: MedicalPDF.ChartKind

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10.5, weight: .semibold))
            if !caption.isEmpty { Text(caption).font(.system(size: 7.5)).foregroundStyle(MedicalPDF.Ink.muted) }
            chart.font(.system(size: 7))
        }
    }

    private var unit: String { charts.weekly ? "semaine" : "jour" }

    private var title: String {
        switch kind {
        case .agp: "Profil glycémique par heure (AGP)"
        case .dailyGlucose: "Glycémie par \(unit)"
        case .timeInRangeByDay: "Temps dans chaque zone, par \(unit)"
        case .insulin: "Insuline par jour"
        case .nutrition: "Glucides et protéines par jour"
        case .weight: "Poids"
        case .nights: "Nuits de PPC (myAir)"
        case .day(let trace):
            // « Samedi 24 octobre » : majuscule au premier mot seulement.
            { let text = trace.day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "fr_FR")))
              return text.prefix(1).uppercased() + text.dropFirst() }()
        }
    }

    private var caption: String {
        switch kind {
        case .agp: "Ligne : médiane. Bande foncée : 25–75 %. Bande claire : 5–95 %. Zone verte : cible 70–180 mg/dL."
        case .dailyGlucose: "Point : moyenne ; trait : de la plus basse à la plus haute (mg/dL)."
        case .timeInRangeByDay: "En % du temps : < 54, 54–69, 70–180, 181–250, > 250 mg/dL."
        case .insulin: "Unités par jour : bolus (dont automatiques) et basale."
        case .nutrition: "Grammes par jour, jours avec au moins un repas saisi."
        case .weight: "kg, chaque pesée."
        case .nights: "Heures de masque par nuit ; ligne : 4 h (observance)."
        case .day: ""
        }
    }

    @ViewBuilder
    private var chart: some View {
        switch kind {
        case .agp:
            Chart {
                RectangleMark(xStart: .value("", 0), xEnd: .value("", 23), yStart: .value("", 70), yEnd: .value("", 180))
                    .foregroundStyle(MedicalPDF.Ink.target.opacity(0.10))
                ForEach(charts.hourly, id: \.hour) { band in
                    AreaMark(x: .value("Heure", band.hour), yStart: .value("p5", band.p5), yEnd: .value("p95", band.p95), series: .value("", "large"))
                        .foregroundStyle(MedicalPDF.Ink.accent.opacity(0.15))
                    AreaMark(x: .value("Heure", band.hour), yStart: .value("p25", band.p25), yEnd: .value("p75", band.p75), series: .value("", "étroit"))
                        .foregroundStyle(MedicalPDF.Ink.accent.opacity(0.35))
                    LineMark(x: .value("Heure", band.hour), y: .value("Médiane", band.p50))
                        .foregroundStyle(MedicalPDF.Ink.accent).lineStyle(StrokeStyle(lineWidth: 1.8))
                }
                RuleMark(y: .value("", 70)).foregroundStyle(MedicalPDF.Ink.low.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 0.6, dash: [3, 2]))
                RuleMark(y: .value("", 180)).foregroundStyle(MedicalPDF.Ink.high.opacity(0.9)).lineStyle(StrokeStyle(lineWidth: 0.6, dash: [3, 2]))
            }
            .chartXScale(domain: 0...23)
            .chartXAxis { AxisMarks(values: Array(stride(from: 0, through: 23, by: 3))) { value in
                AxisGridLine(); AxisValueLabel { Text("\(value.as(Int.self) ?? 0) h") }
            } }
            .chartYScale(domain: 40...max(300, (charts.hourly.map(\.p95).max() ?? 300) + 10))
        case .dailyGlucose:
            Chart {
                RectangleMark(xStart: .value("", charts.interval.start), xEnd: .value("", charts.interval.end),
                              yStart: .value("", 70), yEnd: .value("", 180))
                    .foregroundStyle(MedicalPDF.Ink.target.opacity(0.10))
                ForEach(charts.buckets, id: \.start) { bucket in
                    RuleMark(x: .value("Jour", bucket.start, unit: charts.weekly ? .weekOfYear : .day),
                             yStart: .value("Min", bucket.min), yEnd: .value("Max", bucket.max))
                        .foregroundStyle(MedicalPDF.Ink.muted.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Jour", bucket.start, unit: charts.weekly ? .weekOfYear : .day), y: .value("Moyenne", bucket.mean))
                        .foregroundStyle(MedicalPDF.Ink.accent).symbolSize(14)
                }
            }
            .chartYScale(domain: 40...max(300, (charts.buckets.map(\.max).max() ?? 300) + 10))
            .chartXAxis { dateAxis }
        case .timeInRangeByDay:
            Chart {
                ForEach(charts.buckets, id: \.start) { bucket in
                    let shares = [bucket.veryLow, bucket.low, bucket.inRange, bucket.high, bucket.veryHigh]
                    ForEach(0..<5, id: \.self) { index in
                        BarMark(x: .value("Jour", bucket.start, unit: charts.weekly ? .weekOfYear : .day), y: .value("%", shares[index]))
                            .foregroundStyle(by: .value("Zone", MedicalPDF.Ink.zoneNames[index]))
                    }
                }
            }
            .chartForegroundStyleScale(domain: MedicalPDF.Ink.zoneNames, range: MedicalPDF.Ink.zones)
            .chartLegend(position: .top, alignment: .leading)
            .chartYScale(domain: 0...100)
            .chartXAxis { dateAxis }
        case .insulin:
            Chart {
                ForEach(charts.insulin, id: \.day) { day in
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("U", day.basal))
                        .foregroundStyle(by: .value("Type", "Basale"))
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("U", day.bolus))
                        .foregroundStyle(by: .value("Type", "Bolus"))
                }
            }
            .chartForegroundStyleScale(domain: ["Basale", "Bolus"], range: [MedicalPDF.Ink.basal, MedicalPDF.Ink.bolus])
            .chartLegend(position: .top, alignment: .leading)
            .chartXAxis { dateAxis }
        case .nutrition:
            Chart {
                ForEach(charts.nutrition, id: \.day) { day in
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("g", day.carbs), width: .ratio(0.45))
                        .foregroundStyle(by: .value("Nutriment", "Glucides")).position(by: .value("Nutriment", "Glucides"))
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("g", day.protein), width: .ratio(0.45))
                        .foregroundStyle(by: .value("Nutriment", "Protéines")).position(by: .value("Nutriment", "Protéines"))
                }
            }
            .chartForegroundStyleScale(domain: ["Glucides", "Protéines"], range: [MedicalPDF.Ink.carbs, MedicalPDF.Ink.protein])
            .chartLegend(position: .top, alignment: .leading)
            .chartXAxis { dateAxis }
        case .weight:
            let values = charts.weights.map(\.value)
            Chart {
                ForEach(charts.weights, id: \.date) { point in
                    LineMark(x: .value("Date", point.date), y: .value("kg", point.value)).foregroundStyle(MedicalPDF.Ink.accent)
                    PointMark(x: .value("Date", point.date), y: .value("kg", point.value)).foregroundStyle(MedicalPDF.Ink.accent).symbolSize(12)
                }
            }
            .chartYScale(domain: ((values.min() ?? 60) - 2)...((values.max() ?? 80) + 2))
            .chartXScale(domain: charts.interval.start...charts.interval.end)
            .chartXAxis { dateAxis }
        case .nights:
            Chart {
                ForEach(charts.nights, id: \.day) { night in
                    BarMark(x: .value("Nuit", night.day, unit: .day), y: .value("h", night.hours))
                        .foregroundStyle(night.hours >= 4 ? MedicalPDF.Ink.accent : MedicalPDF.Ink.low)
                }
                RuleMark(y: .value("", 4)).foregroundStyle(MedicalPDF.Ink.muted).lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 2]))
            }
            .chartXAxis { dateAxis }
        case .day(let trace):
            DayChart(trace: trace)
        }
    }

    private var dateAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 8)) { _ in
            AxisGridLine()
            AxisValueLabel(format: .dateTime.day().month(.twoDigits))
        }
    }
}

/// Une journée : capteur, repas et bolus, de 0 h à 24 h.
private struct DayChart: View {
    let trace: MedicalExport.DayTrace

    var body: some View {
        let end = trace.day.addingTimeInterval(86_400)
        let top = max(300, (trace.points.map(\.value).max() ?? 300) + 20)
        Chart {
            RectangleMark(xStart: .value("", trace.day), xEnd: .value("", end), yStart: .value("", 70), yEnd: .value("", 180))
                .foregroundStyle(MedicalPDF.Ink.target.opacity(0.10))
            ForEach(segments(), id: \.self) { segment in
                ForEach(segment, id: \.date) { point in
                    LineMark(x: .value("Heure", point.date), y: .value("mg/dL", point.value), series: .value("", segment.first!.date))
                        .foregroundStyle(MedicalPDF.Ink.accent).lineStyle(StrokeStyle(lineWidth: 1.2))
                }
            }
            ForEach(trace.meals, id: \.date) { meal in
                PointMark(x: .value("Heure", meal.date), y: .value("", top - 15))
                    .symbol(.diamond).symbolSize(28).foregroundStyle(MedicalPDF.Ink.carbs)
                    .annotation(position: .top, spacing: 1) { Text("\(Int(meal.value.rounded())) g").font(.system(size: 6.5)).foregroundStyle(MedicalPDF.Ink.carbs) }
            }
            ForEach(trace.boluses, id: \.date) { bolus in
                RuleMark(x: .value("Heure", bolus.date), yStart: .value("", 40), yEnd: .value("", 40 + min(60, bolus.value * 8)))
                    .foregroundStyle(MedicalPDF.Ink.bolus).lineStyle(StrokeStyle(lineWidth: 1.6))
            }
        }
        .chartXScale(domain: trace.day...end)
        .chartYScale(domain: 40...top)
        .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
            AxisGridLine(); AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
        } }
        .overlay(alignment: .topTrailing) {
            if trace.points.isEmpty { Text("Pas de mesure du capteur").font(.system(size: 8)).foregroundStyle(MedicalPDF.Ink.muted) }
        }
    }

    /// Courbe coupée là où le capteur s'est tu plus de 20 min (pas de trait à travers le trou).
    private func segments() -> [[MedicalExport.Charts.Point]] {
        var result: [[MedicalExport.Charts.Point]] = []
        for point in trace.points {
            if let last = result.last?.last, point.date.timeIntervalSince(last.date) <= 20 * 60 {
                result[result.count - 1].append(point)
            } else {
                result.append([point])
            }
        }
        return result
    }
}

extension MedicalExport.Charts.Point: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(date)
        hasher.combine(value)
    }
}
