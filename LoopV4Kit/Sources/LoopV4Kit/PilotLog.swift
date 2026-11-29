import Foundation

/// Journal de qui pilotait la pompe (mode de boucle et algorithme), pour la bande « Boucle » de l'onglet Suivi.
/// Une ligne à chaque changement ; 100 jours gardés. Affichage seulement.
public final class PilotLog: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var date: Date
        /// « Boucle ouverte », « Semi-fermée · Trio », « Fermée · Gluciprote », « PDM »…
        public var label: String
    }

    public struct Period: Equatable, Sendable {
        public var start: Date, end: Date
        public var label: String
    }

    public static let shared = PilotLog()
    public static let keptDays = 100.0

    private let url: URL?
    private let lock = NSLock()
    private var cache: [Entry]?

    public init(url: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: GhostJournal.appGroup)?
                    .appendingPathComponent("pilot-log.json")) {
        self.url = url
    }

    private func load() -> [Entry] {
        if let cache { return cache }
        let entries = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        cache = entries
        return entries
    }

    /// Note l'état courant ; n'écrit que s'il a changé.
    public func note(_ label: String, now: Date) {
        lock.lock(); defer { lock.unlock() }
        var entries = load()
        guard entries.last?.label != label else { return }
        entries.append(Entry(date: now, label: label))
        // Les lignes de plus de 100 jours partent, sauf la dernière (l'état en cours).
        let recent = entries.dropLast().filter { now.timeIntervalSince($0.date) <= Self.keptDays * 86400 }
        entries = recent + entries.suffix(1)
        cache = entries
        if let url, let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }

    /// Périodes entre `start` et `end` (la dernière court jusqu'à `end`). Avant la première ligne : rien de connu.
    public func periods(start: Date, end: Date) -> [Period] {
        lock.lock(); defer { lock.unlock() }
        return Self.periods(load(), start: start, end: end)
    }

    static func periods(_ entries: [Entry], start: Date, end: Date) -> [Period] {
        let sorted = entries.sorted { $0.date < $1.date }
        var out: [Period] = []
        for (index, entry) in sorted.enumerated() {
            let next = index + 1 < sorted.count ? sorted[index + 1].date : end
            let from = max(entry.date, start), to = min(next, end)
            if from < to { out.append(Period(start: from, end: to, label: entry.label)) }
        }
        return out
    }
}
