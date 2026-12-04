import Foundation

// « Mes îlots » dans l'îlot de Loop (iPhone avec Loop) : Gluciprote dans Loop (GlucoprotKit) prépare les deux
// briques de l'îlot choisi ; Loop les recopie dans son activité en direct. L'extension de Loop ne compile pas
// GlucoprotKit : les briques partent donc en valeurs simples (textes, noms de symboles), déjà formatées.

/// Brique de l'îlot de Loop, en valeurs simples.
public struct GlucoprotIslandTile: Equatable, Sendable {
    /// « glucose », « pulse », « burned », « eaten », « insulin », « nextMeal », « protein ».
    public let brick: String
    /// Symbole SF (nil pour un émoji).
    public let symbol: String?
    public let emoji: String?
    /// Couleur du symbole : « red », « orange » ou « grey ».
    public let symbolColor: String
    /// « 130 → », « 72 », « 1 840 », « Dîner 19:45 »…
    public let text: String
    /// Forme minimale (« 130→ », « 19:45 »).
    public let short: String
    /// Couleur du chiffre : « glucose » (plage de la glycémie), « meal » (bleu du repas) ou « plain ».
    public let tint: String
    /// Intitulé au-dessus du chiffre sur l'écran verrouillé (« Pouls », « Variation », « Brûlé »…).
    public let title: String
    /// Brique « En alternance » : place dans le tour (« 2/6 »), nil sinon.
    public var cycle: String? = nil
}

/// Îlot choisi dans « Mes îlots », prêt à être recopié dans l'activité de Loop.
public struct GlucoprotIslandBricks: Equatable, Sendable {
    public let left: GlucoprotIslandTile
    public let right: GlucoprotIslandTile
    /// Plus d'un îlot dans la liste : le bouton « Suivant » est affiché.
    public let canSwitch: Bool
    /// Ligne sous les briques (« Encore 23 g » avec les protéines), nil sinon.
    public let detail: String?
}

/// Logique pure de l'îlot de Loop (testée dans IslandLoopTests).
enum IslandLoop {
    /// Valeurs que Loop connaît déjà : glycémie formatée, flèche, variation, pouls récent, insuline active.
    struct Reading {
        var glucoseText: String
        var arrow: String
        /// Variation écrite par Loop (« +3 », « -0,4 », « +0 »).
        var delta: String
        /// Pouls de la montre de moins de 20 min (Loop le filtre déjà), en bpm.
        var heartRate: Int?
        var insulinOnBoard: Double?
    }

    /// Variation de Loop ramenée aux règles de l'îlot : « 0 » quand rien ne bouge (Loop écrit « +0 »),
    /// vrai signe moins (« −3 »), vide si elle est illisible.
    static func deltaText(_ loop: String) -> String {
        let trimmed = loop.trimmingCharacters(in: .whitespaces)
        guard let sign = trimmed.first, "+-−".contains(sign) else {
            return trimmed.first?.isNumber == true ? trimmed : ""
        }
        let digits = String(trimmed.dropFirst())
        guard digits.first?.isNumber == true else { return "" }
        if digits.allSatisfy({ $0 == "0" || $0 == "," || $0 == "." }) { return "0" }
        return (sign == "+" ? "+" : "−") + digits
    }

    /// Données des briques : celles de Loop, plus les repas du jour jusqu'à maintenant et les réglages partagés.
    static func facts(settings: Settings, meals: [Meal], reading: Reading, burnedKcal: Int?,
                      now: Date, calendar: Calendar = .current) -> IslandFacts {
        var facts = IslandFacts(tracksGlucose: settings.tracksGlucose, now: now)
        facts.calendar = calendar
        facts.glucoseText = reading.glucoseText
        facts.arrow = reading.arrow
        facts.deltaText = deltaText(reading.delta)
        facts.heartRate = reading.heartRate.map { (Double($0), now) }
        facts.insulinOnBoard = reading.insulinOnBoard
        facts.burnedKcal = burnedKcal
        let day = calendar.startOfDay(for: now)
        let today = meals.filter { $0.date >= day && $0.date <= now }
        facts.eatenKcal = Int(today.reduce(0) { $0 + $1.kcal }.rounded())
        facts.protein = today.reduce(0) { $0 + $1.protein }
        facts.proteinGoal = settings.proteinGoal
        facts.nextMeal = MealSchedule.nextMeal(settings: settings, meals: meals, now: now, calendar: calendar)
        return facts
    }

    /// Îlot affiché (`IslandLayouts.current`), ses deux briques et la ligne des protéines.
    static func bricks(settings: Settings, facts: IslandFacts) -> GlucoprotIslandBricks {
        let layout = IslandLayouts.current(settings)
        let left = IslandContent.tile(layout.left, facts)
        let right = IslandContent.tile(layout.right, facts)
        // Ligne des protéines seulement quand elles sont montrées (l'alternance n'en montre qu'une à la fois).
        let showsProtein = left.brick == .protein || right.brick == .protein
        return GlucoprotIslandBricks(
            left: tile(left),
            right: tile(right),
            canSwitch: IslandLayouts.canSwitch(settings),
            detail: showsProtein ? IslandContent.proteinText(protein: facts.protein, goal: facts.proteinGoal) : nil
        )
    }

    /// Brique en valeurs simples, avec les couleurs de `MetricIcon`.
    static func tile(_ tile: IslandTile) -> GlucoprotIslandTile {
        let color: String = switch tile.icon {
        case .heart: "red"
        case .flame: "orange"
        default: "grey"
        }
        // Le pouls se replie sur la variation : l'intitulé suit.
        let title = tile.brick == .pulse && tile.icon != .heart ? "Variation" : tile.brick.title
        return GlucoprotIslandTile(brick: tile.brick.rawValue, symbol: tile.icon.symbol, emoji: tile.icon.emoji,
                                   symbolColor: color, text: tile.text, short: tile.short ?? tile.text,
                                   tint: tile.tint.rawValue, title: title, cycle: tile.cycle)
    }

    /// Ce qui change les briques hors des données de Loop : liste et îlot affiché, heures des repas,
    /// objectif de protéines, suivi du diabète, repas du jour. L'îlot de Loop n'est mis à jour que si elle change.
    struct Signature: Hashable {
        var layouts: [IslandLayout]
        var index: Int?
        var mealTimes: [String: Int]
        var proteinGoal: Double
        var tracksGlucose: Bool
        var meals: [MealMark]

        struct MealMark: Hashable {
            var id: UUID
            var date: Date
            var kcal: Double
            var protein: Double
        }
    }

    /// Repas d'aujourd'hui et de demain (le prochain repas peut dépendre d'un repas déjà saisi).
    static func signature(settings: Settings, meals: [Meal], now: Date, calendar: Calendar = .current) -> Signature {
        let day = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 2, to: day) ?? now
        let marks = meals.filter { $0.date >= day && $0.date < end }
            .map { Signature.MealMark(id: $0.id, date: $0.date, kcal: $0.kcal, protein: $0.protein) }
        return Signature(layouts: settings.islandLayouts, index: settings.islandLayoutIndex, mealTimes: settings.mealTimes,
                         proteinGoal: settings.proteinGoal, tracksGlucose: settings.tracksGlucose, meals: marks)
    }
}

/// Réglage de l'îlot modifié dans Gluciprote seule : Loop (Gluciprote dans Loop) relit aussitôt le fichier partagé
/// au lieu d'attendre sa prochaine boucle. Notification Darwin, sans contenu, entre les deux apps du même iPhone.
enum IslandSync {
    static let darwinName = "fr.webup.glucoprot.island.changed"

    /// Côté Gluciprote seule, après l'enregistrement du réglage.
    static func notifyOtherApp() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(darwinName as CFString), nil, nil, true)
    }

    /// Côté Loop : à chaque notification, Gluciprote dans Loop relit le fichier partagé (sur le fil principal).
    static func observe() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Glucoprot.shared?.islandSettingsMayHaveChanged() }
            }
        }, darwinName as CFString, nil, .deliverImmediately)
    }
}

#if canImport(ActivityKit)
// MARK: - Points d'entrée pour Loop

extension Glucoprot {
    /// Posté (NotificationCenter de Loop) quand l'îlot choisi ou ses données hors Loop changent : Loop met
    /// son activité à jour aussitôt.
    public static let islandDidChange = Notification.Name("fr.webup.glucoprot.islandDidChange")

    /// Briques de l'îlot choisi dans « Mes îlots », à partir des valeurs de Loop. nil tant que les écrans de
    /// Gluciprote ne sont pas créés (tout début du lancement) : Loop garde alors son îlot habituel.
    /// - `delta` : variation écrite par Loop ; `heartRate` : pouls de moins de 20 min ; `insulinOnBoard` en U.
    public static func islandBricks(glucoseText: String, arrow: String, delta: String, heartRate: Int?,
                                    insulinOnBoard: Double?, now: Date = .now) async -> GlucoprotIslandBricks? {
        guard let app = shared else { return nil }
        let store = app.store
        // Gluciprote seule a pu changer l'îlot ou les repas depuis la dernière relecture.
        store.reloadIfChanged()
        let layout = IslandLayouts.current(store.settings)
        // Calories brûlées lues (Santé, sinon estimation) seulement si l'îlot les montre.
        var burned: Int?
        if layout.needs(.burned) || layout.needs(.eaten) {
            burned = await IslandController.shared.caloriesState(store: store, now: now).burnedKcal
        }
        let reading = IslandLoop.Reading(glucoseText: glucoseText, arrow: arrow, delta: delta,
                                         heartRate: heartRate, insulinOnBoard: insulinOnBoard)
        let facts = IslandLoop.facts(settings: store.settings, meals: store.insulinMeals, reading: reading,
                                     burnedKcal: burned, now: now)
        return IslandLoop.bricks(settings: store.settings, facts: facts)
    }

    /// Prochain relais de la brique « En alternance » de l'îlot affiché, nil s'il n'en a pas. Loop met alors son
    /// activité à jour à cette heure-là si aucune mise à jour n'est venue entre-temps (sans garder Loop éveillé).
    @MainActor public static func islandRotationNextChange(after now: Date = .now) -> Date? {
        guard let app = shared, IslandLayouts.current(app.store.settings).contains(.rotation) else { return nil }
        return IslandRotation.nextChange(after: now)
    }

    /// Bouton « Suivant » de l'îlot de Loop : îlot suivant de la liste (en boucle, îlots indisponibles sautés),
    /// enregistré dans le réglage partagé. Loop met ensuite son activité à jour.
    public static func showNextIsland() {
        guard let app = shared else { return }
        app.store.reloadIfChanged()
        app.store.settings.showNextIsland()
        app.islandSignature = IslandLoop.signature(settings: app.store.settings, meals: app.store.meals, now: .now)
    }

    /// Suit les réglages et les repas d'ici, et les changements de Gluciprote seule (notification Darwin).
    func observeIsland() {
        IslandSync.observe()
        islandSignature = IslandLoop.signature(settings: store.settings, meals: store.meals, now: .now)
        trackIsland()
        // Écrans créés après le premier passage de Loop : son îlot reçoit tout de suite les briques.
        NotificationCenter.default.post(name: Self.islandDidChange, object: nil)
    }

    private func trackIsland() {
        withObservationTracking {
            _ = store.settings
            _ = store.meals
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.trackIsland()
                self.postIslandChangeIfNeeded()
                // Repas ou réglage modifié : la montre ancienne suit (rien n'est écrit si le titre ne change pas).
                await WatchCalendar.shared.refresh(store: self.store, loop: self.bridge)
            }
        }
    }

    /// Notification Darwin de Gluciprote seule : relecture du fichier partagé (le suivi fait le reste).
    func islandSettingsMayHaveChanged() {
        store.reloadIfChanged()
        postIslandChangeIfNeeded()
        // Interrupteur de la montre ancienne changé dans Gluciprote seule : Loop écrit (ou retire) aussitôt.
        Task { await WatchCalendar.shared.refresh(store: store, loop: bridge) }
    }

    private func postIslandChangeIfNeeded() {
        let signature = IslandLoop.signature(settings: store.settings, meals: store.meals, now: .now)
        guard signature != islandSignature else { return }
        islandSignature = signature
        NotificationCenter.default.post(name: Self.islandDidChange, object: nil)
    }
}
#endif
