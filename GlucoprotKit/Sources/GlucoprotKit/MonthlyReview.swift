import Foundation
import UserNotifications

/// Bilan mensuel : le 1er du mois à 10 h, une notification invite à ouvrir le bilan de santé du mois écoulé.
enum MonthlyReview {
    static let prefix = "glucoprot.bilan."
    static let hour = 10
    /// Notifications programmées d'avance : l'app n'a pas besoin d'être rouverte pour les suivantes.
    static let scheduledCount = 3
    /// Le Bilan s'ouvre de lui-même à l'arrivée dans Analyse pendant 7 jours après la notification.
    static let openDays = 7
    /// Dernier mois dont le Bilan a été ouvert (`aaaa-mm`).
    static let openedKey = "glucoprot.bilan.opened"

    static let body = "Ce qui s'améliore et ce qui se dégrade sur le mois écoulé."

    private static let monthNames = ["janvier", "février", "mars", "avril", "mai", "juin", "juillet",
                                     "août", "septembre", "octobre", "novembre", "décembre"]

    /// Mois de la date au format `aaaa-mm`.
    static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    /// Les prochains 1ers du mois à 10 h (identifiant → heure).
    static func notifications(now: Date, calendar: Calendar = .current) -> [String: Date] {
        var planned: [String: Date] = [:]
        guard let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) else { return [:] }
        var offset = 0
        // Borne de sécurité : le premier 1er à venir est au plus au mois suivant.
        while planned.count < scheduledCount && offset < 6 {
            if let first = calendar.date(byAdding: .month, value: offset, to: thisMonth),
               let fire = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: first), fire > now {
                planned[prefix + monthKey(first, calendar: calendar)] = fire
            }
            offset += 1
        }
        return planned
    }

    /// Titre selon le mois écoulé, avec élision devant une voyelle : « d'octobre », « de mai ».
    static func title(firing: Date, calendar: Calendar = .current) -> String {
        let month = (calendar.component(.month, from: firing) + 10) % 12
        let name = monthNames[month]
        let vowels = "aeiouyàâéèêîôû"
        let elide = name.first.map { vowels.contains($0) } ?? false
        return "Ton bilan \(elide ? "d'" : "de ")\(name) est prêt"
    }

    /// Vrai si le Bilan doit s'ouvrir : activé, depuis le 1er à 10 h, pendant 7 jours, une seule fois par mois.
    static func shouldOpen(now: Date, lastOpened: String?, enabled: Bool, calendar: Calendar = .current) -> Bool {
        guard enabled, lastOpened != monthKey(now, calendar: calendar),
              let first = calendar.date(from: calendar.dateComponents([.year, .month], from: now)),
              let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: first),
              let end = calendar.date(byAdding: .day, value: openDays, to: start) else { return false }
        return now >= start && now < end
    }

    /// Appelé au retour au premier plan et quand le réglage change : programme les prochains 1ers, retire les autres.
    /// Même règle que le rappel de pesée : une seule des deux apps notifie (`NotificationRole`). Désactivé : tout est retiré.
    static func reschedule(enabled: Bool, now: Date = .now) {
        guard NotificationRole.current == .schedules else {
            NotificationRole.cancelPendingIfBannersOnly()
            return
        }
        let planned = enabled ? notifications(now: now) : [:]
        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            let stale = pending.filter { planned[$0] == nil }
            if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
            let delivered = Set(await center.deliveredNotifications().map(\.request.identifier))
            let planned = planned.filter { !delivered.contains($0.key) && !pending.contains($0.key) }
            guard !planned.isEmpty else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            for (id, date) in planned {
                let delay = date.timeIntervalSinceNow
                guard delay > 0 else { continue }
                let content = UNMutableNotificationContent()
                content.title = title(firing: date)
                content.body = body
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}
