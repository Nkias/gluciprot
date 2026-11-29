import Foundation
import HealthKit
import Observation

/// Séance de sport lue dans Santé (une partie d'une séance, quand elle chevauche minuit).
struct Workout: Identifiable, Hashable {
    var id: UUID
    var name: String
    var start: Date
    var end: Date
    var kcal: Double?
    var heartRate: Double?
}

/// Activité d'un jour : pas, énergie active et séances.
struct DayActivity: Hashable {
    var steps: Double
    var activeKcal: Double
    var workouts: [Workout]

    var isEmpty: Bool { steps <= 0 && activeKcal <= 0 && workouts.isEmpty }
}

/// Lecture de l'activité dans Santé (pas, énergie active, séances). Ne demande aucune autorisation :
/// c'est `HealthSync.requestAuthorization` qui le fait. Refusée ou absente, la lecture revient vide.
@Observable
final class HealthActivity {
    @ObservationIgnored private let client: HealthKitClient

    init(client: HealthKitClient = .shared) {
        self.client = client
    }

    func day(_ date: Date) async -> DayActivity {
        let empty = DayActivity(steps: 0, activeKcal: 0, workouts: [])
        guard HealthKitClient.isAvailable, let interval = Calendar.current.dateInterval(of: .day, for: date) else { return empty }
        async let steps = sum(.stepCount, unit: .count(), in: interval)
        async let energy = sum(.activeEnergyBurned, unit: .kilocalorie(), in: interval)
        async let workouts = workouts(in: interval)
        let list = Self.clipped(await workouts, to: date)
        return DayActivity(steps: await steps, activeKcal: await energy, workouts: list)
    }

    /// Énergie active par jour sur une période (débuts de journée → kcal). Vide si la lecture est refusée ou absente.
    func dailyActiveKcal(in interval: DateInterval) async -> [Date: Double] {
        guard HealthKitClient.isAvailable else { return [:] }
        return (try? await client.dailySums(.activeEnergyBurned, unit: .kilocalorie(), in: interval)) ?? [:]
    }

    /// Énergie au repos par jour sur une période (débuts de journée → kcal), mesurée par la montre.
    /// Vide si la lecture est refusée ou absente.
    func dailyRestingKcal(in interval: DateInterval) async -> [Date: Double] {
        guard HealthKitClient.isAvailable else { return [:] }
        return (try? await client.dailySums(.basalEnergyBurned, unit: .kilocalorie(), in: interval)) ?? [:]
    }

    private func sum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, in interval: DateInterval) async -> Double {
        (try? await client.sum(id, unit: unit, in: interval)) ?? 0
    }

    /// Séances de la période (non coupées à ses bornes).
    func workouts(in interval: DateInterval) async -> [Workout] {
        let found = (try? await client.workouts(in: interval)) ?? []
        return found.map {
            let energy = $0.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
            return Workout(id: $0.uuid, name: Self.workoutName($0.workoutActivityType), start: $0.startDate, end: $0.endDate,
                           kcal: energy, heartRate: nil)
        }
    }

    /// Séances coupées aux bornes du jour : celle de 23 h 30 à 0 h 30 apparaît des deux côtés de minuit,
    /// avec l'énergie au prorata de la durée gardée.
    static func clipped(_ workouts: [Workout], to day: Date, calendar: Calendar = .current) -> [Workout] {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [] }
        return workouts.compactMap { workout in
            let start = max(workout.start, interval.start)
            let end = min(workout.end, interval.end)
            guard start < end else { return nil }
            var part = workout
            part.start = start
            part.end = end
            let total = workout.end.timeIntervalSince(workout.start)
            if let kcal = workout.kcal, total > 0 { part.kcal = kcal * end.timeIntervalSince(start) / total }
            return part
        }
    }

    static func workoutName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .cycling: "Vélo"
        case .walking: "Marche"
        case .running: "Course"
        case .swimming: "Natation"
        case .hiking: "Randonnée"
        case .yoga: "Yoga"
        case .functionalStrengthTraining, .traditionalStrengthTraining: "Musculation"
        case .elliptical: "Elliptique"
        case .rowing: "Aviron"
        case .socialDance, .cardioDance: "Danse"
        case .highIntensityIntervalTraining: "Fractionné"
        default: "Sport"
        }
    }
}
