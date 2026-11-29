import Foundation

/// Période d'un bilan de santé.
enum ReviewPeriod: String, CaseIterable, Identifiable {
    case month, quarter, halfYear, year

    var id: String { rawValue }
    static let standard = ReviewPeriod.quarter

    var months: Int {
        switch self {
        case .month: 1
        case .quarter: 3
        case .halfYear: 6
        case .year: 12
        }
    }

    var label: String {
        switch self {
        case .month: "1 mois"
        case .quarter: "3 mois"
        case .halfYear: "6 mois"
        case .year: "1 an"
        }
    }

    /// Du début du jour de `now − n mois` jusqu'à `now`.
    func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
        let back = calendar.date(byAdding: .month, value: -months, to: now) ?? now
        return DateInterval(start: calendar.startOfDay(for: back), end: now)
    }

    /// Les n mois d'avant la période courante.
    func previous(now: Date, calendar: Calendar = .current) -> DateInterval {
        let current = interval(now: now, calendar: calendar)
        let back = calendar.date(byAdding: .month, value: -months, to: current.start) ?? current.start
        return DateInterval(start: calendar.startOfDay(for: back), end: current.start)
    }

    /// Découpage des courbes : semaine pour 1 et 3 mois, mois au-delà.
    var bucket: Calendar.Component {
        switch self {
        case .month, .quarter: .weekOfYear
        case .halfYear, .year: .month
        }
    }
}

enum ReviewTheme: String, CaseIterable {
    case glucose, weightEnergy, heart, sleep, nutrition, activity

    var title: String {
        switch self {
        case .glucose: "Glycémie"
        case .weightEnergy: "Poids et énergie"
        case .heart: "Cœur"
        case .sleep: "Sommeil"
        case .nutrition: "Alimentation"
        case .activity: "Activité"
        }
    }
}

/// Une constante suivie dans le bilan. L'ordre des cas est l'ordre d'affichage dans un thème.
enum Constant: String, CaseIterable, Identifiable {
    case timeInRange, timeBelow70, glucoseVariability, gmi
    case weight
    case restingHeartRate, nightHeartRate, heartRateVariability, vo2Max, bloodPressure, heartEvents
    case sleep, nightOxygen, nightRespiratoryRate, wristTemperature, ahi, maskUsage
    case carbs, kcal, protein, salt, alcohol
    case activeMinutes, steps

    var id: String { rawValue }

    var theme: ReviewTheme {
        switch self {
        case .timeInRange, .timeBelow70, .glucoseVariability, .gmi: .glucose
        case .weight: .weightEnergy
        case .restingHeartRate, .nightHeartRate, .heartRateVariability, .vo2Max, .bloodPressure, .heartEvents: .heart
        case .sleep, .nightOxygen, .nightRespiratoryRate, .wristTemperature, .ahi, .maskUsage: .sleep
        case .carbs, .kcal, .protein, .salt, .alcohol: .nutrition
        case .activeMinutes, .steps: .activity
        }
    }

    var label: String {
        switch self {
        case .timeInRange: "Temps dans la cible"
        case .timeBelow70: "Temps sous 70"
        case .glucoseVariability: "Variabilité de la glycémie"
        case .gmi: "GMI"
        case .weight: "Poids"
        case .restingHeartRate, .nightHeartRate, .heartRateVariability, .vo2Max, .bloodPressure, .heartEvents,
             .sleep, .wristTemperature: vital?.label ?? ""
        case .nightOxygen: "Oxygène la nuit"
        case .nightRespiratoryRate: "Fréquence respiratoire la nuit"
        case .ahi: "Apnées (IAH)"
        case .maskUsage: "Utilisation du masque"
        case .carbs: "Glucides"
        case .kcal: "Calories"
        case .protein: "Protéines"
        case .salt: "Sel"
        case .alcohol: "Alcool"
        case .activeMinutes: "Sport"
        case .steps: "Pas"
        }
    }

    var unit: String {
        switch self {
        case .timeInRange, .timeBelow70, .glucoseVariability, .gmi: "%"
        case .weight: "kg"
        case .ahi: "/h"
        case .maskUsage: "h"
        case .carbs, .protein, .salt: "g"
        case .kcal: "kcal"
        case .alcohol: "verres"
        case .activeMinutes: "min/sem."
        case .steps: "pas"
        default: vital?.unit ?? ""
        }
    }

    /// Nombre de décimales affichées.
    var digits: Int {
        switch self {
        case .gmi, .weight, .sleep, .wristTemperature, .ahi, .maskUsage, .salt, .alcohol: 1
        default: 0
        }
    }

    /// Mesure de la montre correspondante (nil pour glycémie, poids, myAir, alimentation, activité).
    var vital: Vital? {
        switch self {
        case .restingHeartRate: .restingHeartRate
        case .nightHeartRate: .nightHeartRate
        case .heartRateVariability: .heartRateVariability
        case .vo2Max: .vo2Max
        case .bloodPressure: .bloodPressure
        case .heartEvents: .heartEvents
        case .sleep: .sleep
        case .nightOxygen: .oxygen
        case .nightRespiratoryRate: .respiratoryRate
        case .wristTemperature: .wristTemperature
        default: nil
        }
    }
}

enum Direction: Equatable {
    case higher, lower, toward(ClosedRange<Double>), none
}

enum Significance: Equatable {
    case absolute(Double), relative(Double)
}

struct Reference: Equatable {
    var direction: Direction
    var significance: Significance
    /// Texte du repère affiché.
    var text: String
}

/// Valeur d'une constante sur une période, avec la part de jours où elle existe.
struct Summary: Equatable {
    var value: Double
    var coverage: Double
    /// Deuxième valeur : diastolique, temps sous 54, nuits avec un minimum sous 90 %.
    var secondary: Double? = nil
}

enum Trend: Equatable {
    case improving, worsening, stable, notEnoughData
}

/// Règles pures du bilan : repères, tendances, valeurs hors repère.
enum ReviewRules {
    static let minimumCoverage = 0.5

    static func reference(_ c: Constant, settings: Settings) -> Reference {
        switch c {
        case .timeInRange:
            return Reference(direction: .higher, significance: .absolute(5), text: "≥ 70 % (consensus international)")
        case .timeBelow70:
            return Reference(direction: .lower, significance: .absolute(1), text: "< 4 % ; sous 54 : < 1 %")
        case .glucoseVariability:
            return Reference(direction: .lower, significance: .absolute(3), text: "≤ 36 %")
        case .gmi:
            return Reference(direction: .lower, significance: .absolute(0.3), text: "< 7 %")
        case .weight:
            let target = settings.targetWeightKg
            guard target > 0 else { return Reference(direction: .none, significance: .absolute(1), text: "") }
            return Reference(direction: .toward(target...target), significance: .absolute(1), text: "objectif de l'app")
        case .restingHeartRate:
            return Reference(direction: .lower, significance: .absolute(3), text: "50–100 bpm")
        case .nightHeartRate:
            return Reference(direction: .lower, significance: .absolute(3), text: "")
        case .heartRateVariability:
            return Reference(direction: .higher, significance: .relative(0.10), text: "")
        case .vo2Max:
            return Reference(direction: .higher, significance: .absolute(1), text: "")
        case .bloodPressure:
            return Reference(direction: .lower, significance: .absolute(5), text: "< 135/85 en automesure")
        case .sleep:
            return Reference(direction: .toward(7...9), significance: .absolute(1.0 / 3.0), text: "7–9 h (adulte)")
        case .nightOxygen:
            return Reference(direction: .toward(95...100), significance: .absolute(1),
                             text: "minimum < 90 % répété = à surveiller")
        case .nightRespiratoryRate:
            return Reference(direction: .toward(12...20), significance: .absolute(1), text: "12–20 /min")
        case .activeMinutes:
            return Reference(direction: .higher, significance: .relative(0.10), text: "150 min/semaine (OMS)")
        case .steps:
            return Reference(direction: .higher, significance: .relative(0.10), text: "")
        case .carbs:
            return aroundGoal(settings.carbGoal)
        case .kcal:
            return aroundGoal(settings.energyNeeds?.goal ?? 0)
        case .protein:
            return aroundGoal(settings.proteinGoal)
        case .salt:
            guard settings.saltMax > 0 else { return Reference(direction: .none, significance: .relative(0.10), text: "") }
            return Reference(direction: .toward(0...settings.saltMax), significance: .relative(0.10), text: "repère de l'app")
        case .alcohol:
            // Au moins un demi-verre d'écart : en dessous, l'écran afficherait « 0 → 0 verres » en progrès.
            return Reference(direction: .lower, significance: .absolute(0.5), text: "")
        case .wristTemperature, .heartEvents, .ahi, .maskUsage:
            return Reference(direction: .none, significance: .absolute(0), text: "")
        }
    }

    /// Repère de la diététicienne ±10 %, absent si non réglé.
    private static func aroundGoal(_ goal: Double) -> Reference {
        guard goal > 0 else { return Reference(direction: .none, significance: .relative(0.10), text: "") }
        return Reference(direction: .toward((goal * 0.9)...(goal * 1.1)), significance: .relative(0.10),
                         text: "repère de l'app")
    }

    static func trend(_ c: Constant, current: Summary?, previous: Summary?, settings: Settings) -> Trend {
        guard let current, let previous,
              current.coverage >= minimumCoverage, previous.coverage >= minimumCoverage else { return .notEnoughData }
        let ref = reference(c, settings: settings)
        if c == .bloodPressure {
            let systolic = direction(ref, current: current.value, previous: previous.value)
            var results = [systolic]
            if let now = current.secondary, let before = previous.secondary {
                results.append(direction(ref, current: now, previous: before))
            }
            if results.contains(.worsening) { return .worsening }
            if results.contains(.improving) { return .improving }
            return .stable
        }
        return direction(ref, current: current.value, previous: previous.value)
    }

    /// Tendance d'une valeur selon le sens et le seuil du repère.
    private static func direction(_ ref: Reference, current: Double, previous: Double) -> Trend {
        func threshold(_ base: Double) -> Double {
            switch ref.significance {
            case .absolute(let value): value
            case .relative(let share): share * abs(base)
            }
        }
        // Petite marge pour les écarts exactement au seuil (erreurs d'arrondi des flottants).
        let epsilon = 1e-9
        switch ref.direction {
        case .none:
            return .stable
        case .higher, .lower:
            let delta = current - previous
            guard abs(delta) + epsilon >= threshold(previous) else { return .stable }
            let up = delta > 0
            return (up == (ref.direction == .higher)) ? .improving : .worsening
        case .toward(let range):
            let now = distance(current, to: range), before = distance(previous, to: range)
            let delta = now - before
            guard abs(delta) + epsilon >= threshold(previous), abs(delta) > epsilon else { return .stable }
            return delta < 0 ? .improving : .worsening
        }
    }

    private static func distance(_ value: Double, to range: ClosedRange<Double>) -> Double {
        if value < range.lowerBound { return range.lowerBound - value }
        if value > range.upperBound { return value - range.upperBound }
        return 0
    }

    static func isOutOfReference(_ c: Constant, current: Summary, settings: Settings) -> Bool {
        switch c {
        case .timeInRange: current.value < 70
        case .timeBelow70: current.value > 4 || (current.secondary ?? 0) > 1
        case .glucoseVariability: current.value > 36
        case .gmi: current.value >= 7
        case .restingHeartRate: current.value < 50 || current.value > 100
        case .sleep: current.value < 7 || current.value > 9
        case .nightOxygen: (current.secondary ?? 0) >= 2
        case .nightRespiratoryRate: current.value < 12 || current.value > 20
        case .bloodPressure: current.value >= 135 || (current.secondary ?? 0) >= 85
        case .activeMinutes: current.value < 150
        case .salt: settings.saltMax > 0 && current.value > settings.saltMax
        default: false
        }
    }

    /// Vrai si les 3 dernières nuits avec valeur s'écartent chacune de plus de 0,5 °C
    /// de la moyenne des 30 jours qui les précèdent.
    static func wristTemperatureUnusual(_ days: [DailyVitals], now: Date, calendar: Calendar = .current) -> Bool {
        let withValue = days.filter { $0.wristTemperature != nil && $0.day <= now }.sorted { $0.day < $1.day }
        let last = Array(withValue.suffix(3))
        guard last.count == 3, let first = last.first,
              let from = calendar.date(byAdding: .day, value: -30, to: first.day) else { return false }
        let baseline = withValue.filter { $0.day >= from && $0.day < first.day }.compactMap(\.wristTemperature)
        guard !baseline.isEmpty else { return false }
        let mean = baseline.reduce(0, +) / Double(baseline.count)
        return last.allSatisfy { abs(($0.wristTemperature ?? mean) - mean) > 0.5 }
    }
}
