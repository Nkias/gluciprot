import SwiftUI
import UserNotifications

/// Repas supprimé dans Gluciprote (Journée, éditeur), gardé 8 jours dans l'App Group (`LoopMealLog`).
struct DeletedMeal: Codable, Hashable {
    var deletedAt: Date
    var mealDate: Date
    /// Bolus du repas, compté comme injecté (insuline active, alerte) ; 0 si la personne a dit qu'il ne l'a pas été.
    var bolus: Double
    /// Glucides du repas ; sous 5 g (bolus de correction), pas d'alerte. Absent : traité comme un repas.
    var carbs: Double?
    /// Vrai : bolus pas injecté, sa dose notée à la main est retirée de Loop. Absent : injecté.
    var notInjected: Bool?
}

/// Insuline sans repas : un repas avec bolus a été supprimé, et aucun repas d'au moins 5 g de glucides
/// n'a été enregistré dans les 15 min qui suivent son heure ou sa suppression (la plus tardive).
struct UnmatchedInsulinAlert: Identifiable, Equatable {
    /// Identifiant du repas supprimé.
    let id: UUID
    let units: Double
    let mealDate: Date
    /// Moment de l'alerte (`UnmatchedInsulin.deadline`).
    let deadline: Date

    var message: String {
        "Insuline sans repas : \(units.fr(2)) U notées à \(mealDate.formatted(date: .omitted, time: .shortened)), aucun repas enregistré. Mange ou resucre-toi, et vérifie ta glycémie."
    }
}

enum UnmatchedInsulin {
    static let delay: TimeInterval = 15 * 60
    static let minCarbs = 5.0

    /// Fin du délai laissé pour enregistrer un autre repas.
    static func deadline(_ deleted: DeletedMeal) -> Date {
        max(deleted.mealDate, deleted.deletedAt).addingTimeInterval(delay)
    }

    /// Un repas d'au moins 5 g couvre l'insuline s'il est daté à 15 min près de l'heure du repas supprimé
    /// (double, repas oublié remis à son heure), ou de 15 min avant la suppression jusqu'à l'échéance
    /// (nouveau repas). Une collation plus ancienne ne couvre pas.
    static func isCovered(_ deleted: DeletedMeal, meals: [Meal], now: Date) -> Bool {
        let nearMeal = deleted.mealDate.addingTimeInterval(-delay)...deleted.mealDate.addingTimeInterval(delay)
        let afterDeletion = max(deleted.mealDate, deleted.deletedAt).addingTimeInterval(-delay)...deadline(deleted)
        return meals.contains { $0.carbs >= minCarbs && (nearMeal.contains($0.date) || afterDeletion.contains($0.date)) }
    }

    /// Fin de l'alerte : la dose (heure du repas supprimé) a fini d'agir, d'après la durée d'action
    /// de l'insuline réglée (la même que pour l'insuline active). Au-delà, le message induirait en erreur.
    static func visibleUntil(_ deleted: DeletedMeal, insulinDuration: TimeInterval) -> Date {
        deleted.mealDate.addingTimeInterval(insulinDuration)
    }

    /// Doit-on prévenir ? Bolus d'un vrai repas (pas une correction), insuline encore active, pas de repas pour la couvrir.
    static func needsWatch(_ deleted: DeletedMeal, meals: [Meal], now: Date, insulinDuration: TimeInterval) -> Bool {
        deleted.bolus > 0 && (deleted.carbs ?? minCarbs) >= minCarbs
            && now < visibleUntil(deleted, insulinDuration: insulinDuration)
            && !isCovered(deleted, meals: meals, now: now)
    }

    /// Repas supprimés à surveiller (délai en cours ou passé), alertes pas encore vues.
    static func watched(deletedMeals: [UUID: DeletedMeal], meals: [Meal], acknowledged: Set<UUID>,
                        now: Date, insulinDuration: TimeInterval) -> [UnmatchedInsulinAlert] {
        deletedMeals
            .filter { id, deleted in
                !acknowledged.contains(id) && needsWatch(deleted, meals: meals, now: now, insulinDuration: insulinDuration)
            }
            .map { UnmatchedInsulinAlert(id: $0.key, units: $0.value.bolus, mealDate: $0.value.mealDate, deadline: deadline($0.value)) }
            .sorted { $0.mealDate < $1.mealDate }
    }

    /// Alertes à afficher : délai passé, pas encore vues.
    static func pending(deletedMeals: [UUID: DeletedMeal], meals: [Meal], acknowledged: Set<UUID>,
                        now: Date, insulinDuration: TimeInterval) -> [UnmatchedInsulinAlert] {
        watched(deletedMeals: deletedMeals, meals: meals, acknowledged: acknowledged, now: now, insulinDuration: insulinDuration)
            .filter { now >= $0.deadline }
    }

    /// Ce qui est dit à la suppression d'un repas : ses glucides quittent Loop, pas son insuline.
    /// Question posée avant de supprimer des repas avec bolus.
    static func injectionQuestion(for meals: [Meal]) -> String {
        let doses = meals.filter { $0.bolus > 0 }
        guard doses.count == 1, let meal = doses.first else {
            return "Les bolus de ces repas ont-ils été injectés ?"
        }
        return "Les \(meal.bolus.fr(2)) U de \(meal.date.formatted(date: .omitted, time: .shortened)) ont-elles été injectées ?"
    }

    static let injectionHelp = "Oui : l'insuline reste comptée, elle agit encore. Non (bolus refusé par la pompe, saisie en double, erreur) : elle n'est plus comptée nulle part, ni dans le calcul du bolus, ni dans Loop."

    /// `injected` à faux : la personne a dit que le bolus n'a pas été injecté.
    static func deletionNotice(for meal: Meal, follow: LoopMealSync.Follow, insulinDuration: TimeInterval, injected: Bool = true,
                               now: Date = .now) -> String {
        var parts = ["Il disparaît de la journée et des graphiques."]
        if follow.carbs {
            parts.append("Ses glucides sont retirés de Loop.")
        } else if follow.linked {
            if meal.carbs >= LoopMealSync.carbsTolerance { parts.append(LoopMealSync.carbsStayInLoop) }
        } else {
            parts.append("Les glucides déjà envoyés à Loop restent dans Loop.")
        }
        if meal.bolus > 0 && !injected {
            parts.append("Ses \(meal.bolus.fr(2)) U ne sont plus comptées dans l'insuline active.")
            if follow.dose {
                parts.append("La dose notée dans Loop en est retirée.")
            } else if follow.linked {
                parts.append("Si Loop montre encore cette dose (graphique Insuline active), supprime-la dans Loop.")
            }
        } else if meal.bolus > 0 {
            parts.append(follow.linked ? "L'insuline reste comptée dans Loop." : "L'insuline injectée reste active.")
            // Bolus de correction (moins de 5 g) : pas d'alerte « insuline sans repas ».
            if meal.carbs >= minCarbs && now < meal.date.addingTimeInterval(insulinDuration) {
                parts.append("Si tu ne remanges pas, Gluciprote t'alertera dans 15 min.")
            }
            if follow.linked {
                parts.append("Si l'injection n'a pas eu lieu, supprime-la dans Loop, depuis le graphique Insuline active.")
            }
        }
        return parts.joined(separator: " ")
    }

    // MARK: Alertes vues (App Group : partagées par les deux apps)

    private static let acknowledgedKey = "glucoprot.meals.unmatchedInsulinAcknowledged"
    private static let suiteName = AppGroup.identifier

    static var acknowledged: Set<UUID> {
        guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: acknowledgedKey),
              let byDate = try? JSONDecoder().decode([UUID: Date].self, from: data) else { return [] }
        return Set(byDate.keys)
    }

    static func acknowledge(_ id: UUID, now: Date = .now) {
        let defaults = UserDefaults(suiteName: suiteName)
        var byDate = defaults?.data(forKey: acknowledgedKey).flatMap { try? JSONDecoder().decode([UUID: Date].self, from: $0) } ?? [:]
        byDate = byDate.filter { now.timeIntervalSince($0.value) <= LoopMealLog.Links.retention }
        byDate[id] = now
        if let data = try? JSONEncoder().encode(byDate) { defaults?.set(data, forKey: acknowledgedKey) }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier(id)])
    }

    // MARK: Notification à +15 min

    private static func identifier(_ id: UUID) -> String { "glucoprot.unmatchedInsulin.\(id.uuidString)" }

    /// Programmée à la suppression ; annulée si un repas est enregistré entre-temps (`cancelCovered`).
    /// Seulement par l'app qui notifie (`NotificationRole`) : Gluciprote dans Loop reprend aussi, à chaque
    /// passage, les suppressions faites dans l'app seule (même identifiant : la notification est remplacée).
    static func schedule(_ deleted: [UUID: DeletedMeal], meals: [Meal], insulinDuration: TimeInterval, now: Date = .now) {
        guard NotificationRole.current == .schedules else { return }
        guard deleted.contains(where: { needsWatch($0.value, meals: meals, now: now, insulinDuration: insulinDuration) }) else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            // Même demande que les alertes de prévision ; sans effet si déjà accordée ou refusée.
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            // La demande a pu attendre la réponse de la personne : délai recalculé depuis l'échéance.
            let now = Date.now
            for (id, meal) in deleted where deadline(meal) > now && needsWatch(meal, meals: meals, now: now, insulinDuration: insulinDuration) {
                let alert = UnmatchedInsulinAlert(id: id, units: meal.bolus, mealDate: meal.mealDate, deadline: deadline(meal))
                let content = UNMutableNotificationContent()
                content.title = "Insuline sans repas"
                content.body = alert.message
                content.sound = .default
                content.interruptionLevel = .timeSensitive
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: deadline(meal).timeIntervalSince(now), repeats: false)
                try? await center.add(UNNotificationRequest(identifier: identifier(id), content: content, trigger: trigger))
            }
        }
    }

    /// Un repas enregistré couvre l'insuline d'un repas supprimé : sa notification n'a plus lieu d'être.
    static func cancelCovered(meals: [Meal], now: Date = .now) {
        let covered = LoopMealLog.deletedMealsByID
            .filter { $0.value.bolus > 0 && now < deadline($0.value) && isCovered($0.value, meals: meals, now: now) }
            .map { identifier($0.key) }
        guard !covered.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: covered)
    }
}

/// Bandeau de Journée et Repas : orange pendant le délai, rouge ensuite, tant que l'alerte n'a pas été vue.
struct UnmatchedInsulinBanner: View {
    @Environment(Store.self) private var store
    /// Lu dans `body` : l'écran est redessiné au retour au premier plan (alerte vue dans l'autre app).
    @Environment(\.scenePhase) private var scenePhase
    /// Change après « Vu » : la liste des alertes vues n'est pas observée, elle est relue à chaque affichage.
    @State private var acknowledgedCount = 0

    /// Avance toutes les 30 s tant qu'un bandeau est affiché : la liste est recalculée, l'alerte disparaît
    /// d'elle-même quand l'insuline a fini d'agir, même écran resté ouvert (Gluciprote dans Loop ne voit
    /// pas toujours le retour au premier plan).
    @State private var tick = Date.now

    var body: some View {
        let _ = (scenePhase, acknowledgedCount, tick)
        let now = Date.now
        let watched = UnmatchedInsulin.watched(
            deletedMeals: LoopMealLog.deletedMealsByID, meals: store.meals, acknowledged: UnmatchedInsulin.acknowledged,
            now: now, insulinDuration: store.settings.longestInsulinActiveDuration)
        if !watched.isEmpty {
            Section {
                ForEach(watched) { alert in
                    row(alert, due: now >= alert.deadline)
                }
                .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { tick = $0 }
            }
        }
    }

    @ViewBuilder
    private func row(_ alert: UnmatchedInsulinAlert, due: Bool) -> some View {
        if due {
            VStack(alignment: .leading, spacing: 8) {
                Label(alert.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
                Button("Vu") {
                    UnmatchedInsulin.acknowledge(alert.id)
                    acknowledgedCount += 1
                }
                .buttonStyle(.borderless)
                .font(.subheadline.bold())
            }
            .foregroundStyle(.white)
            .listRowBackground(Color.red)
        } else {
            Label("Repas supprimé : \(alert.units.fr(2)) U restent comptées. Sans nouveau repas d'au moins 5 g d'ici \(alert.deadline.formatted(date: .omitted, time: .shortened)), Gluciprote t'alertera.",
                  systemImage: "syringe")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }
}
