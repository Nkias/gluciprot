import SwiftUI
import Charts

/// Repas habituel attendu dans les 4 prochaines heures, fourni par Loop v4 (`MealOutlook`) : heure, glucides
/// estimés, montée habituelle, et doses que l'algorithme prévoit si tout se passe comme d'habitude.
public struct ExpectedMealInfo: Equatable, Sendable {
    public struct Dose: Equatable, Sendable {
        public let date: Date
        public let units: Double

        public init(date: Date, units: Double) {
            self.date = date
            self.units = units
        }
    }

    public let moment: PreBolusHabit.Moment
    public let start: Date
    /// Estimation basse des glucides, en g.
    public let carbs: Double
    /// Montée habituelle après ce repas, en mg/dL.
    public let usualRise: Double
    public let knownMeals: Int
    /// Moins de 30 repas connus : habitude encore peu sûre.
    public let insufficientHistory: Bool
    /// Petit-déjeuner du week-end ou des vacances : jamais de dose automatique ni proposée.
    public let manual: Bool
    public let doses: [Dose]
    /// Sauté par l'utilisateur ce jour-là : montré pour pouvoir le rétablir, sans dose ni effet sur la courbe.
    public let skipped: Bool
    /// Différé par l'utilisateur : `start` est la nouvelle heure.
    public let deferred: Bool

    public init(moment: PreBolusHabit.Moment, start: Date, carbs: Double, usualRise: Double, knownMeals: Int,
                insufficientHistory: Bool, manual: Bool, doses: [Dose], skipped: Bool = false, deferred: Bool = false) {
        self.skipped = skipped
        self.deferred = deferred
        self.moment = moment
        self.start = start
        self.carbs = carbs
        self.usualRise = usualRise
        self.knownMeals = knownMeals
        self.insufficientHistory = insufficientHistory
        self.manual = manual
        self.doses = doses
    }
}

/// Ce que l'utilisateur décide pour un repas attendu.
public enum MealChangeRequest: Equatable, Sendable {
    /// « Pas de petit-déjeuner » : aucune dose pour ce repas aujourd'hui.
    case skip
    /// Repas différé : nouvelle heure, en minutes depuis minuit.
    case deferTo(minutes: Int)
    /// Retour à l'heure habituelle.
    case restore
}

extension ExpectedMealInfo {
    var mealMoment: MealMoment {
        switch moment {
        case .breakfast: .breakfast
        case .lunch: .lunch
        case .dinner: .dinner
        }
    }
}

/// Graphe de l'écran Principal : passé réel du capteur (3, 6, 12 ou 24 h) puis 4 h de prévision, avec les repas
/// attendus. Calcul pur ; rien n'est proposé ni envoyé ici.
enum GlucoseTimeline {
    static let pastChoices = [3, 6, 12, 24]
    static let defaultPastHours = 6
    static let forecastHours = 4.0

    struct Data {
        /// Mesures du capteur, dans l'unité affichée.
        var past: [GlucoseForecast.Point]
        /// Prévision de l'algorithme qui pilote, coupée à 4 h : sans les repas attendus.
        var forecast: [GlucoseForecast.Point]
        /// La même avec l'effet des repas attendus et de leurs doses à venir ; nil sans repas attendu.
        var withMeals: [GlucoseForecast.Point]?
        var meals: [ExpectedMealInfo]
        var domain: ClosedRange<Date>

        /// La courbe mise en avant : avec les repas attendus quand il y en a.
        var shown: [GlucoseForecast.Point] { withMeals ?? forecast }
    }

    static func make(readings: [GlucoseReading], forecast: [GlucoseForecast.Point]?, meals: [ExpectedMealInfo],
                     settings: Settings, pastHours: Int, now: Date) -> Data {
        let hours = pastChoices.contains(pastHours) ? pastHours : defaultPastHours
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        let end = now.addingTimeInterval(forecastHours * 3600)
        let unit = settings.glucoseUnit
        let past = readings.filter { $0.source.isSensor && $0.date >= start && $0.date <= now && $0.mgdl.isFinite }
            .sorted { $0.date < $1.date }
            .map { GlucoseForecast.Point(date: $0.date, value: $0.value(in: unit)) }
        let cut = (forecast ?? []).filter { $0.date <= end && $0.value.isFinite }.sorted { $0.date < $1.date }
        let expected = meals.filter { $0.start <= end }.sorted { $0.start < $1.start }
        return Data(past: past, forecast: cut,
                    withMeals: withMeals(cut, meals: expected, settings: settings, now: now),
                    meals: expected, domain: start...end)
    }

    /// Prévision + effet des repas attendus (glucides estimés à l'heure habituelle) − effet de leurs doses encore à
    /// venir. Une dose prévue dont l'heure est passée n'est pas comptée : validée, elle est déjà dans la courbe de
    /// Loop ; sinon elle n'a pas été faite.
    static func withMeals(_ forecast: [GlucoseForecast.Point], meals: [ExpectedMealInfo], settings: Settings,
                          now: Date) -> [GlucoseForecast.Point]? {
        let meals = meals.filter { !$0.skipped }
        guard let first = forecast.first, !meals.isEmpty else { return nil }
        let entries = meals.filter { $0.carbs.isFinite && $0.carbs > 0 }.map {
            CustomForecast.MealEntry(date: $0.start.timeIntervalSinceReferenceDate, carbs: $0.carbs,
                                     dinner: $0.moment == .dinner)
        }
        let doses = meals.flatMap(\.doses).filter { $0.date > now && $0.units.isFinite && $0.units > 0 }
            .map { CustomForecast.Dose(date: $0.date.timeIntervalSinceReferenceDate, units: $0.units) }
        let curve = { (t: TimeInterval) in settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: t)) }
        let effect = { (date: Date) in
            CustomForecast.effect(meals: entries, doses: doses, at: date.timeIntervalSinceReferenceDate, curve: curve)
        }
        let unit = settings.glucoseUnit.fromMgdl
        let origin = effect(first.date)
        return forecast.map {
            let value = $0.value + (effect($0.date) - origin) * unit
            return GlucoseForecast.Point(date: $0.date,
                                         value: min(max(value, CustomForecast.floor * unit), CustomForecast.ceiling * unit))
        }
    }

    static let deferChoices = [30, 60, 90, 120]

    /// Heures proposées pour différer : + 30 min, 1 h, 1 h 30, 2 h après l'heure prévue, sans passer minuit.
    static func deferOptions(_ meal: ExpectedMealInfo, calendar: Calendar = .current) -> [(delay: Int, minutes: Int)] {
        let c = calendar.dateComponents([.hour, .minute], from: meal.start)
        let start = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return deferChoices.map { (delay: $0, minutes: start + $0) }.filter { $0.minutes < 1440 }
    }

    /// « 30 min », « 1 h », « 1 h 30 ».
    static func delayText(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    /// « Pas de petit-déjeuner », « Pas de déjeuner », « Pas de dîner ».
    static func skipTitle(_ meal: ExpectedMealInfo) -> String {
        "Pas de \(meal.mealMoment.label.lowercased())"
    }

    /// Valeur de la courbe au point le plus proche de `date` (où poser le repère d'une dose).
    static func value(of points: [GlucoseForecast.Point], at date: Date) -> Double? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.value
    }

    /// « Déjeuner attendu vers 12:24 · environ 45 g · 1re dose 1,5 U à 12:09, puis jusqu'à 2,5 U si la glycémie monte ».
    static func summary(_ meal: ExpectedMealInfo, time: (Date) -> String) -> String {
        if meal.skipped {
            return "\(meal.mealMoment.label) de \(time(meal.start)) : pas de repas aujourd'hui, aucune dose proposée"
        }
        var parts = ["\(meal.mealMoment.label) \(meal.deferred ? "différé à" : "attendu vers") \(time(meal.start))"]
        if meal.carbs.isFinite, meal.carbs > 0 { parts.append("environ \(meal.carbs.fr(0)) g") }
        if meal.usualRise.isFinite, meal.usualRise > 0 { parts.append("montée habituelle + \(meal.usualRise.fr(0)) mg/dL") }
        if meal.manual {
            parts.append("bolus à faire à la main (petit-déjeuner du week-end ou des vacances)")
        } else if let first = meal.doses.first {
            let rest = meal.doses.dropFirst().reduce(0) { $0 + $1.units }
            parts.append("1re dose \(first.units.fr(2)) U à \(time(first.date))"
                         + (rest > 0 ? ", puis jusqu'à \(rest.fr(2)) U si la glycémie monte" : ""))
        } else {
            parts.append("pas de dose calculable")
        }
        if meal.insufficientHistory { parts.append("habitude encore peu sûre (\(meal.knownMeals) repas connus)") }
        return parts.joined(separator: " · ")
    }
}

/// La section de l'écran Principal : sélecteur du passé, tuiles, graphe, repas attendus.
struct GlucoseTimelineSection: View {
    /// Prévision de l'algorithme qui pilote ; nil sans mesure récente du capteur.
    let points: [GlucoseForecast.Point]?
    let pilotLabel: String
    /// Courbe calculée dans Loop avec toutes les doses inscrites dans Loop.
    let fromLoop: Bool
    let readings: [GlucoseReading]
    let meals: [ExpectedMealInfo]
    let settings: Settings
    let now: Date
    /// Loop ne délivre rien (pompe simulée, absente ou sur le PDM) : une dose validée n'est pas injectée.
    let simulated: Bool
    /// Repas sauté, différé ou rétabli par l'utilisateur.
    var onMealChange: (ExpectedMealInfo, MealChangeRequest) -> Void = { _, _ in }

    @AppStorage("glucoprot.timeline.pastHours") private var pastHours = GlucoseTimeline.defaultPastHours

    var body: some View {
        let data = GlucoseTimeline.make(readings: readings, forecast: points, meals: meals, settings: settings,
                                        pastHours: pastHours, now: now)
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        Section {
            Picker("Passé affiché", selection: $pastHours) {
                ForEach(GlucoseTimeline.pastChoices, id: \.self) { Text("\($0) h").tag($0) }
            }
            .pickerStyle(.segmented)
            if let first = data.shown.first {
                let digits = settings.glucoseUnit.fractionDigits
                let low = data.shown.min { $0.value < $1.value } ?? first
                let high = data.shown.max { $0.value < $1.value } ?? first
                HStack(spacing: 8) {
                    StatTile(title: "Plus bas prévu", value: low.value.fr(digits), detail: "vers \(time(low.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                    StatTile(title: "Plus haut prévu", value: high.value.fr(digits), detail: "vers \(time(high.date))",
                             foreground: Theme.neutral, background: Theme.neutralSoft)
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
            }
            if data.past.isEmpty && data.forecast.isEmpty {
                ContentUnavailableView("Pas de mesure du capteur", systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Aucune mesure sur les \(pastHours) dernières heures."))
            } else {
                chart(data, time: time).frame(height: 230)
                legend(data)
                if data.forecast.isEmpty {
                    Text("Pas de prévision : il faut une mesure du capteur de moins de 20 min.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(data.meals, id: \.start) { meal in
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(GlucoseTimeline.summary(meal, time: time)).font(.footnote)
                    } icon: {
                        Text(meal.mealMoment.emoji)
                    }
                    mealButtons(meal)
                }
            }
        } header: {
            Text("Pilote Loop · \(pilotLabel) · passé \(pastHours) h + prévision 4 h")
        } footer: {
            Text(footer(data))
        }
    }

    /// « Pas de déjeuner », « Déjeuner différé » (30 min à 2 h), « Rétablir » : le repas sauté ne reçoit aucune dose.
    @ViewBuilder
    private func mealButtons(_ meal: ExpectedMealInfo) -> some View {
        HStack(spacing: 8) {
            if meal.skipped || meal.deferred {
                Button("Rétablir l'heure habituelle") { onMealChange(meal, .restore) }
            }
            if !meal.skipped {
                Button(GlucoseTimeline.skipTitle(meal), role: .destructive) { onMealChange(meal, .skip) }
                let options = GlucoseTimeline.deferOptions(meal)
                if !options.isEmpty {
                    Menu("\(meal.mealMoment.label) différé") {
                        ForEach(options, id: \.delay) { option in
                            Button("De \(GlucoseTimeline.delayText(option.delay))") {
                                onMealChange(meal, .deferTo(minutes: option.minutes))
                            }
                        }
                    }
                }
            }
        }
        .font(.footnote)
        .buttonStyle(.bordered)
    }

    private func footer(_ data: GlucoseTimeline.Data) -> String {
        var text = fromLoop
            ? "Trait plein : mesures réelles du capteur. Pointillé : ton algorithme, calculé dans Loop avec toutes les doses inscrites dans Loop."
            : "Trait plein : mesures réelles du capteur. Pointillé : la prévision de l'algorithme, avec les repas et les doses connus."
        if data.meals.contains(where: \.skipped) {
            text += " Un repas marqué « pas de repas » ne reçoit aucune dose aujourd'hui."
        }
        if data.withMeals != nil {
            text += " Les repas attendus viennent de tes habitudes (heure et glucides habituels) : la courbe en tient compte, avec les doses prévues. En semi-fermée, chaque dose t'est proposée à son heure et attend ta validation ; elle n'est donnée que si les sécurités le permettent."
        } else {
            text += " Aucun repas habituel attendu dans les 4 prochaines heures."
        }
        if simulated && data.meals.contains(where: { !$0.doses.isEmpty }) {
            text += " La pompe n'est pas pilotée par Loop : valider une dose n'injecte rien, c'est une simulation."
        }
        return text
    }

    private func legend(_ data: GlucoseTimeline.Data) -> some View {
        HStack(spacing: 12) {
            item("Capteur (réel)", dash: false, color: Theme.neutral)
            item(data.withMeals != nil ? "Prévision avec repas" : "Prévision", dash: true, color: Theme.accent)
            if data.withMeals != nil { item("Sans repas", dash: true, color: .secondary) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func item(_ text: String, dash: Bool, color: Color) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(color).frame(width: dash ? 5 : 14, height: 2.5)
            if dash { Rectangle().fill(color).frame(width: 5, height: 2.5) }
            Text(text)
        }
    }

    private func chart(_ data: GlucoseTimeline.Data, time: @escaping (Date) -> String) -> some View {
        // Graduations lisibles quelle que soit la durée : 7 à 8 repères au plus.
        let stride = pastHours <= 3 ? 1 : pastHours <= 6 ? 2 : pastHours <= 12 ? 4 : 6
        return Chart {
            RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.1))
            RuleMark(y: .value("Hypo", settings.glucoseUnit.hypoThreshold))
                .foregroundStyle(Theme.danger.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            RuleMark(x: .value("Maintenant", now))
                .foregroundStyle(.secondary.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1))
            ForEach(data.meals.filter { !$0.skipped }, id: \.start) { meal in
                RuleMark(x: .value("Repas", meal.start))
                    .foregroundStyle(Theme.carbs.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("\(meal.mealMoment.emoji) \(time(meal.start))").font(.caption2)
                    }
            }
            ForEach(data.past) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                         series: .value("Courbe", "Capteur"))
                    .foregroundStyle(Theme.neutral)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            if data.withMeals != nil {
                ForEach(data.forecast) { point in
                    LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                             series: .value("Courbe", "Sans repas"))
                        .foregroundStyle(.secondary.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [2, 4]))
                }
            }
            ForEach(data.shown) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                         series: .value("Courbe", "Prévision"))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                    .interpolationMethod(.catmullRom)
            }
            // Une pastille par dose prévue encore à venir, posée sur la courbe.
            ForEach(data.meals.filter { !$0.skipped }.flatMap(\.doses).filter { $0.date > now }, id: \.date) { dose in
                if let value = GlucoseTimeline.value(of: data.shown, at: dose.date) {
                    PointMark(x: .value("Dose", dose.date), y: .value("Glycémie", value))
                        .foregroundStyle(Theme.accent)
                        .symbolSize(40)
                }
            }
        }
        .chartXScale(domain: data.domain)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: stride)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
    }
}
