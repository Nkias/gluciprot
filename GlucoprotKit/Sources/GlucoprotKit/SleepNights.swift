import Foundation

/// Nuits myAir gardées dans les données de Gluciprote (`Store.sleepNights`) : elles restent après une relance ou une
/// déconnexion, et l'historique s'allonge au-delà des 30 jours que myAir renvoie à chaque lecture.
enum SleepNights {
    /// Nuits gardées plus celles reçues, une par jour, de la plus ancienne à la plus récente. Une nuit reçue remplace
    /// celle du même jour (myAir la complète le lendemain) ; une nuit absente de la lecture n'est jamais retirée.
    static func merged(_ kept: [MyAirNight], _ incoming: [MyAirNight]) -> [MyAirNight] {
        var byDay = Dictionary(kept.map { ($0.startDate, $0) }, uniquingKeysWith: { _, last in last })
        for night in incoming { byDay[night.startDate] = night }
        return byDay.values.sorted { $0.startDate < $1.startDate }
    }
}

/// Moyennes des nuits d'une période (carte Sommeil de Suivi). Les valeurs absentes d'une nuit sont ignorées.
struct SleepStats: Equatable {
    /// Seuil d'observance habituel de la PPC : au moins 4 h de masque.
    static let compliantMinutes = 4.0 * 60

    let nights: Int
    let averageHours: Double?
    let averageAHI: Double?
    let averageScore: Double?
    let averageLeak: Double?
    let compliantNights: Int

    /// nil : aucune nuit dans la période.
    static func make(nights: [MyAirNight], in interval: DateInterval, calendar: Calendar = .current) -> SleepStats? {
        let inPeriod = nights.filter { night in night.day(calendar).map { interval.contains($0) } ?? false }
        guard !inPeriod.isEmpty else { return nil }
        func average(_ values: [Double?]) -> Double? {
            let known = values.compactMap { $0 }
            return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        }
        return SleepStats(nights: inPeriod.count,
                          averageHours: average(inPeriod.map(\.totalUsage)).map { $0 / 60 },
                          averageAHI: average(inPeriod.map(\.ahi)),
                          averageScore: average(inPeriod.map(\.sleepScore)),
                          averageLeak: average(inPeriod.map(\.leakPercentile)),
                          compliantNights: inPeriod.filter { ($0.totalUsage ?? 0) >= compliantMinutes }.count)
    }
}

extension MyAirNight {
    /// Jour de la nuit à midi dans ce calendrier (le jour où la nuit commence).
    func day(_ calendar: Calendar) -> Date? {
        let parts = startDate.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}
