import Charts
import SwiftUI
import UIKit

/// Autre › Prévision : en premier la courbe officielle de Loop, puis celle d'oref1 (algorithme de Trio) avec toutes
/// ses courbes, puis la comparaison des algorithmes contre le capteur. Affichage seulement : aucune alerte ni notification.
struct TrioForecastView: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Données et heure : celles du Store et maintenant, ou un jeu de démonstration (captures).
    var readings: [GlucoseReading]?
    var meals: [Meal]?
    var now: Date?

    var body: some View {
        let now = now ?? .now
        let readings = readings ?? store.glucoseReadings
        let meals = meals ?? store.meals
        let pilot = ForecastPilot(id: loop?.pumpPilotAlgorithmID)
        NavigationStack {
            List {
                Section {
                    LabeledContent("Algorithme qui pilote Loop", value: pilot.label)
                } footer: {
                    Text("Sa prévision est en premier, sur 6 h. Les autres sont sur 3 h, pour comparer.")
                }
                // L'algorithme qui pilote en premier ; puis Gluciprote, Loop, Trio.
                ForEach(pilot.order, id: \.self) { kind in
                    switch kind {
                    case .custom:
                        CustomCurveSection(readings: readings, meals: meals, settings: store.settings, now: now,
                                           pilots: pilot == .custom)
                    case .loop:
                        LoopCurveSection(readings: readings, meals: meals, settings: store.settings, now: now,
                                         pilots: pilot == .loop)
                    case .trio:
                        if let trio = TrioForecast.make(readings: readings, meals: meals, settings: store.settings, now: now) {
                            TrioSection(trio: trio, settings: store.settings, pilots: pilot == .trio)
                        } else {
                            Section {
                                ContentUnavailableView("Pas de prévision", systemImage: "chart.line.uptrend.xyaxis",
                                                       description: Text("Il faut une mesure du capteur de moins de 20 min."))
                            }
                        }
                    }
                }
                OverlaySection(readings: readings, meals: meals, settings: store.settings, now: now)
                ComparisonSection(readings: readings, meals: meals, settings: store.settings, now: now)
                ForecastAISection()
            }
            .themedList()
            .navigationTitle("Prévision")
            .menuButton()
        }
    }
}

/// Onglet Principal : passé réel du capteur (3, 6, 12 ou 24 h) puis 4 h de prévision de l'algorithme qui pilote,
/// avec les repas attendus (`GlucoseTimelineSection`).
struct PilotForecastSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Change à chaque repas sauté, différé ou rétabli : la section relit les repas attendus.
    @State private var revision = 0

    var body: some View {
        let now = Date.now
        let _ = revision
        let pilot = ForecastPilot(id: loop?.pumpPilotAlgorithmID)
        let readings = store.glucoseReadings, meals = store.meals, settings = store.settings
        // Gluciprote : la courbe calculée dans Loop (toutes les doses inscrites dans Loop) quand elle est fraîche.
        let fromLoop: [GlucoseForecast.Point]? = pilot != .custom ? nil : loop?.customForecastFromLoop.flatMap { curve in
            let unit = settings.glucoseUnit.fromMgdl
            return curve.count > 1 ? curve.map { GlucoseForecast.Point(date: $0.date, value: $0.mgdl * unit) } : nil
        }
        let points: [GlucoseForecast.Point]? = switch pilot {
        case .custom:
            fromLoop ?? CustomCurveSection.points(readings: readings, meals: meals, settings: settings, now: now, pilots: true)
        case .loop:
            LoopCurveSection.official(now: now, settings: settings)
                ?? LoopCurveSection.port(readings: readings, meals: meals, settings: settings, now: now, pilots: true)
        case .trio:
            TrioForecast.make(readings: readings, meals: meals, settings: settings, now: now)?.points
        }
        GlucoseTimelineSection(points: points, pilotLabel: pilot.label, fromLoop: fromLoop != nil, readings: readings,
                               meals: loop?.expectedMeals(now: now) ?? [], settings: settings, now: now,
                               simulated: loop?.recordsDosesOnly ?? true,
                               onMealChange: { meal, change in
                                   loop?.changeMeal(meal.moment, on: meal.start, to: change)
                                   revision += 1
                               })
    }
}

/// Analyse par une IA (export, Claude par clé API, réponse réimportée) : le même bloc que dans Prévision, ouvert
/// depuis l'onglet Principal.
struct ForecastAIView: View {
    var body: some View {
        List { ForecastAISection() }
            .themedList()
            .navigationTitle("Analyse par une IA")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Algorithme choisi pour piloter Loop (15/11/2026) : sa prévision passe en premier, sur 6 h.
enum ForecastPilot: String {
    case custom, loop, trio

    init(id: String?) {
        switch id {
        case "loop-origine": self = .loop
        case "trio": self = .trio
        default: self = .custom
        }
    }

    var label: String {
        switch self {
        case .custom: "Gluciprote"
        case .loop: "Loop"
        case .trio: "Trio (oref1)"
        }
    }

    var order: [ForecastPilot] { [self] + [.custom, .loop, .trio].filter { $0 != self } }

    var color: Color {
        switch self {
        case .custom: Theme.accent
        case .loop: Theme.protein
        case .trio: Theme.warning
        }
    }

    /// Durée affichée : 6 h pour l'algorithme qui pilote, 3 h pour les autres.
    static func horizon(pilots: Bool) -> TimeInterval { (pilots ? 6 : 3) * 3600 }

    static func cut(_ points: [GlucoseForecast.Point], pilots: Bool) -> [GlucoseForecast.Point] {
        guard let first = points.first else { return points }
        let end = first.date.addingTimeInterval(horizon(pilots: pilots))
        return points.filter { $0.date <= end }
    }
}

/// Prévision « sur mesure » (`CustomForecast`) : 6 h quand elle pilote Loop, 3 h sinon.
private struct CustomCurveSection: View {
    let readings: [GlucoseReading]
    let meals: [Meal]
    let settings: Settings
    let now: Date
    let pilots: Bool
    @Environment(\.loopBridge) private var loop

    var body: some View {
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        // Dans Loop : la courbe calculée avec toutes les doses inscrites dans Loop (bolus automatiques, basales
        // temporaires), quand elle est fraîche. Sinon le calcul d'ici, avec les seules doses des repas.
        let fromLoop: [GlucoseForecast.Point]? = loop?.customForecastFromLoop.flatMap { curve in
            let unit = settings.glucoseUnit.fromMgdl
            let all = curve.map { GlucoseForecast.Point(date: $0.date, value: $0.mgdl * unit) }
            return all.count > 1 ? ForecastPilot.cut(all, pilots: pilots) : nil
        }
        let points = fromLoop ?? Self.points(readings: readings, meals: meals, settings: settings, now: now, pilots: pilots)
        Section {
            if let points, let first = points.first {
                let digits = settings.glucoseUnit.fractionDigits
                let low = points.min { $0.value < $1.value } ?? first
                let high = points.max { $0.value < $1.value } ?? first
                HStack(spacing: 8) {
                    StatTile(title: "Plus bas", value: low.value.fr(digits), detail: "vers \(time(low.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                    StatTile(title: "Plus haut", value: high.value.fr(digits), detail: "vers \(time(high.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
                ForecastChart(points: points, mainLabel: "Gluciprote", settings: settings)
                    .frame(height: 190)
            } else {
                ContentUnavailableView("Pas de prévision Gluciprote", systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Il faut une mesure du capteur de moins de 20 min."))
            }
        } header: {
            Text((pilots ? "Pilote Loop · " : "") + "Gluciprote · " + (pilots ? "6 h" : "3 h"))
        } footer: {
            Text(fromLoop != nil
                 ? "Ton algorithme, calculé dans Loop avec toutes les doses inscrites dans Loop (bolus manuels et automatiques, basales temporaires, coupures). Au-delà de 4 h, la courbe est moins sûre."
                 : "Ton algorithme : effet des repas et des doses saisis dans Gluciprote (sans les basales temporaires ni les bolus automatiques de Loop). Au-delà de 4 h, la courbe prolonge le même calcul : elle est moins sûre.")
        }
    }

    static func points(readings: [GlucoseReading], meals: [Meal], settings: Settings, now: Date,
                       pilots: Bool) -> [GlucoseForecast.Point]? {
        guard let sensor = GlucoseForecast.sensor(readings, now: now), let last = sensor.last else { return nil }
        let t0 = last.date.timeIntervalSinceReferenceDate
        let entries = CustomForecast.entries(meals, start: t0, now: now.timeIntervalSinceReferenceDate)
        let result = CustomForecast.predict(
            start: t0, glucose: last.mgdl, meals: entries.meals, doses: entries.doses,
            history: sensor.suffix(60).map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
            curve: { settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: $0)) },
            horizon: Int(ForecastPilot.horizon(pilots: pilots) / 60))
        let unit = settings.glucoseUnit.fromMgdl
        return result.points.enumerated().map {
            GlucoseForecast.Point(date: last.date.addingTimeInterval(Double($0.offset) * 300), value: $0.element * unit)
        }
    }
}

/// Toutes les prévisions du moment sur le même graphique, une couleur par algorithme.
private struct OverlaySection: View {
    let readings: [GlucoseReading]
    let meals: [Meal]
    let settings: Settings
    let now: Date

    /// Les trois prévisions calculées à l'instant `at`, avec seulement ce qui était connu alors, limitées à
    /// l'intervalle [`from`, `to`] : tout le monde est sur la même fenêtre de temps.
    private func forecasts(at: Date, from: Date, to: Date, live: Bool) -> [(ForecastPilot, [GlucoseForecast.Point])] {
        let known = readings.filter { $0.date <= at }
        let knownMeals = meals.filter { $0.date <= at }
        let custom = CustomCurveSection.points(readings: known, meals: knownMeals, settings: settings, now: at, pilots: false)
        // Loop : sa vraie courbe quand elle est fraîche (maintenant seulement), sinon le même calcul repris ici.
        let loop = (live ? LoopCurveSection.official(now: at, settings: settings) : nil)
            ?? LoopCurveSection.port(readings: known, meals: knownMeals, settings: settings, now: at, pilots: false)
        let trio = TrioForecast.make(readings: known, meals: knownMeals, settings: settings, now: at)?.points
        let candidates: [(ForecastPilot, [GlucoseForecast.Point]?)] = [(.custom, custom), (.loop, loop), (.trio, trio)]
        return candidates.compactMap { pair in
            guard let points = pair.1?.filter({ $0.date >= from && $0.date <= to }), points.count > 1 else { return nil }
            return (pair.0, points)
        }
    }

    var body: some View {
        let end = now.addingTimeInterval(3 * 3600)
        let hourAgo = now.addingTimeInterval(-3600)
        // Maintenant : ce que chaque algorithme prévoit pour les 3 prochaines heures.
        let series = forecasts(at: now, from: now.addingTimeInterval(-600), to: end, live: true)
        // Il y a 1 h : ce que chacun prévoyait alors pour l'heure qui vient de passer (gardé pour comparer au réel).
        let earlier = forecasts(at: hourAgo, from: hourAgo.addingTimeInterval(-600), to: now, live: false)
        let unit = settings.glucoseUnit
        let past = readings.filter { $0.source.isSensor && $0.date <= now && $0.date >= now.addingTimeInterval(-3 * 3600) }
            .sorted { $0.date < $1.date }
        Section {
            if series.isEmpty && earlier.isEmpty {
                Text("Pas de prévision à superposer pour l'instant.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart {
                    RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                        .foregroundStyle(Theme.good.opacity(0.1))
                    ForEach(earlier, id: \.0) { item in
                        ForEach(item.1, id: \.date) { point in
                            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                                     series: .value("Courbe", item.0.label + " il y a 1 h"))
                                .foregroundStyle(item.0.color.opacity(0.55))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                        }
                    }
                    ForEach(past, id: \.date) { reading in
                        LineMark(x: .value("Heure", reading.date), y: .value("Glycémie", reading.value(in: unit)),
                                 series: .value("Courbe", "Capteur"))
                            .foregroundStyle(Theme.neutral)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                    }
                    ForEach(series, id: \.0) { item in
                        ForEach(item.1, id: \.date) { point in
                            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                                     series: .value("Courbe", item.0.label))
                                .foregroundStyle(item.0.color)
                                .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 3]))
                        }
                    }
                    RuleMark(x: .value("Maintenant", now))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                .chartXScale(domain: now.addingTimeInterval(-3 * 3600)...end)
                .frame(height: 230)
                HStack(spacing: 12) {
                    legend("Capteur (réel)", Theme.neutral)
                    ForEach([ForecastPilot.custom, .loop, .trio], id: \.self) { legend($0.label, $0.color) }
                }
                .font(.caption)
            }
        } header: {
            Text("Les trois prévisions et la vraie courbe")
        } footer: {
            Text("Trait plein gris : ce qui est vraiment arrivé (capteur, 3 dernières heures). Pointillés fins, avant le trait vertical : ce que chaque algorithme prévoyait il y a 1 h pour l'heure qui vient de passer, à comparer au réel. Tirets, après le trait vertical : ce que chacun prévoit pour les 3 prochaines heures, tous sur les mêmes heures.")
        }
    }

    private func legend(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
        }
    }
}

/// Analyse complète et prévision à 6 h par une IA : export pour une IA externe (ChatGPT ou autre) ou envoi à Claude
/// par clé API, puis réponse d'une IA externe recollée ici.
private struct ForecastAISection: View {
    @Environment(Store.self) private var store
    @State private var period = AnalysisPeriod.day
    @AppStorage("forecast.ai.response") private var response = ""
    @AppStorage("forecast.ai.responseDate") private var responseDate = 0.0
    @State private var editing = false

    private static let periods: [AnalysisPeriod] = [.day, .week, .month, .quarter]

    /// Prévision de l'IA lue dans sa réponse (bloc « PRÉVISION 6 H »), tracée et comparée au capteur.
    @ViewBuilder private var aiCurve: some View {
        let settings = store.settings
        let imported = Date(timeIntervalSinceReferenceDate: responseDate)
        let points = AIForecastParser.parse(response, importedAt: imported, unit: settings.glucoseUnit)
        if points.count > 1, let first = points.first, let last = points.last {
            let sensor = store.glucoseReadings.filter { $0.source.isSensor && $0.date >= first.date.addingTimeInterval(-3600) && $0.date <= last.date }
                .sorted { $0.date < $1.date }
            let index = SensorReadings(store.glucoseReadings)
            let mgdl = settings.glucoseUnit.fromMgdl
            let errors = points.compactMap { p in index.nearest(to: p.date, within: 300).map { abs($0.mgdl * mgdl - p.value) } }
            Chart {
                RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                    .foregroundStyle(Theme.good.opacity(0.1))
                ForEach(sensor, id: \.date) { reading in
                    LineMark(x: .value("Heure", reading.date), y: .value("Glycémie", reading.value(in: settings.glucoseUnit)),
                             series: .value("Courbe", "Capteur"))
                        .foregroundStyle(Theme.neutral)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                }
                ForEach(points, id: \.date) { point in
                    LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value), series: .value("Courbe", "IA"))
                        .foregroundStyle(.purple)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [6, 3]))
                    PointMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value))
                        .foregroundStyle(.purple)
                        .symbolSize(18)
                }
            }
            .chartXScale(domain: first.date.addingTimeInterval(-3600)...last.date)
            .frame(height: 200)
            if errors.isEmpty {
                Text("Prévision de l'IA en violet, capteur en gris. Elle sera notée dès que le capteur aura dépassé son premier point.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                let mean = errors.reduce(0, +) / Double(errors.count)
                LabeledContent("Écart moyen de l'IA avec le capteur",
                               value: "± \(mean.fr(settings.glucoseUnit.fractionDigits)) \(settings.glucoseUnit.label) sur \(errors.count) point\(errors.count > 1 ? "s" : "")")
                    .font(.subheadline)
            }
        } else if !response.isEmpty {
            Text("Pas de bloc « PRÉVISION 6 H » lisible dans cette réponse (une ligne par demi-heure, « HH:MM valeur ») : la courbe ne peut pas être tracée.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        Section {
            Picker("Contexte donné à l'IA", selection: $period) {
                ForEach(Self.periods) { Text($0.label).tag($0) }
            }
            NavigationLink {
                AnalysisActionsView { [period] in ForecastAIRequest.make(period: period, store: store) }
            } label: {
                Label("Analyse et prévision à 6 h : exporter ou demander à Claude", systemImage: "sparkles")
            }
        } header: {
            Text("Analyse par une IA")
        } footer: {
            Text("L'export contient les glycémies, les repas, les doses, les réglages et la justesse de chaque algorithme sur la période. L'IA rend une analyse de la journée, une prévision sur 6 h et des pistes pour améliorer l'algorithme Gluciprote. Sa prévision sert à comprendre et à comparer, jamais à doser.")
        }
        Section {
            aiCurve
            if response.isEmpty {
                Text("Aucune réponse importée.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(response).font(.footnote).textSelection(.enabled)
            }
            Button(response.isEmpty ? "Coller la réponse d'une IA" : "Remplacer par le presse-papiers") {
                if let text = UIPasteboard.general.string, !text.isEmpty {
                    response = text
                    responseDate = Date.now.timeIntervalSinceReferenceDate
                }
            }
            if !response.isEmpty {
                Button("Effacer", role: .destructive) { response = "" }
            }
        } header: {
            Text(responseDate > 0 && !response.isEmpty
                 ? "Réponse importée · \(Date(timeIntervalSinceReferenceDate: responseDate).formatted(date: .abbreviated, time: .shortened))"
                 : "Réponse importée")
        } footer: {
            Text("Copie la réponse de ChatGPT ou d'une autre IA, puis touche le bouton : elle est gardée ici.")
        }
    }
}

/// Demande « analyse complète + prévision à 6 h + amélioration de l'algorithme » : la demande d'analyse Glycémie
/// et insuline de la période, complétée par la justesse des algorithmes et la consigne de prévision.
@MainActor
enum ForecastAIRequest {
    static func make(period: AnalysisPeriod, store: Store, now: Date = .now) -> AnalysisRequest {
        let base = AnalysisBuilder.make(topic: .glucose, period: period, day: now, store: store,
                                        vitals: HealthVitals.shared.cache, present: [], now: now)
        var data = base.data
        let settings = store.settings
        // Justesse des algorithmes depuis le début de la journée (erreur moyenne en mg/dL par horizon).
        let start = Calendar.current.startOfDay(for: now)
        let samples = ForecastComparison.samples(readings: store.glucoseReadings, meals: store.insulinMeals, settings: settings,
                                                 from: start, to: now) + LoopForecastLog.samples
        let stats = ForecastComparison.stats(samples, readings: store.glucoseReadings, from: start, to: now, now: now)
        var accuracy: [String: Any] = [:]
        for (source, s) in stats {
            accuracy[source.label] = [
                "previsions": s.samples,
                "erreur_moyenne_mgdl": Dictionary(uniqueKeysWithValues: s.mae.map { ("+\($0.key) min", ($0.value * 10).rounded() / 10) }),
            ]
        }
        data["justesse_des_algorithmes_aujourdhui"] = accuracy
        if let custom = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: settings, now: now,
                                             algorithm: .custom) {
            data["prevision_sur_mesure_3h"] = custom.points.enumerated().filter { $0.offset % 3 == 0 }.map {
                ["heure": $0.element.date.formatted(date: .omitted, time: .shortened), "glycemie": ($0.element.value * 10).rounded() / 10]
            }
        }
        // Doses réelles de la pompe des 6 dernières heures, quelle que soit la période (04/12/2026) : bolus (dont ceux
        // envoyés par Loop), basale coupée, baissée ou relevée, et insuline active de Loop. Sans elles, la prévision
        // ignorait une coupure en cours ou un bolus fait à part.
        var recentNote = ""
        if let pump = PumpDoseCache.shared.current, pump.end.timeIntervalSince(now) > -15 * 60 {
            let recent = DateInterval(start: now.addingTimeInterval(-6 * 3600), end: now)
            var block = AnalysisBuilder.pumpDoses(pump.deliveries, interval: recent)
            block.removeValue(forKey: "basale_delivree_par_jour")
            if let iob = pump.insulinOnBoard { block["insuline_active_de_Loop_U"] = (iob * 100).rounded() / 100 }
            data["doses_pompe_6_dernieres_heures"] = block
            recentNote = " Pour la prévision, pars du bloc « doses_pompe_6_dernieres_heures » (doses réellement délivrées par la pompe, basale coupée ou relevée en cours comprise) et de l'insuline active de Loop."
        }
        let instructions = base.instructions + """


            En plus, à partir de ces données :
            1. Analyse complète de la journée : ce qui s'est bien passé, ce qui ne va pas (hypos, hypers, repas mal couverts), et pourquoi.
            2. Prévision de la glycémie pour les 6 prochaines heures : une valeur toutes les 30 minutes, avec l'heure, et en une phrase les hypothèses retenues (repas à venir, insuline active).\(recentNote)
            3. Justesse des algorithmes de prévision (bloc « justesse_des_algorithmes_aujourdhui ») : lequel a été le plus juste, et où chacun se trompe.
            4. Pistes pour améliorer l'algorithme Gluciprote : paramètre concerné, valeur actuelle si elle est connue, valeur proposée, raison. Ne propose jamais de modifier les sécurités (plafonds de dose, règles anti-hypo, nuit).
            Termine par un bloc « PRÉVISION 6 H » facile à recopier : une ligne par demi-heure, « HH:MM valeur ».
            """
        return AnalysisRequest(title: "Analyse et prévision à 6 h", instructions: instructions, rules: base.rules, data: data,
                               contents: base.contents + ["Justesse des algorithmes de prévision aujourd'hui",
                                                          "Prévision Gluciprote actuelle"]
                                   + (recentNote.isEmpty ? [] : ["Doses réelles de la pompe des 6 dernières heures"]))
    }
}

/// Courbe officielle de Loop : celle que Loop calcule lui-même (App Group), sinon, sans Loop sur cet iPhone, le même
/// calcul repris dans Gluciprote (`LoopForecast`).
private struct LoopCurveSection: View {
    let readings: [GlucoseReading]
    let meals: [Meal]
    let settings: Settings
    let now: Date
    var pilots = false

    /// Au-delà, la courbe de Loop est périmée : Loop ne tourne plus.
    private static let maxAge: TimeInterval = 20 * 60

    var body: some View {
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let curve = Self.official(now: now, settings: settings)
        let points = (curve ?? Self.port(readings: readings, meals: meals, settings: settings, now: now, pilots: pilots))
            .map { ForecastPilot.cut($0, pilots: pilots) }
        Section {
            if let points, let first = points.first {
                let digits = settings.glucoseUnit.fractionDigits
                let low = points.min { $0.value < $1.value } ?? first
                let high = points.max { $0.value < $1.value } ?? first
                HStack(spacing: 8) {
                    StatTile(title: "Plus bas", value: low.value.fr(digits), detail: "vers \(time(low.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                    StatTile(title: "Plus haut", value: high.value.fr(digits), detail: "vers \(time(high.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
                ForecastChart(points: points, mainLabel: "Loop", settings: settings)
                    .frame(height: 190)
            } else {
                ContentUnavailableView("Pas de prévision de Loop", systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Il faut une mesure du capteur de moins de 20 min."))
            }
        } header: {
            Text((pilots ? "Pilote Loop · " : "") + "Loop · " + (pilots ? "6 h" : "3 h")
                 + (points?.first.map { " · depuis \(time($0.date))" } ?? ""))
        } footer: {
            Text(curve != nil
                 ? "Calculée par Loop lui-même, avec son algorithme officiel : insuline active, glucides, tendance des 15 dernières minutes et correction de l'écart des 30 dernières minutes, sur environ 4 h. Elle sert de garde-fou au fantôme de Loop v4."
                 : "Loop ne tourne pas sur cet iPhone : c'est le même calcul que Loop, repris dans Gluciprote avec les repas et les bolus saisis, sur 4 h. Il ne voit ni les basales temporaires ni les bolus automatiques.")
        }
    }

    /// Courbe calculée par Loop, dans l'unité choisie ; nil sans Loop ou si elle date de plus de 20 min.
    static func official(now: Date, settings: Settings) -> [GlucoseForecast.Point]? {
        guard let curve = LoopForecastLog.curve(), now.timeIntervalSince(curve.start) < maxAge else { return nil }
        let unit = settings.glucoseUnit.fromMgdl
        return curve.mgdl.enumerated().map {
            GlucoseForecast.Point(date: curve.start.addingTimeInterval(Double($0.offset) * curve.interval), value: $0.element * unit)
        }
    }

    /// Même calcul repris dans Gluciprote, sur 4 h, toutes les 5 min.
    static func port(readings: [GlucoseReading], meals: [Meal], settings: Settings, now: Date,
                     pilots: Bool = false) -> [GlucoseForecast.Point]? {
        guard let sensor = GlucoseForecast.sensor(readings, now: now), let last = sensor.last else { return nil }
        let unit = settings.glucoseUnit.fromMgdl
        guard let loop = LoopForecast.run(
            sensor: sensor.map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
            meals: meals, sensitivity: settings.sensitivity / unit, carbRatio: { settings.carbRatio(at: $0) },
            insulin: { settings.insulinCurve(at: $0) }, horizon: ForecastPilot.horizon(pilots: pilots)) else { return nil }
        return (0...Int(ForecastPilot.horizon(pilots: pilots) / 300)).map { k in
            let date = last.date.addingTimeInterval(Double(k) * 300)
            return GlucoseForecast.Point(date: date, value: (k == 0 ? last.mgdl : loop.value(at: date.timeIntervalSinceReferenceDate)) * unit)
        }
    }
}

private struct TrioSection: View {
    let trio: TrioForecast
    let settings: Settings
    var pilots = false

    var body: some View {
        let digits = settings.glucoseUnit.fractionDigits
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        Section {
            HStack(spacing: 8) {
                StatTile(title: "Plus bas", value: trio.minimum.value.fr(digits), detail: "vers \(time(trio.minimum.date))",
                         foreground: Theme.neutral, background: Theme.neutralSoft)
                StatTile(title: "Plus haut", value: trio.maximum.value.fr(digits), detail: "vers \(time(trio.maximum.date))",
                         foreground: Theme.neutral, background: Theme.neutralSoft)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
            VStack(alignment: .leading, spacing: 8) {
                // Trio ne prévoit que 4 h par conception ; quand il ne pilote pas, coupé à 3 h comme les autres.
                ForecastChart(points: ForecastPilot.cut(trio.points, pilots: pilots),
                              curves: pilots ? trio.curves
                                : trio.curves.map { TrioForecast.Curve(kind: $0.kind, points: ForecastPilot.cut($0.points, pilots: false)) },
                              mainLabel: "Trio", settings: settings)
                    .frame(height: 190)
                ForecastLegend(curves: trio.curves)
            }
            // oref ne borne pas minGuardBG (il peut être négatif) : sous 39, on affiche le plancher du capteur.
            let floor = 39 * settings.glucoseUnit.fromMgdl
            LabeledContent("Plus bas des courbes sur 4 h (minGuardBG)",
                           value: trio.minGuard < floor ? "sous \(settings.formatGlucose(floor))" : settings.formatGlucose(trio.minGuard))
                .font(.footnote)
            LabeledContent("Glycémie finale (eventualBG)", value: settings.formatGlucose(trio.eventual))
                .font(.footnote)
            LabeledContent("Glucides actifs selon oref", value: "\(trio.carbsOnBoard.fr()) g")
                .font(.footnote)
        } header: {
            Text((pilots ? "Pilote Loop · " : "") + "Trio (oref1) · " + (pilots ? "4 h" : "3 h") + " · depuis \(time(trio.start))")
        } footer: {
            Text("Calculé comme dans Trio (oref1) : insuline seule, glucides saisis (dès qu'oref en voit), hausse vue sur le capteur (UAM) et basale coupée (ZT). La courbe épaisse mélange glucides et hausse vue selon la part de glucides restants. La basale programmée est supposée délivrée : Gluciprote ne voit ni les basales temporaires ni les bolus automatiques de Loop. Pour comparer seulement : aucune alerte ne vient de Trio.")
        }
    }
}

private struct ComparisonSection: View {
    let readings: [GlucoseReading]
    let meals: [Meal]
    let settings: Settings
    let now: Date
    @State private var period = Period.today
    @State private var computed: [ForecastComparison.Sample]?
    @State private var loopAvailable = false

    enum Period: String, CaseIterable, Identifiable {
        case today = "Aujourd'hui", week = "7 jours"
        var id: String { rawValue }
    }

    var body: some View {
        let start = period == .today ? Calendar.current.startOfDay(for: now) : now.addingTimeInterval(-7 * 86400)
        Section {
            Picker("Période", selection: $period) {
                ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if let computed {
                let stats = ForecastComparison.stats(computed + LoopForecastLog.samples, readings: readings, from: start, to: now, now: now)
                // Verdict : qui a été le plus juste sur la période (erreur moyenne sur les trois horizons).
                let ranking = ForecastComparison.Source.allCases.compactMap { source -> (source: ForecastComparison.Source, error: Double)? in
                    let common = ForecastComparison.commonHorizons.compactMap { stats[source]?.mae[$0] }
                    guard !common.isEmpty else { return nil }
                    return (source, common.reduce(0, +) / Double(common.count))
                }.sorted { $0.error < $1.error }
                if !ranking.isEmpty { VerdictRow(ranking: ranking, period: period.rawValue) }
                ForEach(ForecastComparison.Source.allCases) { source in
                    if let s = stats[source] {
                        ComparisonRow(source: source, stats: s, isMain: source.rawValue == settings.forecastAlgorithm.rawValue)
                    } else if source == .loop {
                        Text(loopAvailable ? "Loop : pas encore de prévision notée sur cette période" : "Loop : disponible seulement là où Loop tourne")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack {
                    ProgressView()
                    Text("Calcul des prévisions…").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Comparaison")
        } footer: {
            Text("Erreur moyenne entre la prévision et le capteur, à 30 min, 1 h, 2 h, 4 h et 6 h (Trio s'arrête à 4 h, v2 à 3 h ; le classement du plus juste ne compte que 30 min, 1 h et 2 h, communs à tous). Alertes : vraies si le capteur passe sous 70 (hypo) ou au-dessus de 250 (hyper) dans les 3 h ; les alertes à moins de 30 min d'écart comptent pour un épisode. Gluciprote, v2 et Trio sont recalculés toutes les 5 min sur l'historique ; Loop est noté au fil de l'eau, sur l'iPhone où il tourne.")
        }
        .task(id: now) {
            loopAvailable = LoopForecastLog.record(now: now)
            let (readings, meals, settings, from, to) = (readings, meals, settings, now.addingTimeInterval(-7 * 86400), now)
            computed = await Task.detached(priority: .userInitiated) {
                ForecastComparison.samples(readings: readings, meals: meals, settings: settings, from: from, to: to)
            }.value
        }
    }
}

/// Qui a été le plus juste : classement coloré (vert : le plus juste, rouge : le moins juste).
private struct VerdictRow: View {
    let ranking: [(source: ForecastComparison.Source, error: Double)]
    let period: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let best = ranking.first {
                Text("Le plus juste (\(period.lowercased())) : \(best.source.label)")
                    .font(.headline)
                    .foregroundStyle(Theme.good)
            }
            ForEach(Array(ranking.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 8) {
                    Circle().fill(color(index)).frame(width: 10, height: 10)
                    Text("\(index + 1). \(item.source.label)")
                    Spacer()
                    Text("± \(Int(item.error.rounded())) mg/dL").monospacedDigit().foregroundStyle(color(index))
                }
                .font(.subheadline)
            }
            Text("Écart moyen entre la prévision et le capteur, à 30 min, 1 h et 2 h. Plus il est petit, plus l'algorithme a vu juste.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func color(_ index: Int) -> Color {
        if index == 0 { return Theme.good }
        return index == ranking.count - 1 ? Theme.danger : Theme.warning
    }
}

private struct ComparisonRow: View {
    let source: ForecastComparison.Source
    let stats: ForecastComparison.Stats
    let isMain: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(source.label).font(.subheadline.bold())
                if isMain { Text("principale").font(.caption2).foregroundStyle(Theme.accent) }
                Spacer()
                Text("\(stats.samples) prévisions").font(.caption2).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ForEach(ForecastComparison.horizons, id: \.self) { h in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(h < 60 ? "\(h) min" : "\(h / 60) h").font(.caption2).foregroundStyle(.secondary)
                        Text(stats.mae[h].map { "± \($0.fr(0))" } ?? "—").font(.callout.monospacedDigit())
                    }
                }
                Spacer()
            }
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text("hypo \(stats.hypoTrue) vraie\(stats.hypoTrue > 1 ? "s" : "") · \(stats.hypoFalse) fausse\(stats.hypoFalse > 1 ? "s" : "")")
                    Text("hyper \(stats.hyperTrue) vraie\(stats.hyperTrue > 1 ? "s" : "") · \(stats.hyperFalse) fausse\(stats.hyperFalse > 1 ? "s" : "")")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.vertical, 2)
    }
}

/// Lit la prévision d'une IA dans sa réponse : les lignes « HH:MM valeur » qui suivent « PRÉVISION 6 H » (ou toutes
/// les lignes de cette forme si le titre manque). Les heures sont placées à partir de l'import, en passant minuit.
enum AIForecastParser {
    static func parse(_ text: String, importedAt: Date, unit: GlucoseUnit, calendar: Calendar = .current) -> [GlucoseForecast.Point] {
        guard !text.isEmpty else { return [] }
        // Lignes qui suivent le titre « PRÉVISION 6 H » ; sans titre, tout le texte.
        let lines = text.components(separatedBy: .newlines)
        let marker = lines.lastIndex { let u = $0.uppercased(); return u.contains("PRÉVISION 6") || u.contains("PREVISION 6") }
        let body = lines[(marker.map { $0 + 1 } ?? 0)...].joined(separator: "\n")
        guard let regex = try? NSRegularExpression(pattern: #"^[^0-9\n]{0,6}(\d{1,2})\s?[:hH]\s?(\d{2})\D{1,12}?(\d{1,3}(?:[.,]\d{1,2})?)"#,
                                                   options: [.anchorsMatchLines]) else { return [] }
        // Valeurs plausibles dans l'unité affichée : une ligne hors plage est ignorée.
        let plausible: ClosedRange<Double> = switch unit {
        case .mgdl: 30...500
        case .gl: 0.3...5
        case .mmol: 1.5...28
        }
        let string = String(body)
        var out: [GlucoseForecast.Point] = []
        var cursor = importedAt.addingTimeInterval(-45 * 60)
        for match in regex.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
            guard match.numberOfRanges == 4,
                  let h = Range(match.range(at: 1), in: string).flatMap({ Int(string[$0]) }),
                  let m = Range(match.range(at: 2), in: string).flatMap({ Int(string[$0]) }),
                  let v = Range(match.range(at: 3), in: string).flatMap({ Double(string[$0].replacingOccurrences(of: ",", with: ".")) }),
                  (0..<24).contains(h), (0..<60).contains(m), plausible.contains(v),
                  let date = calendar.nextDate(after: cursor, matching: DateComponents(hour: h, minute: m), matchingPolicy: .nextTime),
                  date.timeIntervalSince(importedAt) <= 7 * 3600 else { continue }
            out.append(GlucoseForecast.Point(date: date, value: v))
            cursor = date
            if out.count == 14 { break }
        }
        return out
    }
}
