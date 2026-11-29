import Charts
import SwiftUI

/// Bilan lipidique d'une prise de sang, en g/L (unité des laboratoires français).
struct LipidResult: Identifiable, Codable, Hashable {
    var id = UUID()
    var date: Date
    var total: Double?
    var ldl: Double?
    var hdl: Double?
    var triglycerides: Double?

    /// LDL du laboratoire, sinon calculé (formule de Friedewald, valable sous 3,4 g/L de triglycérides).
    var resolvedLDL: Double? {
        if let ldl { return ldl }
        guard let total, let hdl, let triglycerides, triglycerides < 3.4 else { return nil }
        return total - hdl - triglycerides / 5
    }

    /// Cholestérol « non-HDL » : tout ce qui peut se déposer dans les artères.
    var nonHDL: Double? {
        guard let total, let hdl else { return nil }
        return total - hdl
    }
}

/// Analyse du cholestérol sans IA : bilans, et graisses saturées et fibres des 14 derniers jours.
struct CholesterolAnalysis {
    struct Point: Identifiable {
        let title: String
        let text: String
        let level: Level
        var id: String { title }
    }

    enum Level { case good, warning, danger, info }

    static let fiberGoal = 30.0
    static let days = 14

    let points: [Point]
    let satFatPerDay: Double?
    let fiberPerDay: Double?
    let satFatMax: Double
    /// Aliments qui ont apporté le plus de graisses saturées sur 14 jours, avec leurs grammes.
    let satFatSources: [(name: String, grams: Double)]

    /// Limite du jour : 10 % des calories de l'objectif (9 kcal par gramme de graisse), 20 g sans profil.
    static func satFatMax(_ settings: Settings) -> Double {
        settings.energyNeeds.map { ($0.goal * 0.10 / 9).rounded() } ?? 20
    }

    static func make(results: [LipidResult], meals: [Meal], settings: Settings, now: Date = .now) -> CholesterolAnalysis {
        let target = settings.ldlTarget
        var points: [Point] = []
        let sorted = results.sorted { $0.date < $1.date }

        // 1. Bilans
        if let last = sorted.last {
            let date = last.date.formatted(date: .abbreviated, time: .omitted)
            if let ldl = last.resolvedLDL {
                let computed = last.ldl == nil ? " (calculé)" : ""
                if ldl <= target {
                    points.append(Point(title: "LDL dans l'objectif", text: "\(ldl.fr(2)) g/L\(computed) le \(date), pour un objectif sous \(target.fr(2)) g/L. Continue ainsi.", level: .good))
                } else {
                    let gap = (ldl - target) / ldl * 100
                    points.append(Point(title: "LDL au-dessus de l'objectif", text: "\(ldl.fr(2)) g/L\(computed) le \(date), pour un objectif sous \(target.fr(2)) g/L : il faut le baisser d'environ \(gap.fr(0)) %. L'alimentation seule le fait baisser de 10 à 15 % en 2 à 3 mois ; au-delà, ton médecin peut proposer un traitement.", level: ldl > target * 1.3 ? .danger : .warning))
                }
                if let previous = sorted.dropLast().last(where: { $0.resolvedLDL != nil }), let before = previous.resolvedLDL, before > 0 {
                    let change = (ldl - before) / before * 100
                    points.append(Point(title: change <= -3 ? "LDL en baisse" : change >= 3 ? "LDL en hausse" : "LDL stable",
                                        text: "\(change >= 0 ? "+" : "")\(change.fr(0)) % depuis le bilan du \(previous.date.formatted(date: .abbreviated, time: .omitted)) (\(before.fr(2)) g/L).",
                                        level: change <= -3 ? .good : change >= 3 ? .warning : .info))
                }
            }
            if let hdl = last.hdl {
                let low = settings.sex == .male ? 0.40 : 0.50
                points.append(hdl < low
                    ? Point(title: "HDL bas", text: "\(hdl.fr(2)) g/L, sous \(low.fr(2)) g/L. Le « bon » cholestérol monte avec l'activité physique, la perte de poids et l'arrêt du tabac.", level: .warning)
                    : Point(title: "HDL correct", text: "\(hdl.fr(2)) g/L : le « bon » cholestérol protège les artères.", level: .good))
            }
            if let tg = last.triglycerides, tg >= 1.5 {
                points.append(Point(title: "Triglycérides élevés", text: "\(tg.fr(2)) g/L, au-dessus de 1,50 g/L. Ils baissent en limitant le sucre, les sodas, l'alcool et les produits raffinés.", level: .warning))
            }
            if let total = last.total, let hdl = last.hdl, hdl > 0, total / hdl >= 5 {
                points.append(Point(title: "Rapport total / HDL élevé", text: "\((total / hdl).fr(1)), au-dessus de 5 : un repère de risque cardiovasculaire à discuter avec ton médecin.", level: .warning))
            }
            if now.timeIntervalSince(last.date) > 180 * 86400 {
                points.append(Point(title: "Bilan à refaire", text: "Le dernier date de plus de 6 mois. Pour voir l'effet de l'alimentation, refais-le 2 à 3 mois après les changements.", level: .info))
            }
        } else {
            points.append(Point(title: "Aucun bilan enregistré", text: "Ajoute les résultats de ta dernière prise de sang (LDL, HDL, cholestérol total, triglycérides) pour suivre leur évolution.", level: .info))
        }

        // 2. Alimentation des 14 derniers jours (jours avec au moins un repas)
        let since = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now)) ?? now
        let recent = meals.filter { $0.date >= since && $0.date <= now }
        let dayCount = Set(recent.map { Calendar.current.startOfDay(for: $0.date) }).count
        let items = recent.flatMap(\.items)
        let satFat = items.reduce(0) { $0 + ($1.satFat ?? 0) }
        let fiber = items.reduce(0) { $0 + ($1.fiber ?? 0) }
        let max = satFatMax(settings)
        var sources: [String: Double] = [:]
        for item in items { sources[Self.shortName(item.foodName), default: 0] += item.satFat ?? 0 }
        let top = sources.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(5).map { (name: $0.key, grams: $0.value) }

        var satFatPerDay: Double?, fiberPerDay: Double?
        if dayCount >= 3 {
            let perDay = satFat / Double(dayCount)
            satFatPerDay = perDay
            fiberPerDay = fiber / Double(dayCount)
            let sourcesText = top.prefix(3).map { "\($0.name) (\($0.grams.fr(0)) g)" }.joined(separator: ", ")
            points.append(perDay > max
                ? Point(title: "Trop de graisses saturées", text: "\(perDay.fr(0)) g par jour en moyenne sur \(dayCount) jours, pour \(max.fr(0)) g au plus. Elles font monter le LDL. Principales sources : \(sourcesText).", level: .warning)
                : Point(title: "Graisses saturées maîtrisées", text: "\(perDay.fr(0)) g par jour en moyenne, sous la limite de \(max.fr(0)) g.", level: .good))
            let fiberDay = fiber / Double(dayCount)
            points.append(fiberDay < fiberGoal * 0.8
                ? Point(title: "Pas assez de fibres", text: "\(fiberDay.fr(0)) g par jour en moyenne, pour \(fiberGoal.fr(0)) g conseillés. Les fibres solubles (avoine, légumes secs, fruits) font baisser le LDL.", level: .warning)
                : Point(title: "Fibres suffisantes", text: "\(fiberDay.fr(0)) g par jour en moyenne : elles aident à faire baisser le LDL.", level: .good))
        } else {
            points.append(Point(title: "Pas encore assez de repas", text: "Il faut au moins 3 jours de repas enregistrés pour analyser les graisses saturées et les fibres.", level: .info))
        }
        if items.contains(where: { $0.satFat == nil }) {
            points.append(Point(title: "Valeurs incomplètes", text: "Certains aliments n'ont pas de graisses saturées connues (photo d'assiette, ancien scan) : les totaux sont des minimums.", level: .info))
        }

        return CholesterolAnalysis(points: points, satFatPerDay: satFatPerDay, fiberPerDay: fiberPerDay, satFatMax: max, satFatSources: top)
    }

    /// « Camembert », « Croissant » : le nom sans marque ni précision.
    static func shortName(_ name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: "(–,")).first?.trimmingCharacters(in: .whitespaces) ?? name
    }

    /// Recommandations pour faire baisser le LDL (HAS, ANSES, Société européenne de cardiologie).
    static let advice: [(symbol: String, title: String, text: String)] = [
        ("drop", "Moins de graisses saturées", "Beurre, crème, fromages, charcuterie, viandes grasses, viennoiseries, biscuits, huile de palme ou de coco. C'est le levier le plus efficace sur le LDL. Par exemple : jambon blanc au lieu du saucisson, poulet au lieu de l'entrecôte, yaourt nature au lieu de la crème dessert, une part de fromage (30 g) par jour au plus."),
        ("leaf", "De bonnes graisses à la place", "Huile d'olive ou de colza pour cuisiner et assaisonner, margarine au lieu du beurre sur le pain. Par exemple : une vinaigrette à l'huile de colza plutôt qu'une sauce à la crème."),
        ("takeoutbag.and.cup.and.straw", "Des fibres solubles chaque jour", "40 g de flocons d'avoine au petit-déjeuner, des légumes secs (lentilles, pois chiches) 2 à 3 fois par semaine, des fruits et des légumes à chaque repas : objectif 30 g de fibres par jour."),
        ("fish", "Poisson gras 2 fois par semaine", "Sardine, maquereau, saumon, hareng : leurs oméga-3 font baisser les triglycérides."),
        ("tree", "Une poignée de fruits à coque", "30 g par jour d'amandes, noix ou noisettes non salées."),
        ("figure.walk", "Bouger 30 min par jour", "Marche rapide, vélo, natation : l'activité fait monter le HDL et baisser les triglycérides."),
        ("cup.and.saucer", "Moins de sucre et d'alcool", "Sodas, jus, pâtisseries et alcool font monter les triglycérides. Par exemple : de l'eau pétillante avec du citron au lieu d'un soda, un fruit au lieu d'une pâtisserie. Le sucre pour se resucrer en hypo reste indispensable."),
        ("pills", "Stérols végétaux : à discuter", "Les produits enrichis (2 g par jour) baissent le LDL d'environ 10 %. À voir avec ton médecin avant d'en prendre."),
    ]
}

// MARK: - Écrans

/// Journée › carte cholestérol : graisses saturées et fibres du jour.
struct CholesterolCard: View {
    let totals: DayTotals
    let settings: Settings

    var body: some View {
        let max = CholesterolAnalysis.satFatMax(settings)
        let goal = CholesterolAnalysis.fiberGoal
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Cholestérol", systemImage: "heart.text.square")
                    .font(.headline)
                    .foregroundStyle(Theme.danger)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            bar(title: "Graisses saturées", value: totals.satFat, limit: max, text: "\(totals.satFat.fr(0)) / \(max.fr(0)) g max",
                color: totals.satFat > max ? Theme.danger : Theme.good)
            bar(title: "Fibres", value: totals.fiber, limit: goal, text: "\(totals.fiber.fr(0)) / \(goal.fr(0)) g",
                color: totals.fiber >= goal ? Theme.good : Theme.warning)
            if totals.hasUnknownLipids {
                Text("Certains aliments n'ont pas de valeurs connues : ce sont des minimums.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Theme.dangerSoft.opacity(0.5), in: RoundedRectangle(cornerRadius: 18))
    }

    private func bar(title: String, value: Double, limit: Double, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(text).font(.subheadline.bold()).foregroundStyle(color)
            }
            ProgressView(value: min(value / Swift.max(limit, 1), 1))
                .tint(color)
        }
    }
}

/// Configuration › Cholestérol, et Journée › carte cholestérol : bilans, analyse et conseils.
struct CholesterolPage: View {
    @Environment(Store.self) private var store
    @State private var editing: LipidResult?

    var body: some View {
        @Bindable var store = store
        let analysis = CholesterolAnalysis.make(results: store.lipidResults, meals: store.meals, settings: store.settings)
        Section {
            Toggle("Suivre le cholestérol", isOn: $store.settings.tracksCholesterol)
            HStack {
                Text("Objectif de LDL")
                Spacer()
                TextField("1,16", value: $store.settings.ldlTarget, format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text("g/L").foregroundStyle(.secondary)
            }
        } footer: {
            Text("L'objectif dépend du risque cardiovasculaire, fixé par ton médecin : sous 1,16 g/L si le risque est faible, 1,00 s'il est modéré, 0,70 s'il est élevé (par exemple un diabète ancien), 0,55 s'il est très élevé.")
        }

        Section {
            ForEach(analysis.points) { point in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol(point.level))
                        .font(.headline)
                        .foregroundStyle(color(point.level))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.title).font(.headline)
                        Text(point.text)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Analyse")
        } footer: {
            Text("Calculée sur l'iPhone, sans IA, à partir de tes bilans et des repas des \(CholesterolAnalysis.days) derniers jours. À discuter avec ton médecin.")
        }

        Section {
            ForEach(store.lipidResults.sorted { $0.date > $1.date }) { result in
                Button {
                    editing = result
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(result.date.formatted(date: .long, time: .omitted)).font(.headline)
                        HStack(spacing: 6) {
                            if let ldl = result.resolvedLDL {
                                Pill(text: "LDL \(ldl.fr(2))", foreground: ldl > store.settings.ldlTarget ? Theme.danger : Theme.good,
                                     background: ldl > store.settings.ldlTarget ? Theme.dangerSoft : Theme.goodSoft)
                            }
                            if let hdl = result.hdl { Pill(text: "HDL \(hdl.fr(2))", foreground: Theme.neutral, background: Theme.neutralSoft) }
                            if let total = result.total { Pill(text: "Total \(total.fr(2))", foreground: Theme.neutral, background: Theme.neutralSoft) }
                            if let tg = result.triglycerides { Pill(text: "TG \(tg.fr(2))", foreground: Theme.neutral, background: Theme.neutralSoft) }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                let sorted = store.lipidResults.sorted { $0.date > $1.date }
                let ids = Set(offsets.map { sorted[$0].id })
                store.lipidResults.removeAll { ids.contains($0.id) }
            }
            Button {
                editing = LipidResult(date: .now)
            } label: {
                Label("Ajouter une prise de sang", systemImage: "plus.circle.fill")
            }
        } header: {
            Text("Mes bilans (g/L)")
        } footer: {
            Text("Recopie les valeurs du laboratoire. Sans LDL, il est calculé à partir du total, du HDL et des triglycérides.")
        }
        .sheet(item: $editing) { result in
            LipidResultEditor(result: result)
        }

        Section("Pour faire baisser le LDL") {
            ForEach(CholesterolAnalysis.advice, id: \.title) { item in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.subheadline.bold())
                        Text(item.text)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: item.symbol).foregroundStyle(Theme.good)
                }
            }
        }
    }

    private func symbol(_ level: CholesterolAnalysis.Level) -> String {
        switch level {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .danger: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private func color(_ level: CholesterolAnalysis.Level) -> Color {
        switch level {
        case .good: Theme.good
        case .warning: Theme.warning
        case .danger: Theme.danger
        case .info: Theme.neutral
        }
    }
}

/// Saisie d'une prise de sang, en g/L ou en mmol/L.
private struct LipidResultEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var result: LipidResult
    @State private var inMmol = false

    /// 1 mmol/L de cholestérol = 0,387 g/L ; 1 mmol/L de triglycérides = 0,885 g/L.
    private static let cholesterolFactor = 0.387
    private static let triglycerideFactor = 0.885

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Date de la prise de sang", selection: $result.date, in: ...Date.now, displayedComponents: .date)
                Picker("Unité du laboratoire", selection: $inMmol) {
                    Text("g/L").tag(false)
                    Text("mmol/L").tag(true)
                }
                .pickerStyle(.segmented)
                Section {
                    field("LDL", \.ldl, factor: Self.cholesterolFactor)
                    field("HDL", \.hdl, factor: Self.cholesterolFactor)
                    field("Cholestérol total", \.total, factor: Self.cholesterolFactor)
                    field("Triglycérides", \.triglycerides, factor: Self.triglycerideFactor)
                } footer: {
                    Text("Laisse vide une valeur absente du compte rendu.")
                }
            }
            .navigationTitle("Prise de sang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        store.lipidResults.removeAll { $0.id == result.id }
                        store.lipidResults.append(result)
                        dismiss()
                    }
                    .disabled(result.ldl == nil && result.hdl == nil && result.total == nil && result.triglycerides == nil)
                }
            }
        }
    }

    /// Champ affiché dans l'unité choisie, enregistré en g/L.
    private func field(_ title: String, _ path: WritableKeyPath<LipidResult, Double?>, factor: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: Binding(
                get: { result[keyPath: path].map { inMmol ? $0 / factor : $0 } },
                set: { result[keyPath: path] = $0.map { inMmol ? $0 * factor : $0 } }
            ), format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
            Text(inMmol ? "mmol/L" : "g/L").foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
        }
    }
}

/// Suivi › tout en bas : bilans de cholestérol, puis graisses saturées et fibres par jour.
struct CholesterolTrend: View {
    @Environment(Store.self) private var store

    var body: some View {
        let settings = store.settings
        let results = store.lipidResults.sorted { $0.date < $1.date }
        let days = dailyLipids()
        let max = CholesterolAnalysis.satFatMax(settings)
        // Graphes de la carte : affichés ici, et repris tels quels par l'export.
        let lipidChart = Chart {
                    RuleMark(y: .value("Objectif", settings.ldlTarget))
                        .foregroundStyle(Theme.danger.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("objectif LDL \(settings.ldlTarget.fr(2))").font(.caption2).foregroundStyle(Theme.danger)
                        }
                    ForEach(results) { result in
                        if let ldl = result.resolvedLDL {
                            LineMark(x: .value("Date", result.date), y: .value("g/L", ldl), series: .value("Type", "LDL"))
                                .foregroundStyle(Theme.danger)
                            PointMark(x: .value("Date", result.date), y: .value("g/L", ldl))
                                .foregroundStyle(Theme.danger)
                                .annotation(position: .top) { Text(ldl.fr(2)).font(.caption2) }
                        }
                        if let hdl = result.hdl {
                            LineMark(x: .value("Date", result.date), y: .value("g/L", hdl), series: .value("Type", "HDL"))
                                .foregroundStyle(Theme.good)
                            PointMark(x: .value("Date", result.date), y: .value("g/L", hdl))
                                .foregroundStyle(Theme.good)
                        }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: true))
                .chartYAxisLabel("g/L")
                .frame(height: 200)
        let dietCharts = Group {
            Chart {
                ForEach(days, id: \.day) { day in
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("g", day.satFat))
                        .foregroundStyle(day.satFat > max ? Theme.danger : Theme.kcal)
                }
                RuleMark(y: .value("Limite", max))
                    .foregroundStyle(Theme.danger)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            .chartYAxisLabel("graisses saturées (g)")
            .frame(height: 150)
            Chart {
                ForEach(days, id: \.day) { day in
                    BarMark(x: .value("Jour", day.day, unit: .day), y: .value("g", day.fiber))
                        .foregroundStyle(day.fiber >= CholesterolAnalysis.fiberGoal ? Theme.good : Theme.carbs)
                }
                RuleMark(y: .value("Objectif", CholesterolAnalysis.fiberGoal))
                    .foregroundStyle(Theme.good)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            .chartYAxisLabel("fibres (g)")
            .frame(height: 150)
        }
        Section {
            if results.isEmpty {
                Text("Aucun bilan : ajoute tes prises de sang dans Configuration › Cholestérol.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                lipidChart
                .padding(.vertical, 4)
            }
        } header: {
            TrendExportHeader(rubric: .cholesterol) {
                var rows = results.flatMap { r -> [[String]] in
                    let values: [(String, Double?)] = [("Cholestérol total", r.total), ("LDL", r.resolvedLDL), ("HDL", r.hdl), ("Triglycérides", r.triglycerides)]
                    return values.compactMap { name, value in value.map { [TrendCSV.day(r.date), name, $0.fr(2), "g/L"] } }
                }
                rows += days.flatMap { [[TrendCSV.day($0.day), "Graisses saturées", $0.satFat.fr(1), "g"], [TrendCSV.day($0.day), "Fibres", $0.fiber.fr(1), "g"]] }
                return TrendExportContent(
                    periodLabel: "Tous les bilans, et les 30 derniers jours de repas", days: 30,
                    chart: AnyView(VStack(alignment: .leading, spacing: 12) {
                        if results.isEmpty { Text("Aucun bilan enregistré.").font(.subheadline) } else { lipidChart }
                        dietCharts
                    }),
                    sentences: ["Trait rouge du premier graphe : objectif de LDL réglé, \(settings.ldlTarget.fr(2)) g/L.",
                                "Graisses saturées : limite réglée \(max.fr(0)) g par jour. Fibres : objectif \(CholesterolAnalysis.fiberGoal.fr(0)) g par jour."],
                    table: TrendTable(headers: ["Date", "Mesure", "Valeur", "Unité"], rows: rows))
            } title: {
                Text("Cholestérol : prises de sang")
            }
        } footer: {
            Text("Rouge : LDL, le « mauvais » cholestérol, à faire baisser sous l'objectif. Vert : HDL, le « bon ».")
        }

        Section {
            dietCharts
        } header: {
            Text("Graisses saturées et fibres, 30 jours")
        } footer: {
            Text("Graisses saturées : \(max.fr(0)) g par jour au plus (trait rouge), elles font monter le LDL. Fibres : \(CholesterolAnalysis.fiberGoal.fr(0)) g par jour (trait vert), elles le font baisser.")
        }
    }

    private func dailyLipids() -> [(day: Date, satFat: Double, fiber: Double)] {
        let calendar = Calendar.current
        let since = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: .now)) ?? .now
        let grouped = Dictionary(grouping: store.meals.filter { $0.date >= since }) { calendar.startOfDay(for: $0.date) }
        return grouped.map { day, meals in
            let items = meals.flatMap(\.items)
            return (day, items.reduce(0) { $0 + ($1.satFat ?? 0) }, items.reduce(0) { $0 + ($1.fiber ?? 0) })
        }
        .sorted { $0.day < $1.day }
    }
}
