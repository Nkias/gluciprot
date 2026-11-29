import Foundation
import HealthKit
import Observation
import UIKit

/// Lecture des mesures de la montre dans Santé (lecture seule). Un type refusé revient vide.
extension HealthKitClient {
    /// Statistiques par tranche (heure ou jour) : moyenne, plus `discreteMin` / `discreteMax` selon `options`.
    func statistics(_ id: HKQuantityTypeIdentifier, unit: HKUnit, in interval: DateInterval,
                    every: DateComponents, options: HKStatisticsOptions) async throws -> [StatBucket] {
        let calendar = Calendar.current
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate),
            options: options.union(.discreteAverage),
            anchorDate: calendar.startOfDay(for: interval.start), intervalComponents: every)
        var buckets: [StatBucket] = []
        try await descriptor.result(for: store).enumerateStatistics(from: interval.start, to: interval.end) { statistics, _ in
            guard let average = statistics.averageQuantity()?.doubleValue(for: unit) else { return }
            buckets.append(StatBucket(start: statistics.startDate, end: statistics.endDate, average: average,
                                      minimum: statistics.minimumQuantity()?.doubleValue(for: unit),
                                      maximum: statistics.maximumQuantity()?.doubleValue(for: unit)))
        }
        return buckets
    }

    /// Moyenne par jour, indexée par début de journée.
    func dailyAverages(_ id: HKQuantityTypeIdentifier, unit: HKUnit, in interval: DateInterval) async throws -> [Date: Double] {
        let calendar = Calendar.current
        let buckets = try await statistics(id, unit: unit, in: interval, every: DateComponents(day: 1), options: .discreteAverage)
        return Dictionary(buckets.map { (calendar.startOfDay(for: $0.start), $0.average) }, uniquingKeysWith: { $1 })
    }

    /// Échantillons de sommeil (toutes sources) qui chevauchent la période.
    func sleepSamples(in interval: DateInterval) async throws -> [SleepSample] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end)
        let descriptor = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
                                                 sortDescriptors: [SortDescriptor(\.startDate)])
        return try await descriptor.result(for: store).compactMap { sample in
            guard let value = HKCategoryValueSleepAnalysis(rawValue: sample.value) else { return nil }
            let stage: SleepSample.Stage
            switch value {
            case .inBed: stage = .inBed
            case .awake: stage = .awake
            case .asleepCore: stage = .core
            case .asleepDeep: stage = .deep
            case .asleepREM: stage = .rem
            default: stage = .asleep
            }
            return SleepSample(start: sample.startDate, end: sample.endDate, stage: stage)
        }
    }

    /// Événements cardiaques signalés par la montre (élevé, bas, irrégulier).
    func heartEvents(in interval: DateInterval) async throws -> [HeartEvent] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end)
        let kinds: [(HKCategoryTypeIdentifier, HeartEvent.Kind)] = [
            (.highHeartRateEvent, .high), (.lowHeartRateEvent, .low), (.irregularHeartRhythmEvent, .irregular),
        ]
        var events: [HeartEvent] = []
        for (id, kind) in kinds {
            let descriptor = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(id), predicate: predicate)],
                                                     sortDescriptors: [SortDescriptor(\.startDate)])
            let samples = (try? await descriptor.result(for: store)) ?? []
            events += samples.map { HeartEvent(kind: kind, date: $0.startDate) }
        }
        return events.sorted { $0.date < $1.date }
    }
}

/// Mesures de la montre : cache local, relu depuis Santé au premier plan.
@MainActor
@Observable
final class HealthVitals {
    static let shared = HealthVitals()

    private(set) var cache: VitalsCache
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private let client = HealthKitClient.shared

    init(cache: VitalsCache = VitalsCache.load()) {
        self.cache = cache
    }

    /// Mesures présentes (vide si « Lire l'activité » est coupé).
    func present(settings: Settings, now: Date = .now) -> Set<Vital> {
        cache.present(now: now, readEnabled: settings.readEnabled)
    }

    /// Courbe du cœur d'une période : moyenne par tranche de `minutes`, et cœur au repos moyen des jours de la période.
    /// Lecture directe de Santé, sans cache ; vide si l'accès est refusé ou sans donnée.
    func heartCurve(in interval: DateInterval, every minutes: Int) async -> (points: [StatBucket], resting: Double?) {
        guard HealthKitClient.isAvailable else { return ([], nil) }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let client = self.client
        async let points = (try? client.statistics(.heartRate, unit: bpm, in: interval, every: DateComponents(minute: minutes),
                                                   options: [.discreteAverage, .discreteMin, .discreteMax])) ?? []
        async let resting = (try? client.dailyAverages(.restingHeartRate, unit: bpm, in: interval)) ?? [:]
        let found = await points
        guard !found.isEmpty else { return ([], nil) }
        let days = Array(await resting.values)
        return (found, days.isEmpty ? nil : days.reduce(0, +) / Double(days.count))
    }

    /// Relit Santé depuis le dernier passage (moins 2 jours) et met à jour le cache.
    func refresh(settings: Settings) async {
        guard HealthKitClient.isAvailable, settings.readEnabled, !refreshing,
              UIApplication.shared.applicationState == .active else { return }
        refreshing = true
        defer { refreshing = false }
        let now = Date.now
        let interval = DateInterval(start: cache.readStart(now: now), end: now)
        let client = self.client
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let hourly = DateComponents(hour: 1)
        let daily = DateComponents(day: 1)

        async let heart = (try? client.statistics(.heartRate, unit: bpm, in: interval, every: hourly,
                                                  options: [.discreteAverage, .discreteMin, .discreteMax])) ?? []
        async let variability = (try? client.statistics(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli),
                                                        in: interval, every: hourly, options: .discreteAverage)) ?? []
        async let oxygenRaw = (try? client.statistics(.oxygenSaturation, unit: .percent(), in: interval, every: hourly,
                                                      options: [.discreteAverage, .discreteMin])) ?? []
        async let respiration = (try? client.statistics(.respiratoryRate, unit: bpm, in: interval, every: hourly,
                                                        options: .discreteAverage)) ?? []
        async let resting = (try? client.dailyAverages(.restingHeartRate, unit: bpm, in: interval)) ?? [:]
        async let temperature = (try? client.dailyAverages(.appleSleepingWristTemperature, unit: .degreeCelsius(), in: interval)) ?? [:]
        async let vo2 = (try? client.dailyAverages(.vo2Max, unit: HKUnit(from: "ml/kg*min"), in: interval)) ?? [:]
        async let systolic = (try? client.dailyAverages(.bloodPressureSystolic, unit: .millimeterOfMercury(), in: interval)) ?? [:]
        async let diastolic = (try? client.dailyAverages(.bloodPressureDiastolic, unit: .millimeterOfMercury(), in: interval)) ?? [:]
        async let steps = (try? client.dailySums(.stepCount, unit: .count(), in: interval)) ?? [:]
        async let energy = (try? client.dailySums(.activeEnergyBurned, unit: .kilocalorie(), in: interval)) ?? [:]
        async let sleep = (try? client.sleepSamples(in: interval)) ?? []
        async let events = (try? client.heartEvents(in: interval)) ?? []
        async let workouts = (try? client.workouts(in: interval)) ?? []

        // L'oxygène arrive en fraction (0–1) : l'assembleur le veut en % (0–100).
        let oxygen = await oxygenRaw.map {
            StatBucket(start: $0.start, end: $0.end, average: $0.average * 100,
                       minimum: $0.minimum.map { $0 * 100 }, maximum: $0.maximum.map { $0 * 100 })
        }
        let raw = await RawVitals(
            interval: interval, heartRate: heart, heartRateVariability: variability, oxygen: oxygen,
            respiratoryRate: respiration, restingHeartRate: resting, wristTemperature: temperature, vo2Max: vo2,
            systolic: systolic, diastolic: diastolic, steps: steps, activeKcal: energy, sleep: sleep,
            heartEvents: events, workouts: workouts.map { DateInterval(start: $0.startDate, end: max($0.endDate, $0.startDate)) })
        let fresh = VitalsAssembler.days(raw)
        cache = cache.merging(fresh, now: now)
        cache.save()
    }
}
