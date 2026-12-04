import Foundation

// Bouton « Alertes » des Réglages de Loop (demande de Caroline du 01/12/2026, précisée le 04/12/2026) : coupe pour une
// durée choisie toutes les notifications de Loop et de Gluciprote, SAUF celles d'hypo (glycémie basse, basse prévue,
// chute rapide, garde anti-hypo de Loop). Les alertes reviennent seules à la fin de la durée.

public enum AlertsMuteDuration: String, CaseIterable, Identifiable, Sendable {
    case oneHour, fourHours, untilMorning, untilReactivated

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .oneHour: return "1 h"
        case .fourHours: return "4 h"
        case .untilMorning: return "Jusqu'à demain 7 h"
        case .untilReactivated: return "Jusqu'à ce que je les réactive"
        }
    }

    /// Fin de la coupure ; `distantFuture` pour « jusqu'à ce que je les réactive ».
    public func end(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .oneHour: return now.addingTimeInterval(3600)
        case .fourHours: return now.addingTimeInterval(4 * 3600)
        case .untilMorning:
            let today7 = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: now) ?? now.addingTimeInterval(8 * 3600)
            return today7 > now.addingTimeInterval(60) ? today7 : calendar.date(byAdding: .day, value: 1, to: today7) ?? today7
        case .untilReactivated: return .distantFuture
        }
    }
}

public final class AlertsMuteStore: @unchecked Sendable {
    public static let key = "loopv4.alertsMutedUntil"
    public static let didChange = Notification.Name("LoopV4AlertsMuteDidChange")

    /// Notifications toujours montrées : hypo (Gluciprote), chute rapide, garde anti-hypo de Loop.
    public static let keptIdentifiers: Set<String> = [
        "loopv4.hypoGuard", "glucoprot.hypoNow", "glucoprot.hypo", "glucoprot.fastFall",
    ]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    /// Fin de la coupure en cours, nil si les alertes sont actives.
    public func mutedUntil(now: Date = Date()) -> Date? {
        guard let end = defaults.object(forKey: Self.key) as? Date, end > now else { return nil }
        return end
    }

    public func isMuted(now: Date = Date()) -> Bool { mutedUntil(now: now) != nil }

    public func mute(_ duration: AlertsMuteDuration, now: Date = Date(), calendar: Calendar = .current) {
        defaults.set(duration.end(from: now, calendar: calendar), forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    public func unmute() {
        defaults.removeObject(forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    public static func isKept(_ identifier: String) -> Bool { keptIdentifiers.contains(identifier) }

    /// La notification doit-elle partir ? `fireDate` : heure prévue (nil : tout de suite). Une notification prévue
    /// après la fin de la coupure part normalement.
    public func shouldDeliver(identifier: String, fireDate: Date?, now: Date = Date()) -> Bool {
        guard let end = mutedUntil(now: now), !Self.isKept(identifier) else { return true }
        return (fireDate ?? now) >= end
    }

    /// « Coupées jusqu'à 7:00 » / « Coupées jusqu'à réactivation ».
    public static func statusText(until end: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        if end == .distantFuture || end.timeIntervalSince(now) > 30 * 24 * 3600 { return "Coupées jusqu'à réactivation" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        f.dateFormat = calendar.isDate(end, inSameDayAs: now) ? "HH:mm" : "EEEE HH:mm"
        return "Coupées jusqu'à " + f.string(from: end)
    }
}
