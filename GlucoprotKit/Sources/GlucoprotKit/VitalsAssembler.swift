import Foundation

/// Échantillon de sommeil tel que Santé le fournit (une source, une phase).
struct SleepSample: Hashable {
    enum Stage { case inBed, asleep, core, deep, rem, awake }

    var start: Date
    var end: Date
    var stage: Stage
}

/// Données brutes lues dans Santé, avant regroupement par jour.
struct RawVitals {
    var interval: DateInterval
    /// Statistiques par heure ; oxygène déjà en % (0–100).
    var heartRate: [StatBucket]
    var heartRateVariability: [StatBucket]
    var oxygen: [StatBucket]
    var respiratoryRate: [StatBucket]
    /// Valeurs journalières : début de jour → valeur.
    var restingHeartRate: [Date: Double]
    var wristTemperature: [Date: Double]
    var vo2Max: [Date: Double]
    var systolic: [Date: Double]
    var diastolic: [Date: Double]
    var steps: [Date: Double]
    var activeKcal: [Date: Double]
    var sleep: [SleepSample]
    var heartEvents: [HeartEvent]
    var workouts: [DateInterval]
}

/// Assemblage pur (sans HealthKit) des mesures brutes en une `DailyVitals` par jour calendaire.
enum VitalsAssembler {
    /// Écart maximal d'éveil à l'intérieur d'une même nuit.
    private static let maxAwakeGap: TimeInterval = 2 * 3600

    // MARK: - Intervalles

    /// Union d'intervalles (chevauchements et contacts fusionnés), triée.
    private static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    private static func minutes(_ intervals: [DateInterval]) -> Double {
        union(intervals).reduce(0) { $0 + $1.duration } / 60
    }

    private static func interval(_ sample: SleepSample) -> DateInterval? {
        sample.end > sample.start ? DateInterval(start: sample.start, end: sample.end) : nil
    }

    // MARK: - Nuits

    /// Nuits de sommeil, toutes sources confondues, rattachées au début du jour de leur fin.
    static func nights(_ samples: [SleepSample], calendar: Calendar = .current) -> [Date: SleepNight] {
        let asleepStages: Set<SleepSample.Stage> = [.asleep, .core, .deep, .rem]
        let asleep = samples.filter { asleepStages.contains($0.stage) && $0.end > $0.start }

        // Blocs : intervalles endormis fusionnés, séparés par plus de 2 h d'éveil.
        var blocks: [DateInterval] = []
        for item in union(asleep.compactMap(interval)) {
            if let last = blocks.last, item.start.timeIntervalSince(last.end) <= maxAwakeGap {
                blocks[blocks.count - 1] = DateInterval(start: last.start, end: item.end)
            } else {
                blocks.append(item)
            }
        }

        var result: [Date: SleepNight] = [:]
        for block in blocks {
            let inBlock = asleep.filter { $0.start < block.end && $0.end > block.start }
            let asleepMinutes = minutes(inBlock.compactMap(interval))
            let day = calendar.startOfDay(for: block.end)
            if let existing = result[day], existing.asleepMinutes >= asleepMinutes { continue }

            func stageMinutes(_ stage: SleepSample.Stage) -> Double {
                minutes(inBlock.filter { $0.stage == stage }.compactMap(interval))
            }
            let hasStages = inBlock.contains { $0.stage == .core || $0.stage == .deep || $0.stage == .rem }
            let stages = hasStages
                ? SleepStages(deep: stageMinutes(.deep), rem: stageMinutes(.rem), core: stageMinutes(.core))
                : nil
            result[day] = SleepNight(start: block.start, end: block.end, asleepMinutes: asleepMinutes, stages: stages)
        }
        return result
    }

    /// Période de la nuit qui se termine ce jour-là : le sommeil de Santé, sinon 0 h – 6 h.
    static func nightWindow(endingOn day: Date, sleep: SleepNight?, calendar: Calendar = .current) -> DateInterval {
        if let sleep, sleep.end > sleep.start {
            return DateInterval(start: sleep.start, end: sleep.end)
        }
        let start = calendar.startOfDay(for: day)
        let six = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: start) ?? start.addingTimeInterval(6 * 3600)
        return DateInterval(start: start, end: six)
    }

    // MARK: - Statistiques

    /// Moyenne pondérée par la durée de chevauchement de chaque seau avec la fenêtre.
    static func average(_ buckets: [StatBucket], in window: DateInterval) -> Double? {
        var weighted = 0.0
        var total = 0.0
        for bucket in buckets {
            let overlap = min(bucket.end, window.end).timeIntervalSince(max(bucket.start, window.start))
            guard overlap > 0 else { continue }
            weighted += bucket.average * overlap
            total += overlap
        }
        return total > 0 ? weighted / total : nil
    }

    /// Plus petite valeur des seaux qui touchent la fenêtre.
    static func minimum(_ buckets: [StatBucket], in window: DateInterval) -> Double? {
        buckets
            .filter { min($0.end, window.end) > max($0.start, window.start) }
            .map { $0.minimum ?? $0.average }
            .min()
    }

    // MARK: - Jours

    /// Un `DailyVitals` par jour calendaire de l'intervalle ayant au moins une valeur.
    static func days(_ raw: RawVitals, calendar: Calendar = .current) -> [DailyVitals] {
        let nights = nights(raw.sleep, calendar: calendar)

        // Les dictionnaires journaliers sont recalés sur le début de jour.
        func byDay(_ values: [Date: Double]) -> [Date: Double] {
            Dictionary(values.map { (calendar.startOfDay(for: $0.key), $0.value) }) { _, last in last }
        }
        let resting = byDay(raw.restingHeartRate)
        let temperature = byDay(raw.wristTemperature)
        let vo2 = byDay(raw.vo2Max)
        let systolic = byDay(raw.systolic)
        let diastolic = byDay(raw.diastolic)
        let steps = byDay(raw.steps)
        let kcal = byDay(raw.activeKcal)

        var result: [DailyVitals] = []
        var day = calendar.startOfDay(for: raw.interval.start)
        while day < raw.interval.end {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            defer { day = next }
            let dayWindow = DateInterval(start: day, end: next)
            let sleep = nights[day]
            let night = nightWindow(endingOn: day, sleep: sleep, calendar: calendar)

            var value = DailyVitals(day: day)
            value.restingHeartRate = resting[day]
            value.nightHeartRate = average(raw.heartRate, in: night)
            value.hrvNight = average(raw.heartRateVariability, in: night)
            value.hrvDay = average(raw.heartRateVariability, in: dayWindow)
            value.sleep = sleep
            value.oxygenMean = average(raw.oxygen, in: night)
            value.oxygenMin = minimum(raw.oxygen, in: night)
            value.respiratoryRate = average(raw.respiratoryRate, in: night)
            value.wristTemperature = temperature[day]
            value.vo2Max = vo2[day]
            value.systolic = systolic[day]
            value.diastolic = diastolic[day]
            value.heartEvents = raw.heartEvents.filter { $0.date >= day && $0.date < next }
            value.steps = steps[day]
            value.activeKcal = kcal[day]

            let overlaps = raw.workouts.compactMap { $0.intersection(with: dayWindow) }.filter { $0.duration > 0 }
            value.workoutMinutes = overlaps.isEmpty ? nil : overlaps.reduce(0) { $0 + $1.duration } / 60

            if hasAnyValue(value) { result.append(value) }
        }
        return result
    }

    private static func hasAnyValue(_ v: DailyVitals) -> Bool {
        let numbers: [Double?] = [v.restingHeartRate, v.nightHeartRate, v.hrvNight, v.hrvDay, v.oxygenMean, v.oxygenMin,
                                  v.respiratoryRate, v.wristTemperature, v.vo2Max, v.systolic, v.diastolic,
                                  v.steps, v.activeKcal, v.workoutMinutes]
        return v.sleep != nil || !v.heartEvents.isEmpty || numbers.contains { $0 != nil }
    }
}
