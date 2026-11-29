import Foundation

// Repas sauté ou différé pour un jour donné (boutons de l'écran Principal : « Pas de petit-déjeuner », « Déjeuner
// différé »). Sauté : l'habitude de ce repas n'existe plus ce jour-là, donc ni pré-bolus, ni dose de repas, ni
// alerte « pas de montée à l'heure habituelle ». Différé : la même habitude, à l'heure choisie. Un épisode déjà
// ouvert pour ce repas est arrêté (`MealPlanner.step`) : plus aucune dose. Fonctions pures et petit fichier à part.

/// Changement décidé par l'utilisateur pour un repas principal d'un jour.
public struct MealDayChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case skipped, deferred }

    /// Jour local « AAAA-MM-JJ ».
    public var day: String
    public var moment: MealMoment
    public var kind: Kind
    /// Différé : nouvelle heure du repas, en minutes depuis minuit (heure locale).
    public var minutes: Int?
    public var createdAt: Date

    public init(day: String, moment: MealMoment, kind: Kind, minutes: Int? = nil, createdAt: Date = Date()) {
        self.day = day
        self.moment = moment
        self.kind = kind
        self.minutes = minutes
        self.createdAt = createdAt
    }

    /// Différé sans heure lisible : traité comme sauté (dans le doute, pas de dose).
    public var isSkipped: Bool { kind == .skipped || deferredMinutes == nil }

    public var deferredMinutes: Int? {
        guard kind == .deferred, let minutes, (0..<1440).contains(minutes) else { return nil }
        return minutes
    }
}

public enum MealDayChanges {
    /// Seuls les repas principaux se sautent ou se diffèrent.
    public static let moments: [MealMoment] = [.breakfast, .lunch, .dinner]

    /// Jour local « AAAA-MM-JJ » d'une date, comme dans `MealDayChange.day`.
    public static func dayName(_ date: Date, timeZone: TimeZone) -> String {
        GhostInputStore.dayName(date, timeZone: timeZone)
    }

    /// Le changement en vigueur pour ce repas ce jour-là (le plus récent), nil sans changement.
    public static func change(for moment: MealMoment, on date: Date, timeZone: TimeZone,
                              in changes: [MealDayChange]) -> MealDayChange? {
        let day = GhostInputStore.dayName(date, timeZone: timeZone)
        return changes.filter { $0.day == day && $0.moment == moment }.max { $0.createdAt < $1.createdAt }
    }

    /// Habitudes du jour de `date` : repas sautés retirés, repas différés à leur nouvelle heure. Les habitudes de
    /// l'autre type de jour ne sont pas touchées (elles ne servent pas ce jour-là).
    public static func apply(_ habits: [MealHabit], changes: [MealDayChange], on date: Date,
                             timeZone: TimeZone) -> [MealHabit] {
        guard !changes.isEmpty else { return habits }
        let kind = DayKind.of(date, timeZone: timeZone)
        return habits.compactMap { habit in
            guard habit.dayKind == kind,
                  let change = change(for: habit.moment, on: date, timeZone: timeZone, in: changes) else { return habit }
            guard let minutes = change.deferredMinutes else { return nil }
            var moved = habit
            moved.usualStart = DateComponents(hour: minutes / 60, minute: minutes % 60)
            return moved
        }
    }
}

/// Changements enregistrés (fichier à côté du journal). Les jours passés sont oubliés à chaque écriture.
public final class MealDayChangeStore: @unchecked Sendable {
    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("meal-day-changes.json")
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = MealDayChangeStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Tous les changements enregistrés (fichier absent ou illisible : aucun).
    public var changes: [MealDayChange] {
        lock.withLock { read() }
    }

    /// Enregistre le changement d'un repas (remplace celui du même repas le même jour). Refusé : collation, jour
    /// mal formé, différé sans heure valide.
    @discardableResult
    public func set(_ change: MealDayChange, today: String) -> Bool {
        guard MealDayChanges.moments.contains(change.moment), VacationStore.valid(change.day),
              change.kind == .skipped || change.deferredMinutes != nil else { return false }
        return lock.withLock {
            var all = read().filter { $0.day >= today && !($0.day == change.day && $0.moment == change.moment) }
            all.append(change)
            return write(all)
        }
    }

    /// Rétablit le repas habituel.
    @discardableResult
    public func remove(moment: MealMoment, day: String, today: String) -> Bool {
        lock.withLock {
            write(read().filter { $0.day >= today && !($0.day == day && $0.moment == moment) })
        }
    }

    private func read() -> [MealDayChange] {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([MealDayChange].self, from: $0) } ?? []
    }

    private func write(_ all: [MealDayChange]) -> Bool {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? JSONEncoder().encode(all).write(to: fileURL, options: .atomic)) != nil
    }
}
