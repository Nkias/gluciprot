import SwiftUI
import UserNotifications

/// Rappel alcool : l'alcool freine la production de sucre par le foie, l'hypo peut venir
/// des heures plus tard, souvent la nuit. Dès qu'un repas en contient, bandeau pendant 12 h
/// après le dernier verre et une notification le soir, pour tout profil (glycémie suivie ou non).
enum AlcoholReminder {
    /// Durée du risque après le dernier verre : au-delà, bandeau retiré et plus de notification.
    static let window: TimeInterval = 12 * 3600

    /// L'heure du verre plutôt que « aujourd'hui » : après minuit, le verre de la veille reste juste.
    static func message(lastDrink: Date) -> String {
        "Alcool à \(lastDrink.formatted(date: .omitted, time: .shortened)) : risque d'hypo dans les heures qui viennent, surtout cette nuit. Vérifie ta glycémie avant de dormir et garde du sucre à portée."
    }

    private static func hasAlcohol(_ meal: Meal) -> Bool { meal.alcohol > 0 }

    /// Dernier verre déjà pris il y a moins de 12 h ; nil : plus de bandeau.
    static func lastDrink(meals: [Meal], now: Date) -> Date? {
        meals.filter { hasAlcohol($0) && $0.date <= now && now < $0.date.addingTimeInterval(window) }.map(\.date).max()
    }

    /// Dernier verre dont le bandeau est encore à montrer : nil s'il a été fermé (`dismissed`, heure du
    /// verre fermé). Un verre pris ensuite le fait revenir.
    static func bannerDrink(meals: [Meal], now: Date, dismissed: Date?) -> Date? {
        guard let last = lastDrink(meals: meals, now: now) else { return nil }
        return last == dismissed ? nil : last
    }

    /// Texte du bandeau, nil quand il n'a plus lieu d'être.
    static func bannerMessage(meals: [Meal], now: Date) -> String? {
        lastDrink(meals: meals, now: now).map { message(lastDrink: $0) }
    }

    /// Soirée à laquelle appartient un repas : son jour, ou la veille pour un verre pris
    /// entre minuit et 5 h (c'est la nuit de la veille qui continue).
    static func night(of date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        guard calendar.component(.hour, from: date) < 5 else { return day }
        return calendar.date(byAdding: .day, value: -1, to: day) ?? day
    }

    /// Notification prévue : son heure, et le dernier verre de la soirée cité dans le texte.
    struct Planned: Equatable {
        let date: Date
        let lastDrink: Date
    }

    /// Notifications encore à venir, une par soirée au plus (identifiant → heure) : à 22 h, ou 2 h
    /// après le dernier repas avec alcool pris après 20 h si c'est plus tard (un verre à 1 h du matin
    /// compte dans la soirée de la veille). Jamais plus de 12 h après le dernier verre de la soirée
    /// (verre du matin : pas de notification le soir). Un repas supprimé sort de la liste : sa
    /// notification est retirée (`reschedule`).
    static func notifications(meals: [Meal], now: Date, calendar: Calendar = .current) -> [String: Planned] {
        let byNight = Dictionary(grouping: meals.filter(hasAlcohol)) { night(of: $0.date, calendar: calendar) }
        var planned: [String: Planned] = [:]
        for (night, meals) in byNight {
            guard let evening = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: night),
                  let eight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: night),
                  let lastDrink = meals.map(\.date).max() else { continue }
            let lastLate = meals.filter { $0.date >= eight }.map(\.date).max()
            let date = max(evening, lastLate.map { $0.addingTimeInterval(2 * 3600) } ?? evening)
            guard date > now, date < lastDrink.addingTimeInterval(window) else { continue }
            planned[identifier(night, calendar: calendar)] = Planned(date: date, lastDrink: lastDrink)
        }
        return planned
    }

    private static func identifier(_ night: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: night)
        return String(format: "\(prefix)%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    // MARK: Notification du soir

    private static let prefix = "glucoprot.alcohol."

    /// Appelé à chaque changement des repas : programme les notifications à venir, retire celles
    /// des repas supprimés. Même demande d'autorisation que l'alerte insuline sans repas.
    static func reschedule(meals: [Meal], now: Date = .now) {
        // Loop tourne sur ce téléphone : c'est lui qui programme ; l'app seule retire les siennes.
        guard NotificationRole.current == .schedules else {
            NotificationRole.cancelPendingIfBannersOnly()
            return
        }
        let planned = notifications(meals: meals, now: now)
        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            let stale = pending.filter { planned[$0] == nil }
            if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
            // Une seule par soirée : déjà affichée (verre de plus après 22 h), elle n'est pas renvoyée.
            let delivered = Set(await center.deliveredNotifications().map(\.request.identifier))
            let planned = planned.filter { !delivered.contains($0.key) }
            guard !planned.isEmpty else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            for (id, notification) in planned {
                let delay = notification.date.timeIntervalSinceNow
                guard delay > 0 else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Alcool : risque d'hypo"
                content.body = message(lastDrink: notification.lastDrink)
                content.sound = .default
                content.interruptionLevel = .timeSensitive
                // Même identifiant : remplace la notification déjà programmée pour ce jour.
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// Bandeau orange de Journée et Repas, tant que dure le risque d'hypo lié à l'alcool (12 h après le dernier verre).
/// La croix le ferme jusqu'au verre suivant, dans les deux apps (réglage partagé avec Loop).
struct AlcoholBanner: View {
    @Environment(Store.self) private var store
    /// Lu dans `body` : l'écran est redessiné au retour au premier plan (le lendemain matin).
    @Environment(\.scenePhase) private var scenePhase
    /// Avance chaque minute tant que le bandeau est affiché : il disparaît de lui-même à la fin des 12 h,
    /// même écran resté ouvert (Gluciprote dans Loop ne voit pas toujours le retour au premier plan).
    @State private var tick = Date.now
    /// Heure du verre dont le bandeau a été fermé (secondes depuis 2001), 0 : aucun.
    @AppStorage("alcohol.dismissedDrink", store: UserDefaults(suiteName: AppGroup.identifier))
    private var dismissedDrink: Double = 0

    var body: some View {
        let _ = (scenePhase, tick)
        let dismissed = dismissedDrink > 0 ? Date(timeIntervalSinceReferenceDate: dismissedDrink) : nil
        if let drink = AlcoholReminder.bannerDrink(meals: store.meals, now: .now, dismissed: dismissed) {
            Section {
                HStack(alignment: .top) {
                    Label(AlcoholReminder.message(lastDrink: drink), systemImage: "wineglass")
                        .font(.subheadline.bold())
                    Spacer(minLength: 8)
                    Button {
                        dismissedDrink = drink.timeIntervalSinceReferenceDate
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .accessibilityLabel("Fermer")
                    }
                    .buttonStyle(.borderless)
                }
                .foregroundStyle(.white)
                .listRowBackground(Color.orange)
                .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { tick = $0 }
            }
        }
    }
}
