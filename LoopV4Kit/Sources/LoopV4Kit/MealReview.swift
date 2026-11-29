import Foundation

// Analyse repas par repas (spec § 11 bis) : ce que le fantôme avait prévu au début de l'épisode face à ce qui
// s'est réellement passé, avec les écarts chiffrés et une phrase d'analyse. Fonctions pures.

/// Dose prévue par le fantôme pour un repas.
public struct PlannedDose: Codable, Equatable, Sendable {
    public var date: Date
    public var units: Double

    public init(date: Date, units: Double) {
        self.date = date
        self.units = units
    }
}

/// Glycémie attendue `minutes` après le début de l'épisode.
public struct ExpectedGlucose: Codable, Equatable, Sendable {
    public var minutes: Double
    public var mgdl: Double

    public init(minutes: Double, mgdl: Double) {
        self.minutes = minutes
        self.mgdl = mgdl
    }
}

/// Prévision d'un repas, notée par le moteur au début de l'épisode (pré-bolus ou montée repérée).
public struct MealForecast: Codable, Equatable, Sendable {
    /// Boucle qui a ouvert l'épisode : base des échéances.
    public var createdAt: Date
    public var moment: MealMoment
    /// Heure prévue du repas.
    public var expectedStart: Date
    /// Glucides estimés (estimation basse), en g.
    public var estimatedCarbs: Double
    public var plannedDoses: [PlannedDose]
    /// Glycémie attendue à +30, +60, +120, +180 min (prévision de Loop à la boucle d'ouverture).
    public var expectedGlucose: [ExpectedGlucose]
    /// Ouvert par un pré-bolus (sinon par une montée).
    public var anticipated: Bool
    /// Version des réglages de l'algorithme (`AlgorithmSettings.version`).
    public var algorithmVersion: Int
    /// `true` : la glycémie attendue contient le repas estimé et les doses du fantôme. Absent (anciennes
    /// prévisions, courbe de Loop sans le repas) : l'onglet affiche « prévision indisponible ».
    public var expectedIncludesMeal: Bool?

    public init(createdAt: Date, moment: MealMoment, expectedStart: Date, estimatedCarbs: Double,
                plannedDoses: [PlannedDose], expectedGlucose: [ExpectedGlucose], anticipated: Bool,
                algorithmVersion: Int, expectedIncludesMeal: Bool? = nil) {
        self.createdAt = createdAt
        self.moment = moment
        self.expectedStart = expectedStart
        self.estimatedCarbs = estimatedCarbs
        self.plannedDoses = plannedDoses
        self.expectedGlucose = expectedGlucose
        self.anticipated = anticipated
        self.algorithmVersion = algorithmVersion
        self.expectedIncludesMeal = expectedIncludesMeal
    }
}

/// Une échéance : glycémie attendue, réelle et écart (réel − attendu).
public struct MealCheckpoint: Codable, Equatable, Sendable {
    public var minutes: Double
    public var expected: Double?
    public var actual: Double?
    public var error: Double? {
        guard let expected, let actual else { return nil }
        return actual - expected
    }

    public init(minutes: Double, expected: Double?, actual: Double?) {
        self.minutes = minutes
        self.expected = expected
        self.actual = actual
    }
}

/// Résultat de l'analyse d'un repas. Écarts : réel − prévu.
public struct MealReviewResult: Codable, Equatable, Sendable {
    public var forecast: MealForecast
    public var plannedStart: Date
    /// Heure réelle : repas saisi, sinon début de la montée.
    public var actualStart: Date?
    /// Début de la montée lu dans la glycémie (plus basse valeur avant le pic).
    public var riseStart: Date?
    public var startDelayMinutes: Double?
    public var plannedCarbs: Double
    public var enteredCarbs: Double?
    public var carbError: Double?
    public var plannedPeak: Double?
    public var actualPeak: Double?
    public var peakError: Double?
    /// Plus basse glycémie dans les 4 h.
    public var lowestAfter: Double?
    public var checkpoints: [MealCheckpoint]
    public var plannedUnits: Double
    public var realUnits: Double
    public var ghostUnits: Double
    /// Phrase d'analyse en français.
    public var analysis: String
}

public enum MealReview {
    static let windowHours = 4.0              // suivi du repas après l'ouverture de l'épisode
    static let dosesBeforeMinutes = 30.0      // doses comptées à partir de l'ouverture − 30 min
    static let riseSearchMinutes = 60.0       // début de montée cherché à partir du repas prévu − 60 min
    static let checkpointTolerance = 10.0     // min
    static let peakMargin = 30.0              // mg/dL : écart de pic jugé significatif
    static let delayMargin = 10.0             // min
    static let lowLimit = 70.0

    public static func review(forecast: MealForecast, actual glucose: [GlucosePoint], enteredMeal: MealRecord?,
                              realDoses: [(Date, Double)], ghostDoses: [(Date, Double)]) -> MealReviewResult {
        let start = forecast.createdAt
        let end = start.addingTimeInterval(windowHours * 3600)
        let points = glucose.filter { $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        let window = points.filter { $0.date >= start && $0.date <= end }

        // Pic réel et début de la montée (dernière valeur la plus basse avant le pic).
        let peakPoint = window.max { $0.mgdl < $1.mgdl }
        var riseStart: Date?
        if let peakPoint {
            let from = min(start, forecast.expectedStart).addingTimeInterval(-riseSearchMinutes * 60)
            let before = points.filter { $0.date >= from && $0.date <= peakPoint.date }
            if let lowest = before.map(\.mgdl).min() {
                riseStart = before.last { $0.mgdl == lowest }?.date
            }
        }
        let actualStart = enteredMeal?.date ?? riseStart
        let plannedPeak = forecast.expectedGlucose.map(\.mgdl).filter(\.isFinite).max()
        let actualPeak = peakPoint?.mgdl
        let checkpoints = forecast.expectedGlucose.sorted { $0.minutes < $1.minutes }.map { e -> MealCheckpoint in
            let target = start.addingTimeInterval(e.minutes * 60)
            let nearest = points.min {
                abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
            }
            let actual = nearest.flatMap {
                abs($0.date.timeIntervalSince(target)) <= checkpointTolerance * 60 ? $0.mgdl : nil
            }
            return MealCheckpoint(minutes: e.minutes, expected: e.mgdl, actual: actual)
        }
        func total(_ doses: [(Date, Double)]) -> Double {
            let from = start.addingTimeInterval(-dosesBeforeMinutes * 60)
            return doses.filter { $0.0 >= from && $0.0 <= end && $0.1.isFinite }.reduce(0) { $0 + $1.1 }
        }
        let enteredCarbs = enteredMeal.flatMap { $0.carbs.isFinite ? $0.carbs : nil }
        var result = MealReviewResult(
            forecast: forecast, plannedStart: forecast.expectedStart, actualStart: actualStart, riseStart: riseStart,
            startDelayMinutes: actualStart.map { $0.timeIntervalSince(forecast.expectedStart) / 60 },
            plannedCarbs: forecast.estimatedCarbs, enteredCarbs: enteredCarbs,
            carbError: enteredCarbs.map { $0 - forecast.estimatedCarbs },
            plannedPeak: plannedPeak, actualPeak: actualPeak,
            peakError: plannedPeak.flatMap { p in actualPeak.map { $0 - p } },
            lowestAfter: window.map(\.mgdl).min(), checkpoints: checkpoints,
            plannedUnits: forecast.plannedDoses.filter { $0.units.isFinite }.reduce(0) { $0 + $1.units },
            realUnits: total(realDoses), ghostUnits: total(ghostDoses), analysis: "")
        result.analysis = analysis(result)
        return result
    }

    /// Phrase d'analyse : hypo d'abord, puis le pic, puis le décalage d'heure.
    static func analysis(_ r: MealReviewResult) -> String {
        var parts: [String] = []
        if let low = r.lowestAfter, low < lowLimit {
            parts.append("hypo après le repas : \(number(low)) mg/dL")
        }
        if let error = r.peakError, let actual = r.actualPeak, let planned = r.plannedPeak {
            let peak = "pic à \(number(actual)) au lieu de \(number(planned)) prévus"
            if error > peakMargin {
                if let entered = r.enteredCarbs, entered > r.plannedCarbs {
                    parts.append("glucides sous-estimés (\(number(entered)) g saisis pour \(number(r.plannedCarbs)) g "
                                 + "estimés) : " + peak)
                } else {
                    parts.append("pré-bolus trop faible : " + peak)
                }
            } else if error < -peakMargin {
                parts.append("doses plus fortes que nécessaire : " + peak)
            } else {
                parts.append("prévision juste : pic à \(number(actual)) pour \(number(planned)) prévus")
            }
        } else {
            parts.append("pic impossible à comparer (glycémie ou prévision manquante)")
        }
        if let delay = r.startDelayMinutes, abs(delay) >= delayMargin {
            let minutes = SafeNumbers.text(abs(delay))
            parts.append(delay > 0 ? "repas commencé \(minutes) min plus tard que prévu"
                                   : "repas commencé \(minutes) min plus tôt que prévu")
        }
        if r.enteredCarbs == nil {
            parts.append("aucun repas saisi")
        }
        return parts.joined(separator: " ; ")
    }

    /// Nombre arrondi, virgule décimale.
    static func number(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        // Infini, NaN ou énorme (fichier corrompu) : jamais de plantage.
        guard let whole = SafeNumbers.int(rounded.rounded()) else { return "?" }
        if rounded == rounded.rounded() { return String(whole) }
        return String(format: "%.1f", rounded).replacingOccurrences(of: ".", with: ",")
    }
}
