import Foundation

/// Cache local des mesures de la montre (730 jours), pour ne relire Santé que depuis les derniers jours.
struct VitalsCache: Codable, Equatable {
    /// Trié par jour croissant.
    var days: [DailyVitals]
    var updatedAt: Date?

    /// Jours gardés : 1 an + la période précédente.
    static let horizonDays = 730
    /// Une mesure n'existe dans l'app que si Santé en a une valeur sur ces derniers jours.
    static let presenceDays = 30
    /// Jours relus avant `updatedAt`.
    static let rereadDays = 2

    init(days: [DailyVitals] = [], updatedAt: Date? = nil) {
        self.days = days
        self.updatedAt = updatedAt
    }

    /// Mesures présentes (vue d'ensemble, aucun réglage « montre »). Vide si la lecture de l'activité est coupée.
    func present(now: Date, readEnabled: Bool, calendar: Calendar = .current) -> Set<Vital> {
        guard readEnabled else { return [] }
        let recent = recentDays(now: now, calendar: calendar)
        return Set(Vital.allCases.filter { vital in recent.contains { $0.value(vital) != nil } })
    }

    /// Vrai si Santé contient des phases du sommeil sur les 30 derniers jours.
    func hasSleepStages(now: Date, calendar: Calendar = .current) -> Bool {
        recentDays(now: now, calendar: calendar).contains { $0.sleep?.stages != nil }
    }

    /// Début de la relecture : 730 jours au premier passage, ensuite `updatedAt` − 2 jours (jamais avant − 730 jours).
    func readStart(now: Date, calendar: Calendar = .current) -> Date {
        let floor = calendar.date(byAdding: .day, value: -Self.horizonDays, to: calendar.startOfDay(for: now))!
        guard let updatedAt else { return floor }
        let start = calendar.date(byAdding: .day, value: -Self.rereadDays, to: calendar.startOfDay(for: updatedAt))!
        return max(start, floor)
    }

    /// Remplace les jours relus, retire ceux au-delà de 730 jours, trie par jour.
    func merging(_ fresh: [DailyVitals], now: Date, calendar: Calendar = .current) -> VitalsCache {
        let floor = calendar.date(byAdding: .day, value: -Self.horizonDays, to: calendar.startOfDay(for: now))!
        var byDay: [Date: DailyVitals] = [:]
        for item in days { byDay[calendar.startOfDay(for: item.day)] = item }
        for item in fresh { byDay[calendar.startOfDay(for: item.day)] = item }
        let kept = byDay.filter { $0.key >= floor }.map(\.value).sorted { $0.day < $1.day }
        return VitalsCache(days: kept, updatedAt: now)
    }

    func day(_ date: Date, calendar: Calendar = .current) -> DailyVitals? {
        days.first { calendar.isDate($0.day, inSameDayAs: date) }
    }

    func days(in interval: DateInterval) -> [DailyVitals] {
        days.filter { interval.contains($0.day) }
    }

    /// Jours des `presenceDays` derniers jours, aujourd'hui compris.
    private func recentDays(now: Date, calendar: Calendar) -> [DailyVitals] {
        let start = calendar.date(byAdding: .day, value: -(Self.presenceDays - 1), to: calendar.startOfDay(for: now))!
        return days.filter { $0.day >= start }
    }

    // MARK: Fichier

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("vitals-cache.json")
    }

    /// Cache vide si le fichier est absent ou illisible.
    static func load(from url: URL = defaultURL) -> VitalsCache {
        guard let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(VitalsCache.self, from: data) else { return VitalsCache() }
        return cache
    }

    func save(to url: URL = defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
