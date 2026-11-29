import Foundation

/// Tout ce dont dépend la décision sur l'îlot dynamique.
struct IslandInputs {
    /// Vaut déjà `tracksGlucose && islandEnabled`.
    var enabled: Bool
    var mode: IslandMode
    /// Faux sur le téléphone où Loop est actif : l'îlot y est affiché par Loop, jamais par Gluciprote
    /// (ni îlot, ni notification de repli).
    var allowedOnThisPhone: Bool
    var glucoseEvent: GlucoseEvent?
    var previousGlucoseEvent: GlucoseEvent?
    var mealEvent: MealSchedule.MealEvent?
    var isForeground: Bool
    var activityRunning: Bool
    var lastForecastAlert: [ForecastAlert.Kind: Date]
    var lastIslandNotice: [GlucoseEvent: Date]
    var now: Date
}

/// Ce que l'app doit faire de l'îlot.
enum IslandAction: Equatable {
    case start(IslandForm)
    case update(IslandForm, alert: Bool)
    case end
    case notify(GlucoseEvent)
}

/// Décision pure : lancer, mettre à jour, fermer l'îlot ou notifier.
enum IslandPlanner {
    /// Une alerte de prévision de même sens plus récente que ceci évite la notification de l'îlot.
    private static let forecastWindow: TimeInterval = 30 * 60
    /// Délai minimal entre deux notifications de l'îlot pour un même événement.
    private static let noticeInterval: TimeInterval = 60 * 60

    static func plan(_ inputs: IslandInputs) -> [IslandAction] {
        let closing: [IslandAction] = inputs.activityRunning ? [.end] : []

        // 1. Désactivé, ou iPhone de Loop (Loop affiche son propre îlot).
        guard inputs.enabled, inputs.allowedOnThisPhone else { return closing }

        // 2. Forme voulue, et présence voulue selon le mode.
        let form: IslandForm = (inputs.glucoseEvent != nil || inputs.mealEvent != nil) ? .event : .normal
        let wanted = inputs.mode == .always || form == .event

        // 3. Franchissement : nouvel événement glycémique par rapport au précédent.
        let crossing = inputs.glucoseEvent != nil && inputs.glucoseEvent != inputs.previousGlucoseEvent

        // 4. Rien à afficher.
        guard wanted else { return closing }

        // 5. Déjà affiché : mise à jour, jamais de notification. L'îlot ne sonne pas si une alerte
        //    de prévision de même sens vient de sonner (même règle qu'en 7).
        if inputs.activityRunning {
            let alert = crossing && !(inputs.glucoseEvent.map { forecastRecent($0, inputs) } ?? false)
            return [.update(form, alert: alert)]
        }

        // 6. Premier plan : on peut ouvrir l'îlot directement.
        if inputs.isForeground { return [.start(form)] }

        // 7. Arrière-plan, pas d'îlot : notification seulement si elle n'est pas redondante.
        guard crossing, let event = inputs.glucoseEvent else { return [] }
        if forecastRecent(event, inputs) { return [] }
        if let last = inputs.lastIslandNotice[event], inputs.now.timeIntervalSince(last) < noticeInterval { return [] }
        return [.notify(event)]
    }

    /// Une alerte de prévision de même sens que l'événement a sonné il y a moins de 30 min.
    private static func forecastRecent(_ event: GlucoseEvent, _ inputs: IslandInputs) -> Bool {
        let sameDirection: [ForecastAlert.Kind] = event == .low ? [.hypoNow, .hypo, .fastFall] : [.hyper, .fastRise]
        return sameDirection.contains { kind in
            guard let date = inputs.lastForecastAlert[kind] else { return false }
            return inputs.now.timeIntervalSince(date) < forecastWindow
        }
    }

    /// iOS a refusé de lancer l'îlot : même décision qu'en arrière-plan sans îlot (notification, si utile).
    static func afterFailedStart(_ inputs: IslandInputs) -> [IslandAction] {
        var fallback = inputs
        fallback.isForeground = false
        fallback.activityRunning = false
        return plan(fallback)
    }
}
