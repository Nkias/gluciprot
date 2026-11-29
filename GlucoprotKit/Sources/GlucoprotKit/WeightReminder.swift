import SwiftUI
import UserNotifications

/// Rappel de pesée : 7 jours sans pesée, bandeau en haut de Suivi et notification locale,
/// une seule par période de 7 jours (à 9 h, 7, 14, 21… jours après le jour de la dernière pesée).
enum WeightReminder {
    static let interval = 7
    /// Rappels programmés d'avance : l'app n'a pas besoin d'être rouverte pour les suivants.
    static let scheduledCount = 4
    static let hour = 9

    /// Vrai à partir du 7e jour après celui de la dernière pesée. Faux sans pesée (profil non renseigné).
    static func isDue(entries: [WeightEntry], now: Date, calendar: Calendar = .current) -> Bool {
        guard let last = WeightTrend.latest(entries) else { return false }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: last.date), to: calendar.startOfDay(for: now)).day ?? 0
        return days >= interval
    }

    /// Notifications à venir (identifiant → heure) : une par période de 7 jours depuis la dernière pesée, les
    /// prochaines encore à venir. Une nouvelle pesée les remplace toutes (`reschedule`).
    static func notifications(entries: [WeightEntry], now: Date, calendar: Calendar = .current) -> [String: Date] {
        guard let last = WeightTrend.latest(entries) else { return [:] }
        let start = calendar.startOfDay(for: last.date)
        var planned: [String: Date] = [:]
        var period = 1
        // Borne de sécurité : au plus quelques années de périodes passées sont parcourues.
        while planned.count < scheduledCount && period < 400 {
            if let day = calendar.date(byAdding: .day, value: period * interval, to: start),
               let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), date > now {
                planned[identifier(day, calendar: calendar)] = date
            }
            period += 1
        }
        return planned
    }

    static let prefix = "glucoprot.weight."

    private static func identifier(_ day: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "\(prefix)%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    static let title = "Pèse-toi aujourd'hui"
    static let message = "Aucune pesée depuis 7 jours : note ton poids dans Suivi pour garder la courbe à jour."

    /// Appelé à chaque changement des pesées et au retour au premier plan : programme les rappels à venir, retire les autres.
    /// Même règle que l'alcool : une seule des deux apps notifie (`NotificationRole`).
    static func reschedule(entries: [WeightEntry], now: Date = .now) {
        guard NotificationRole.current == .schedules else {
            NotificationRole.cancelPendingIfBannersOnly()
            return
        }
        let planned = notifications(entries: entries, now: now)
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
                content.title = title
                content.body = message
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// Bandeau en haut de Suivi après 7 jours sans pesée, avec un bouton pour saisir le poids. La feuille de saisie
/// est attachée à la liste de Suivi (`entering`) : le bandeau disparaît dès la pesée enregistrée.
struct WeightReminderBanner: View {
    @Environment(Store.self) private var store
    /// Lu dans `body` : le bandeau apparaît au retour au premier plan, le 7e jour.
    @Environment(\.scenePhase) private var scenePhase
    @Binding var entering: Bool

    var body: some View {
        let _ = scenePhase
        if WeightReminder.isDue(entries: store.weights, now: .now) {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(WeightReminder.title, systemImage: "scalemass")
                        .font(.subheadline.bold())
                    Button("Saisir mon poids") { entering = true }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(Theme.accent)
                }
                .foregroundStyle(.white)
                .listRowBackground(Theme.accent)
            }
        }
    }
}
