import Foundation
import UIKit
import UserNotifications
#if canImport(ActivityKit)
import ActivityKit

/// Applique les décisions d'`IslandPlanner` : lance, met à jour ou ferme l'activité en direct,
/// et envoie les notifications de l'îlot. Aucune règle ici, tout est décidé (et testé) ailleurs.
@available(iOS 16.2, *)
@MainActor
final class IslandController {
    static let shared = IslandController()

    private static let previousEventKey = "island.previousEvent"
    private static let noticePrefix = "island.notice."
    private static let notificationPrefix = "glucoprot.island."
    private static let mealPrefix = "glucoprot.island.meal."
    /// Mémoire de l'îlot des calories (chiffres Santé du jour, derniers chiffres affichés).
    private static let caloriesKey = "island.calories"
    /// Dernier état envoyé à l'activité (`withMotion`).
    private static let lastSentKey = "island.lastSent"
    /// Priorité dans l'îlot quand d'autres activités en direct tournent (vidéo, musique, autres apps) :
    /// iOS montre en grand celle qui a le score le plus haut. La glycémie passe avant tout le reste.
    private static let glucoseRelevance = 100.0
    private static let otherRelevance = 50.0

    private let defaults = UserDefaults.standard
    private let health = HealthKitClient.shared
    /// Un seul passage à la fois : deux passages parallèles pourraient lancer deux îlots.
    private var running = false
    private var rerun: (store: Store, isForeground: Bool)?
    /// Aperçu lancé (« Voir un aperçu ») : aucun passage ne le ferme ni ne le remplace avant le prochain retour
    /// dans l'app (nouvelle mesure, minuteur de 5 min, repas, réveil en arrière-plan), sinon il disparaît
    /// avant qu'on ait pu le voir.
    private(set) var previewRunning = false

    private init() {}

    /// Recalcule l'îlot à partir des données de l'app (nouvelle mesure, retour au premier plan, réveil).
    func refresh(store: Store, isForeground: Bool) async {
        // Dans Loop (GlucoprotKit), l'îlot n'est jamais affiché : c'est l'app seule qui le porte.
        guard Store.isStandaloneApp, !previewRunning else { return }
        guard !running else {
            // Le premier plan réel est relu au passage suivant (`apply`).
            rerun = (store, isForeground)
            return
        }
        running = true
        defer { running = false }
        var next: (store: Store, isForeground: Bool)? = (store, isForeground)
        while let pass = next, !previewRunning {
            rerun = nil
            await apply(store: pass.store, isForeground: pass.isForeground)
            next = rerun
        }
    }

    /// Rappels de repas (mode « Seulement aux événements ») : retirés, puis reprogrammés pour aujourd'hui et demain.
    func scheduleMealReminders(store: Store) async {
        guard Store.isStandaloneApp else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.mealPrefix) }
        if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }

        let settings = store.settings
        // Un îlot sans glycémie est affiché en permanence : pas de rappel pour l'ouvrir.
        guard settings.tracksGlucose, settings.islandEnabled, settings.islandMode == .eventsOnly,
              IslandLayouts.current(settings).showsGlucose,
              NotificationRole.current == .schedules else { return }
        let calendar = Calendar.current
        for reminder in MealSchedule.reminders(settings: settings, meals: store.meals, now: .now, calendar: calendar) {
            let content = UNMutableNotificationContent()
            content.title = "\(reminder.moment.label) dans 1 h"
            content.body = "Touche pour suivre ta glycémie dans l'îlot."
            content.sound = .default
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireAt)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    /// Bouton « Suivant » de l'îlot (`NextIslandIntent`, exécuté par iOS dans l'app, souvent en arrière-plan) :
    /// îlot suivant enregistré dans le réglage, puis activité mise à jour aussitôt avec le nouveau contenu.
    func showNext(store: Store) async {
        guard Store.isStandaloneApp else { return }
        // Loop a pu modifier les données partagées depuis le dernier passage.
        store.reloadIfChanged()
        store.settings.showNextIsland()
        previewRunning = false
        // Un passage en cours ne ferait que noter le suivant et rendre la main : on attend qu'il se termine
        // (2 s au plus), pour que la mise à jour soit faite avant qu'iOS ne rendorme l'app.
        for _ in 0..<20 where running {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await refresh(store: store, isForeground: UIApplication.shared.applicationState == .active)
        await scheduleMealReminders(store: store)
    }

    /// Retour dans l'app, ou réglage de l'îlot modifié : le prochain passage reprend la main sur l'aperçu.
    func releasePreview() {
        previewRunning = false
    }

    /// Réglage ou suivi du diabète coupé : îlots fermés, notifications de l'îlot retirées.
    func endAll() async {
        previewRunning = false
        for activity in Activity<IslandAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.notificationPrefix) }
        if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(Self.notificationPrefix) }
        if !delivered.isEmpty { center.removeDeliveredNotifications(withIdentifiers: delivered) }
    }

    /// « Voir un aperçu » : lance un exemple fixe dans l'îlot (aucune donnée de l'utilisateur), après avoir fermé
    /// tout îlot existant. Protégé jusqu'au retour dans l'app (`previewRunning`) ; le passage suivant le ferme
    /// si l'îlot n'est pas activé. Renvoie faux si iOS refuse.
    func startPreview(now: Date = .now) async -> Bool {
        guard Store.isStandaloneApp, ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        // Posé avant les attentes : un passage lancé entre-temps ne relance pas l'îlot par-dessus.
        previewRunning = true
        for activity in Activity<IslandAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let state = IslandContent.preview(now: now)
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(15 * 60),
                                      relevanceScore: Self.otherRelevance)
        do {
            _ = try Activity.request(attributes: IslandAttributes(), content: content, pushType: nil)
            return true
        } catch {
            previewRunning = false
            return false
        }
    }

    // MARK: - Passage

    private func apply(store: Store, isForeground: Bool) async {
        let settings = store.settings
        let layout = IslandLayouts.current(settings)
        // Sans suivi du diabète, ou îlot sans glycémie : à part, toujours affiché, jamais de notification
        // ni d'événement de glycémie.
        guard settings.tracksGlucose, layout.showsGlucose else {
            await applyBricks(store: store, layout: layout, isForeground: isForeground)
            return
        }
        let now = Date.now
        let previous = defaults.string(forKey: Self.previousEventKey).flatMap(GlucoseEvent.init(rawValue:))
        let sensor = store.glucoseReadings.filter { $0.source.isSensor }.max { $0.date < $1.date }
        // Sans mesure fraîche, l'événement est gardé jusqu'à 1 h, puis oublié.
        let glucoseEvent = IslandRules.currentEvent(previous: previous, latest: sensor, now: now)

        let activities = Self.liveActivities()
        // Premier plan réel : l'utilisateur a pu quitter l'app pendant la relecture du capteur.
        let foreground = isForeground && UIApplication.shared.applicationState == .active
        let inputs = IslandInputs(
            enabled: settings.tracksGlucose && settings.islandEnabled,
            mode: settings.islandMode,
            // Loop actif sur ce téléphone : c'est Loop qui affiche l'îlot, jamais Gluciprote.
            allowedOnThisPhone: NotificationRole.current == .schedules,
            glucoseEvent: glucoseEvent,
            previousGlucoseEvent: previous,
            mealEvent: MealSchedule.activeEvent(settings: settings, meals: store.meals, now: now),
            isForeground: foreground,
            activityRunning: !activities.isEmpty,
            lastForecastAlert: AlertMonitor.lastAlertDates(),
            lastIslandNotice: noticeDates(),
            now: now
        )

        await perform(IslandPlanner.plan(inputs), inputs: inputs, store: store, layout: layout, sensor: sensor,
                      activities: activities)

        if let glucoseEvent {
            defaults.set(glucoseEvent.rawValue, forKey: Self.previousEventKey)
        } else {
            defaults.removeObject(forKey: Self.previousEventKey)
        }
    }

    /// Exécute les actions décidées par `IslandPlanner`.
    private func perform(_ actions: [IslandAction], inputs: IslandInputs, store: Store, layout: IslandLayout,
                         sensor: GlucoseReading?, activities: [Activity<IslandAttributes>]) async {
        let settings = store.settings
        let now = inputs.now
        for action in actions {
            switch action {
            case .start(let form):
                let content = await content(form: form, layout: layout, store: store, now: now)
                // Une seule activité à la fois.
                for activity in Activity<IslandAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                do {
                    _ = try Activity.request(attributes: IslandAttributes(), content: content, pushType: nil)
                } catch {
                    // iOS refuse (app quittée entre-temps, activités coupées) : le franchissement passe par
                    // la notification, comme en arrière-plan, pour ne pas être perdu.
                    await perform(IslandPlanner.afterFailedStart(inputs), inputs: inputs, store: store, layout: layout,
                                  sensor: sensor, activities: [])
                }
            case .update(let form, let alert):
                let content = await content(form: form, layout: layout, store: store, now: now)
                var configuration: AlertConfiguration?
                if alert, let glucoseEvent = inputs.glucoseEvent, let sensor {
                    let title = glucoseEvent == .high ? "Glycémie haute" : "Glycémie basse"
                    let body = settings.formatGlucose(sensor.value(in: settings.glucoseUnit))
                    configuration = AlertConfiguration(title: LocalizedStringResource(stringLiteral: title),
                                                       body: LocalizedStringResource(stringLiteral: body), sound: .default)
                }
                guard let first = activities.first else { break }
                await first.update(withMotion(content, since: first), alertConfiguration: configuration)
                for other in activities.dropFirst() {
                    await other.end(nil, dismissalPolicy: .immediate)
                }
            case .end:
                for activity in Activity<IslandAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            case .notify(let event):
                guard let sensor else { break }
                await notify(event, value: sensor.value(in: settings.glucoseUnit), settings: settings)
                defaults.set(now, forKey: Self.noticePrefix + event.rawValue)
            }
        }
    }

    // MARK: - Îlot sans glycémie (calories, protéines, pouls…)

    /// Même décision qu'`IslandPlanner` en mode « Toujours », sans événement : lancé au premier plan, mis à jour
    /// ensuite, fermé si l'interrupteur est coupé. Le mode « Seulement aux événements » ne concerne que les îlots
    /// avec la glycémie. `island.previousEvent` n'est pas touché.
    private func applyBricks(store: Store, layout: IslandLayout, isForeground: Bool) async {
        let now = Date.now
        let activities = Self.liveActivities()
        let inputs = IslandInputs(
            enabled: store.settings.islandEnabled,
            mode: .always,
            // Loop actif sur ce téléphone : pas d'îlot de Gluciprote, même pour les calories.
            allowedOnThisPhone: NotificationRole.current == .schedules,
            glucoseEvent: nil,
            previousGlucoseEvent: nil,
            mealEvent: nil,
            isForeground: isForeground && UIApplication.shared.applicationState == .active,
            activityRunning: !activities.isEmpty,
            lastForecastAlert: [:],
            lastIslandNotice: [:],
            now: now
        )
        for action in IslandPlanner.plan(inputs) {
            switch action {
            case .start:
                let content = await bricksContent(layout: layout, store: store, now: now)
                for activity in Activity<IslandAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                // iOS refuse (app quittée entre-temps) : on réessaiera au prochain retour dans l'app.
                _ = try? Activity.request(attributes: IslandAttributes(), content: content, pushType: nil)
            case .update:
                guard let first = activities.first else { break }
                let content = await bricksContent(layout: layout, store: store, now: now)
                // Jamais de son ni d'alerte sans la glycémie.
                await first.update(withMotion(content, since: first), alertConfiguration: nil)
                for other in activities.dropFirst() {
                    await other.end(nil, dismissalPolicy: .immediate)
                }
            case .end:
                for activity in Activity<IslandAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            case .notify:
                // Impossible sans événement de glycémie ; de toute façon, aucune notification sans la glycémie.
                break
            }
        }
    }

    /// Îlot sans glycémie : les deux briques en grand, sur la base de l'îlot des calories.
    private func bricksContent(layout: IslandLayout, store: Store, now: Date) async -> ActivityContent<IslandAttributes.ContentState> {
        var state = await caloriesState(store: store, now: now)
        // Avec suivi du diabète, la variation sert de repli au pouls.
        let glucose = store.settings.tracksGlucose
            ? IslandContent.make(form: .normal, readings: store.glucoseReadings, settings: store.settings, meals: store.insulinMeals,
                                 heartRate: nil, activeKcal: nil, insulinOnBoard: nil, now: now)
            : nil
        // Pouls et insuline active lus seulement si l'îlot les montre.
        let heartRate = layout.needs(.pulse) ? await health.latestHeartRate() : nil
        let insulin = layout.needs(.insulin) && store.settings.tracksGlucose ? insulinOnBoard(store: store, now: now) : nil
        let facts = self.facts(store: store, glucose: glucose, calories: state, heartRate: heartRate, insulin: insulin, now: now)
        IslandContent.fill(&state, layout: layout, facts: facts, canSwitch: IslandLayouts.canSwitch(store.settings))
        // Pas de date de péremption : les chiffres restent justes jusqu'à la mise à jour suivante.
        return ActivityContent(state: state, staleDate: nil, relevanceScore: Self.otherRelevance)
    }

    /// Calories du jour : mangées (repas jusqu'à maintenant), brûlées (Santé, sinon estimation au prorata).
    /// La mémoire est enregistrée à chaque passage : elle garde le chiffre Santé quand l'iPhone est verrouillé.
    /// `remember` faux (montre) : lue sans être réécrite, l'îlot voit encore ce qui a bougé depuis son dernier passage.
    func caloriesState(store: Store, now: Date, remember: Bool = true) async -> IslandAttributes.ContentState {
        let settings = store.settings
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let today = DateInterval(start: day, end: max(now, day))
        let reader = HealthActivity()
        let resting = await reader.dailyRestingKcal(in: today)[day]
        let active = await reader.dailyActiveKcal(in: today)[day]
        let eaten = store.meals.filter { $0.date >= day && $0.date <= now }.reduce(0) { $0 + $1.kcal }
        let weight = WeightTrend.weight(on: day, entries: store.weights, fallback: settings.weightKg, calendar: calendar)
        // Estimation sans Santé, pour la journée entière (ramenée à la part écoulée par `IslandContent`).
        let estimate = WeightTrend.expenditure(day: day, settings: settings, weightKg: weight, activeKcal: nil, restingKcal: nil)
        let previous = defaults.data(forKey: Self.caloriesKey).flatMap { try? JSONDecoder().decode(IslandCaloriesMemory.self, from: $0) }
        let result = IslandContent.calories(eatenKcal: eaten, restingKcal: resting, activeKcal: active, estimate: estimate,
                                            previous: previous, now: now, calendar: calendar)
        if remember { defaults.set(try? JSONEncoder().encode(result.memory), forKey: Self.caloriesKey) }
        return result.state
    }

    /// Données des briques, à partir des contenus déjà calculés et des lectures déjà faites.
    private func facts(store: Store, glucose: IslandAttributes.ContentState?, calories: IslandAttributes.ContentState?,
                       heartRate: (bpm: Double, at: Date)?, insulin: Double?, now: Date) -> IslandFacts {
        let settings = store.settings
        var facts = IslandFacts(tracksGlucose: settings.tracksGlucose, now: now)
        if let glucose {
            facts.glucoseText = glucose.glucoseText
            facts.arrow = glucose.arrow
            facts.deltaText = glucose.deltaText
        }
        facts.heartRate = heartRate
        facts.insulinOnBoard = insulin
        facts.burnedKcal = calories?.burnedKcal
        facts.eatenKcal = calories?.eatenKcal
        facts.nextMeal = MealSchedule.nextMeal(settings: settings, meals: store.meals, now: now)
        let day = Calendar.current.startOfDay(for: now)
        facts.protein = store.meals.filter { $0.date >= day && $0.date <= now }.reduce(0) { $0 + $1.protein }
        facts.proteinGoal = settings.proteinGoal
        return facts
    }

    /// Même estimation que l'écran Repas sans Loop : bolus des repas, repas supprimés compris.
    private func insulinOnBoard(store: Store, now: Date) -> Double? {
        BolusCalculator.activeInsulin(loop: nil, pumpConfigured: false, meals: store.insulinMeals,
                                      deletedMeals: LoopMealLog.deletedMealsByID, at: now,
                                      settings: store.settings)
    }

    /// Contenu avec les icônes à animer : celles dont la valeur a changé depuis le dernier état envoyé à cette
    /// activité. `activity.content` ne convient pas : iOS y laisse l'état de création, même après des mises à jour
    /// (vu sur l'iPhone d'André le 31/10), et rien n'était jamais animé. Le dernier état est gardé dans les
    /// réglages, car iOS relance souvent l'app entre deux mises à jour.
    private func withMotion(_ content: ActivityContent<IslandAttributes.ContentState>,
                            since activity: Activity<IslandAttributes>) -> ActivityContent<IslandAttributes.ContentState> {
        var state = content.state
        let saved = defaults.data(forKey: Self.lastSentKey)
            .flatMap { try? JSONDecoder().decode(LastSent.self, from: $0) }
        let previous = saved?.id == activity.id ? saved?.state : activity.content.state
        state.moved = IslandMotion.moved(from: previous, to: state)
        if let data = try? JSONEncoder().encode(LastSent(id: activity.id, state: state)) {
            defaults.set(data, forKey: Self.lastSentKey)
        }
        return ActivityContent(state: state, staleDate: content.staleDate, relevanceScore: content.relevanceScore)
    }

    /// Dernier état envoyé à une activité, référence des icônes à animer.
    private struct LastSent: Codable {
        var id: String
        var state: IslandAttributes.ContentState
    }

    /// Activités encore affichées (celles fermées par iOS au bout de 8 h n'en font plus partie).
    private static func liveActivities() -> [Activity<IslandAttributes>] {
        Activity<IslandAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    private func noticeDates() -> [GlucoseEvent: Date] {
        var dates: [GlucoseEvent: Date] = [:]
        for event in [GlucoseEvent.high, .low] {
            if let date = defaults.object(forKey: Self.noticePrefix + event.rawValue) as? Date { dates[event] = date }
        }
        return dates
    }

    /// Contenu affiché : glycémies, pouls (montre), calories du jour, insuline active estimée, et les briques
    /// de l'îlot choisi (lues seulement si l'îlot en a besoin : calories, protéines).
    private func content(form: IslandForm, layout: IslandLayout, store: Store, now: Date) async -> ActivityContent<IslandAttributes.ContentState> {
        let settings = store.settings
        let heartRate = await health.latestHeartRate()
        let kcal = await HealthActivity().day(now).activeKcal
        let insulin = insulinOnBoard(store: store, now: now)
        var state = IslandContent.make(form: form, readings: store.glucoseReadings, settings: settings, meals: store.insulinMeals,
                                       heartRate: heartRate, activeKcal: kcal > 0 ? kcal : nil,
                                       insulinOnBoard: insulin, now: now)
        let calories = layout.needs(.burned) || layout.needs(.eaten) ? await caloriesState(store: store, now: now) : nil
        let facts = self.facts(store: store, glucose: state, calories: calories, heartRate: heartRate, insulin: insulin, now: now)
        IslandContent.fill(&state, layout: layout, facts: facts, canSwitch: IslandLayouts.canSwitch(settings))
        // Icône qui grossit quand le chiffre des calories bouge, comme dans l'îlot des calories (jamais de son).
        state.changed = calories?.changed
        return ActivityContent(state: state, staleDate: IslandContent.staleDate(for: state),
                               relevanceScore: Self.glucoseRelevance)
    }

    private func notify(_ event: GlucoseEvent, value: Double, settings: Settings) async {
        let content = UNMutableNotificationContent()
        let number = value.fr(settings.glucoseUnit.fractionDigits)
        content.title = event == .high ? "Glycémie haute : \(number)" : "Glycémie basse : \(number)"
        content.body = "Touche pour afficher le suivi dans l'îlot."
        content.sound = .default
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: Self.notificationPrefix + event.rawValue, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
#endif
