import UserNotifications

/// Qui programme les notifications de l'alcool, de l'insuline sans repas et du rappel de pesée, sur un téléphone où les deux apps
/// tournent : une seule fois, pas une par app. Même règle que l'écriture dans Santé (`HealthRole`) : Gluciprote
/// dans Loop programme toujours ; l'app seule seulement si Loop n'a pas donné signe de vie depuis 7 jours.
/// Les bandeaux restent dans les deux apps.
enum NotificationRole: Equatable {
    case schedules
    case bannersOnly

    static func resolve(inLoop: Bool, inLoopHeartbeat: Date?, now: Date) -> NotificationRole {
        HealthRole.resolve(current: inLoop ? .inLoop : .standalone, inLoopHeartbeat: inLoopHeartbeat, now: now) == .writer
            ? .schedules : .bannersOnly
    }

    /// Rôle de l'app en cours (Gluciprote seule ou dans Loop).
    static var current: NotificationRole {
        resolve(inLoop: !Store.isStandaloneApp, inLoopHeartbeat: HealthSync.inLoopHeartbeat, now: .now)
    }

    /// Notifications soumises à ce rôle (`AlcoholReminder`, `UnmatchedInsulin`, `WeightReminder`, îlot dynamique, alertes de santé, bilan mensuel).
    private static let prefixes = ["glucoprot.alcohol.", "glucoprot.unmatchedInsulin.", "glucoprot.weight.", "glucoprot.island.", HealthAlerts.prefix, MonthlyReview.prefix]

    static func isOwned(_ identifier: String) -> Bool { prefixes.contains { identifier.hasPrefix($0) } }

    /// App seule passée en lecture seule : ses notifications en attente sont retirées, Loop programme les siennes.
    static func cancelPendingIfBannersOnly() {
        guard current == .bannersOnly else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter(isOwned)
            if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
        }
    }
}
