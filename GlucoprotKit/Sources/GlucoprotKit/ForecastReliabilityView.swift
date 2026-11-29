import Charts
import SwiftUI

/// Analyse › Fiabilité des prévisions : résumé par type, écarts par horizon et par contexte, liste des prévisions,
/// export JSON et CSV, et Claude sur la sélection filtrée.
struct ForecastReliabilityView: View {
    @Environment(Store.self) private var store
    @State private var filter = ForecastFilter()

    var body: some View {
        let settings = store.settings
        let entries = filter.apply(store.forecastJournal, now: .now)
        let kinds = ForecastEntry.Kind.allCases.filter { filter.kind == nil || filter.kind == $0 }
        let stats = kinds.map { ForecastStats.stats($0, entries) }.filter { $0.count > 0 }
        let glucose = stats.first { $0.kind == .glucose }
        let contexts = ForecastStats.contexts(entries)
        List {
            if store.forecastJournal.isEmpty {
                ContentUnavailableView(
                    "Aucune prévision pour l'instant",
                    systemImage: "scope",
                    description: Text("Chaque repas enregistré note sa prévision sur 3 h et son bolus, chaque pesée le poids prévu. Les résultats se remplissent seuls quand les mesures arrivent.")
                )
            } else {
                Section {
                    if stats.isEmpty {
                        Text("Aucune prévision avec ces filtres.").foregroundStyle(.secondary)
                    }
                    ForEach(stats, id: \.kind) { kindStats in
                        Label {
                            Text(ForecastStats.summary(kindStats, settings: settings)
                                 ?? "\(ForecastStats.title(kindStats.kind)) : \(kindStats.count) prévision\(kindStats.count > 1 ? "s" : ""), résultats en attente des mesures")
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: ForecastStats.symbol(kindStats.kind)).foregroundStyle(Theme.accent)
                        }
                    }
                } header: {
                    Text("En bref")
                } footer: {
                    Text("Écart moyen : de combien la prévision se trompe, dans un sens ou dans l'autre. « Plus haut que prévu » : en moyenne, la mesure dépasse la prévision.")
                }

                filters

                if let glucose, !glucose.horizons.isEmpty {
                    Section {
                        ForEach(glucose.horizons, id: \.minutes) { h in
                            HorizonRow(label: "À \(ForecastStats.horizonLabel(h.minutes))", stats: h, settings: settings)
                        }
                    } header: {
                        Text("Glycémie, horizon par horizon")
                    } footer: {
                        Text("Comparée à la mesure du capteur la plus proche, à 5 min près. Biais : + si tu termines plus haut que prévu.")
                    }
                }

                if !contexts.isEmpty {
                    Section("Glycémie à 2 h selon le contexte") {
                        ForEach(contexts, id: \.label) { group in
                            HorizonRow(label: group.label, stats: group.stats, settings: settings)
                        }
                    }
                }

                Section {
                    ForEach(entries.reversed()) { entry in
                        NavigationLink {
                            ForecastEntryView(entry: entry)
                        } label: {
                            ForecastEntryRow(entry: entry, settings: settings)
                        }
                    }
                    .onDelete { offsets in
                        let shown = Array(entries.reversed())
                        store.deleteForecasts(Set(offsets.map { shown[$0].id }))
                    }
                } header: {
                    Text("Prévisions (\(entries.count))")
                } footer: {
                    Text("Balaie une ligne pour retirer une prévision faussée (capteur décollé, repas mal saisi).")
                }

                Section {
                    ForecastShareButton(title: "Exporter en JSON et CSV") { [filter] in
                        ForecastExport.files(filter.apply(store.forecastJournal, now: .now), settings: store.settings,
                                             filter: filter.label, name: "previsions")
                    }
                    NavigationLink {
                        AnalysisActionsView { [filter] in
                            ForecastExport.request(filter.apply(store.forecastJournal, now: .now), filter: filter.label, settings: store.settings)
                        }
                    } label: {
                        Label("Demander à l'IA", systemImage: "sparkles")
                    }
                } header: {
                    Text("Avec la sélection")
                } footer: {
                    Text("Le JSON décrit ses champs en tête du fichier ; le CSV s'ouvre dans un tableur. Claude cherche les biais et leurs causes, et propose des réglages du modèle de prévision. Il ne touche jamais aux réglages de Loop : un écart qui les met en cause est à voir avec ton équipe médicale.")
                }
                .disabled(entries.isEmpty)
            }
        }
        .themedList()
        .navigationTitle("Fiabilité des prévisions")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var filters: some View {
        Section("Filtres") {
            Picker("Période", selection: $filter.period) {
                ForEach(ForecastFilter.Period.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Prévision", selection: $filter.kind) {
                Text("Toutes").tag(ForecastEntry.Kind?.none)
                ForEach(ForecastEntry.Kind.allCases) { Text(ForecastStats.title($0)).tag(Optional($0)) }
            }
            Picker("Moment du repas", selection: $filter.moment) {
                Text("Tous").tag(MealMoment?.none)
                ForEach(MealMoment.allCases) { Text($0.label).tag(Optional($0)) }
            }
            HStack(spacing: 8) {
                ForEach(ForecastFilter.Tag.allCases) { tag in
                    Toggle(isOn: Binding(
                        get: { filter.tags.contains(tag) },
                        set: { if $0 { filter.tags.insert(tag) } else { filter.tags.remove(tag) } }
                    )) {
                        Label(tag.shortLabel, systemImage: tag.symbol)
                            .frame(maxWidth: .infinity)
                            .font(.caption.bold())
                            .lineLimit(1)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}

/// « À 2 h · ± 22 mg/dL · biais +9 · 14 ».
private struct HorizonRow: View {
    let label: String
    let stats: HorizonStats
    let settings: Settings

    var body: some View {
        let unit = settings.glucoseUnit
        HStack {
            Text(label)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("± \(settings.formatGlucose(stats.meanAbsoluteError * unit.fromMgdl))").font(.subheadline.bold())
                Text("biais \(ForecastFormat.signed(stats.bias * unit.fromMgdl, digits: unit.fractionDigits)) · \(stats.count) mesure\(stats.count > 1 ? "s" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

enum ForecastFormat {
    /// « +18 », « −4 », « 0 ».
    static func signed(_ value: Double, digits: Int) -> String {
        let text = abs(value).fr(digits)
        guard text != 0.0.fr(digits) else { return text }
        return (value > 0 ? "+" : "−") + text
    }

    /// Écart signé dans l'unité de glycémie choisie.
    static func glucoseError(_ mgdl: Double, settings: Settings) -> String {
        let unit = settings.glucoseUnit
        return "\(signed(mgdl * unit.fromMgdl, digits: unit.fractionDigits)) \(unit.label)"
    }

    static func glucose(_ mgdl: Double, settings: Settings) -> String {
        settings.formatGlucose(mgdl * settings.glucoseUnit.fromMgdl)
    }
}

/// Une prévision de la liste : type, moment, date, et l'écart principal.
private struct ForecastEntryRow: View {
    let entry: ForecastEntry
    let settings: Settings

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ForecastStats.symbol(entry.kind))
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text([ForecastStats.title(entry.kind), entry.inputs.moment?.label].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.bold())
                Text(entry.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(result)
                .font(.subheadline.bold())
                .foregroundStyle(entry.outcome == nil ? Theme.muted : Theme.neutral)
        }
    }

    private var result: String {
        guard let outcome = entry.outcome else { return "en attente" }
        switch entry.kind {
        case .glucose, .resugar:
            let minutes = entry.kind == .glucose ? ForecastStats.summaryHorizon : ForecastJournal.resugarMinutes
            if let error = entry.error(at: minutes) { return "\(ForecastFormat.glucoseError(error, settings: settings)) à \(ForecastStats.horizonLabel(minutes))" }
            return outcome.missing.contains(minutes) ? "pas de mesure" : outcome.isFinal ? "—" : "en cours"
        case .bolus:
            return outcome.timeInRange.map { "\($0.fr(0)) % dans la cible" } ?? "pas de mesure"
        case .weight:
            return outcome.errors.first.map { "\(ForecastFormat.signed($0.value, digits: 1)) kg" } ?? "—"
        }
    }
}

/// Détail d'une prévision : courbe prévue contre courbe réelle, valeurs, données de départ, export.
struct ForecastEntryView: View {
    @Environment(Store.self) private var store
    let entry: ForecastEntry

    var body: some View {
        let settings = store.settings
        let unit = settings.glucoseUnit
        let inputs = entry.inputs
        List {
            if entry.kind != .weight {
                Section {
                    ForecastEntryChart(entry: entry, readings: store.glucoseReadings, settings: settings)
                        .frame(height: 220)
                } footer: {
                    Text("Trait plein : capteur. Pointillés : ce que prévoyait le modèle au moment d'agir. Bande verte : \(ForecastFormat.glucose(ForecastJournal.rangeLow, settings: settings)) à \(ForecastFormat.glucose(ForecastJournal.rangeHigh, settings: settings)).")
                }
            }

            Section("Prévu et mesuré") {
                ForEach(entry.predicted, id: \.minutes) { point in
                    let actual = entry.outcome?.actual.first { $0.minutes == point.minutes }?.value
                    let missing = entry.outcome?.missing.contains(point.minutes) == true
                    let weight = entry.kind == .weight
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(weight ? "À la pesée (\(point.minutes / 1440) j)" : "À \(ForecastStats.horizonLabel(point.minutes))")
                            Spacer()
                            if let error = entry.error(at: point.minutes) {
                                Text(weight ? "\(ForecastFormat.signed(error, digits: 1)) kg" : ForecastFormat.glucoseError(error, settings: settings))
                                    .bold()
                            }
                        }
                        Text("Prévu \(weight ? "\(point.value.fr(1)) kg" : ForecastFormat.glucose(point.value, settings: settings))"
                             + (actual.map { " · mesuré \(weight ? "\($0.fr(1)) kg" : ForecastFormat.glucose($0, settings: settings))" }
                                ?? (missing ? " · pas de mesure à 5 min près" : " · en attente")))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let outcome = entry.outcome, outcome.readings != nil {
                    if let low = outcome.minimum, let high = outcome.maximum {
                        LabeledContent("Sur 4 h", value: "\(ForecastFormat.glucose(low, settings: settings)) à \(ForecastFormat.glucose(high, settings: settings))")
                    }
                    if let range = outcome.timeInRange {
                        LabeledContent("Temps dans la cible", value: "\(range.fr(0)) %")
                    }
                    LabeledContent("Hypo · hyper", value: "\(outcome.hypo == true ? "oui" : "non") · \(outcome.hyper == true ? "oui" : "non")")
                }
            }

            Section("Données de départ") {
                if let g = inputs.glucose { LabeledContent("Glycémie", value: ForecastFormat.glucose(g, settings: settings)) }
                if let trend = inputs.trend {
                    LabeledContent("Tendance", value: "\(ForecastFormat.signed(trend * 60 * unit.fromMgdl, digits: unit.fractionDigits)) \(unit.label) par heure")
                }
                if let carbs = inputs.carbs {
                    LabeledContent("Glucides · protéines · lipides",
                                   value: "\(carbs.fr(0)) · \((inputs.protein ?? 0).fr(0)) · \(inputs.fat.map { $0.fr(0) } ?? "?") g")
                }
                if let advised = inputs.advisedBolus, let done = inputs.doneBolus {
                    LabeledContent("Bolus conseillé · fait", value: "\(advised.fr(settings.bolusDigits)) · \(done.fr(settings.bolusDigits)) U")
                }
                if let sugar = inputs.advisedSugar { LabeledContent("Sucre conseillé", value: "\(sugar.fr(0)) g") }
                if let iob = inputs.insulinOnBoard { LabeledContent("Insuline active", value: "\(iob.fr(2)) U") }
                if let ratio = inputs.carbRatio, let isf = inputs.sensitivity, let target = inputs.target {
                    LabeledContent("Ratio · sensibilité · cible",
                                   value: "\(ratio.fr()) g · \(ForecastFormat.glucose(isf, settings: settings)) · \(ForecastFormat.glucose(target, settings: settings))")
                }
                if let start = inputs.startKg, let date = inputs.startDate {
                    LabeledContent("Pesée de départ", value: "\(start.fr(1)) kg, \(date.formatted(.dateTime.day().month(.abbreviated)))")
                }
                if let balance = inputs.dailyBalance {
                    LabeledContent("Bilan moyen", value: "\(ForecastFormat.signed(balance, digits: 0)) kcal par jour")
                }
                let tags = ForecastFilter.Tag.allCases.filter { $0.matches(inputs) }.map(\.label)
                if !tags.isEmpty { LabeledContent("Étiquettes", value: tags.joined(separator: ", ")) }
                LabeledContent("Version du modèle", value: "\(entry.modelVersion)")
            }

            Section {
                ForecastShareButton(title: "Exporter cette prévision") { [entry] in
                    ForecastExport.files([entry], settings: store.settings, filter: "une prévision", name: "prevision")
                }
            }
        }
        .themedList()
        .navigationTitle(ForecastStats.title(entry.kind))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Bouton d'export : les fichiers ne sont écrits qu'au toucher, puis supprimés quand la feuille de partage se ferme
/// (ce sont des données de santé, laissées sinon dans le dossier temporaire).
private struct ForecastShareButton: View {
    let title: String
    let makeFiles: () -> [URL]
    @State private var files: [URL] = []

    init(title: String, makeFiles: @escaping () -> [URL]) {
        self.title = title
        self.makeFiles = makeFiles
    }

    var body: some View {
        Button {
            files = makeFiles()
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .sheet(isPresented: Binding(get: { !files.isEmpty }, set: { if !$0 { files = [] } }), onDismiss: ForecastExport.cleanUp) {
            ShareSheet(items: files)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }
}

/// Feuille de partage d'iOS ; se ferme d'elle-même une fois le partage fait ou annulé.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in dismiss() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Courbe prévue (pointillés, horizons marqués) contre courbe du capteur.
private struct ForecastEntryChart: View {
    let entry: ForecastEntry
    let readings: [GlucoseReading]
    let settings: Settings

    var body: some View {
        let factor = settings.glucoseUnit.fromMgdl
        let end = entry.createdAt.addingTimeInterval(Double(max(ForecastJournal.outcomeMinutes, entry.predicted.map(\.minutes).max() ?? 0) + 15) * 60)
        let real = readings.filter { $0.source.isSensor && $0.date >= entry.createdAt.addingTimeInterval(-30 * 60) && $0.date <= end }
            .sorted { $0.date < $1.date }
        let date = { (minutes: Int) in entry.createdAt.addingTimeInterval(Double(minutes) * 60) }
        Chart {
            RectangleMark(yStart: .value("Bas", ForecastJournal.rangeLow * factor), yEnd: .value("Haut", ForecastJournal.rangeHigh * factor))
                .foregroundStyle(Theme.good.opacity(0.1))
            ForEach(entry.curve ?? [], id: \.minutes) { point in
                LineMark(x: .value("Heure", date(point.minutes)), y: .value("Prévu", point.value * factor), series: .value("Courbe", "Prévu"))
                    .foregroundStyle(Theme.muted)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .interpolationMethod(.catmullRom)
            }
            ForEach(real) { reading in
                LineMark(x: .value("Heure", reading.date), y: .value("Capteur", reading.mgdl * factor), series: .value("Courbe", "Capteur"))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    .interpolationMethod(.catmullRom)
            }
            ForEach(entry.predicted, id: \.minutes) { point in
                PointMark(x: .value("Heure", date(point.minutes)), y: .value("Prévu", point.value * factor))
                    .foregroundStyle(Theme.muted)
                    .symbolSize(40)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
    }
}
