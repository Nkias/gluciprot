import Foundation

/// Mesures de l'Apple Watch lues dans Santé (lecture seule, jamais écrites).
enum Vital: String, Codable, CaseIterable, Identifiable {
    case restingHeartRate, nightHeartRate, heartRateVariability, sleep, oxygen
    case respiratoryRate, wristTemperature, vo2Max, bloodPressure, heartEvents

    var id: String { rawValue }

    var label: String {
        switch self {
        case .restingHeartRate: "Cœur au repos"
        case .nightHeartRate: "Cœur la nuit"
        case .heartRateVariability: "Variabilité cardiaque"
        case .sleep: "Sommeil"
        case .oxygen: "Oxygène la nuit"
        case .respiratoryRate: "Fréquence respiratoire la nuit"
        case .wristTemperature: "Température au poignet"
        case .vo2Max: "Forme cardio"
        case .bloodPressure: "Tension"
        case .heartEvents: "Événements cardiaques"
        }
    }

    var unit: String {
        switch self {
        case .restingHeartRate, .nightHeartRate: "bpm"
        case .heartRateVariability: "ms"
        case .sleep: "h"
        case .oxygen: "%"
        case .respiratoryRate: "/min"
        case .wristTemperature: "°C"
        case .vo2Max: "ml/kg/min"
        case .bloodPressure: "mmHg"
        case .heartEvents: ""
        }
    }
}

/// Statistique d'une tranche de temps (heure ou jour).
struct StatBucket: Codable, Hashable {
    var start: Date
    var end: Date
    var average: Double
    var minimum: Double?
    var maximum: Double?
}

/// Durée des phases du sommeil, en minutes.
struct SleepStages: Codable, Hashable {
    var deep: Double
    var rem: Double
    var core: Double
}

/// Une nuit de sommeil, rattachée au jour où elle se termine.
struct SleepNight: Codable, Hashable {
    var start: Date
    var end: Date
    var asleepMinutes: Double
    /// nil si Santé n'a pas d'échantillons de phases.
    var stages: SleepStages?
}

/// Événement cardiaque signalé par la montre.
struct HeartEvent: Codable, Hashable {
    enum Kind: String, Codable {
        case high, low, irregular

        var label: String {
            switch self {
            case .high: "Fréquence cardiaque élevée"
            case .low: "Fréquence cardiaque basse"
            case .irregular: "Rythme irrégulier"
            }
        }
    }

    var kind: Kind
    var date: Date
}

/// Toutes les mesures d'une journée ; `day` = début de journée, oxygène en % (0–100).
struct DailyVitals: Codable, Hashable {
    var day: Date
    var restingHeartRate: Double?
    var nightHeartRate: Double?
    var hrvNight: Double?
    var hrvDay: Double?
    var sleep: SleepNight?
    var oxygenMean: Double?
    var oxygenMin: Double?
    var respiratoryRate: Double?
    var wristTemperature: Double?
    var vo2Max: Double?
    var systolic: Double?
    var diastolic: Double?
    var heartEvents: [HeartEvent] = []
    var steps: Double?
    var activeKcal: Double?
    var workoutMinutes: Double?

    /// Valeur d'une mesure pour la journée (nil si absente).
    func value(_ vital: Vital) -> Double? {
        switch vital {
        case .restingHeartRate: restingHeartRate
        case .nightHeartRate: nightHeartRate
        case .heartRateVariability: hrvNight ?? hrvDay
        case .sleep: sleep.map { $0.asleepMinutes / 60 }
        case .oxygen: oxygenMean
        case .respiratoryRate: respiratoryRate
        case .wristTemperature: wristTemperature
        case .vo2Max: vo2Max
        case .bloodPressure: systolic
        case .heartEvents: heartEvents.isEmpty ? nil : Double(heartEvents.count)
        }
    }
}
