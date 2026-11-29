import Foundation

/// Construit le contenu affiché par l'îlot dynamique à partir des données de l'app.
enum IslandContent {
    /// Au-delà de ce délai, le pouls n'est plus affiché.
    private static let heartMaxAge: TimeInterval = 20 * 60
    private static let curveMinutes = 180
    private static let bucketSeconds = 300.0

    static func make(form: IslandForm, readings: [GlucoseReading], settings: Settings, meals: [Meal],
                     heartRate: (bpm: Double, at: Date)?, activeKcal: Double?, insulinOnBoard: Double?,
                     now: Date, calendar: Calendar = .current) -> IslandAttributes.ContentState {
        let unit = settings.glucoseUnit
        // Seules les mesures du capteur comptent : une saisie manuelle n'est pas une mesure continue.
        let sensor = readings.filter { $0.source.isSensor }.sorted { $0.date < $1.date }
        let last = sensor.last

        // Pouls récent (montre) à côté de la glycémie ; sans montre, rien : l'îlot montre la tendance.
        var side: IslandSide?
        if let heartRate, now.timeIntervalSince(heartRate.at) < heartMaxAge {
            side = .heart(Int(heartRate.bpm.rounded()))
        }

        let curve = form == .event ? curveValues(sensor, now: now) : []
        let nextMeal = MealSchedule.nextMeal(settings: settings, meals: meals, now: now, calendar: calendar)
        return IslandAttributes.ContentState(
            form: form,
            glucoseText: last.map { number($0.value(in: unit), digits: unit.fractionDigits) } ?? "—",
            unitText: unit.label,
            arrow: last == nil ? "" : arrow(sensor),
            deltaText: delta(sensor, unit: unit),
            level: last.map { IslandRules.level(mgdl: $0.mgdl, measuredAt: $0.date, now: now) } ?? .stale,
            measuredAt: last?.date,
            side: side,
            insulinText: insulinText(insulinOnBoard),
            nextMealName: nextMeal?.moment.label,
            nextMealAt: nextMeal?.time,
            curve: curve,
            curveMinutes: form == .event ? curveMinutes : 0,
            rangeLow: settings.rangeLow / unit.fromMgdl,
            rangeHigh: settings.rangeHigh / unit.fromMgdl
        )
    }

    /// Îlot des calories (iPhone sans suivi du diabète), de minuit à `now`.
    /// - `restingKcal`, `activeKcal` : lus dans Santé jusqu'à maintenant ; nil ou 0 si la lecture revient vide
    ///   (refusée, ou iPhone verrouillé au réveil en arrière-plan).
    /// - `estimate` : estimation pour la journée entière (`WeightTrend.expenditure` sans Santé), ramenée ici à la
    ///   part écoulée de la journée en heure murale (à 8 h, un tiers).
    /// - `previous` : mémoire de la mise à jour précédente. Un chiffre Santé du jour y est gardé quand la lecture
    ///   revient vide, sans retomber sur l'estimation (le chiffre sauterait).
    /// Renvoie le contenu de l'îlot et la mémoire à enregistrer.
    static func calories(eatenKcal: Double, restingKcal: Double?, activeKcal: Double?,
                         estimate: WeightTrend.Expenditure?, previous: IslandCaloriesMemory?,
                         now: Date, calendar: Calendar = .current) -> (state: IslandAttributes.ContentState, memory: IslandCaloriesMemory) {
        let day = calendar.startOfDay(for: now)
        // La mémoire d'un autre jour ne compte pas pour Santé (elle sert seulement à `changed`).
        let today = previous.flatMap { calendar.isDate($0.day, inSameDayAs: day) ? $0 : nil }
        let resting = measured(restingKcal) ?? today?.restingKcal
        let active = measured(activeKcal) ?? today?.activeKcal
        let fraction = dayFraction(now, calendar: calendar)

        // Chaque part vient de Santé si on l'a, sinon de l'estimation au prorata.
        let restingPart = resting ?? estimate.map { $0.resting * fraction }
        let activePart = active ?? estimate.map { $0.activity * fraction }
        var burned: Int?
        if let restingPart, let activePart { burned = Int((restingPart + activePart).rounded()) }
        let eaten = Int(eatenKcal.rounded())

        var changed: IslandCaloriesChange?
        if let previous {
            let burnedMoved = burned != previous.burnedKcal
            let eatenMoved = eaten != previous.eatenKcal
            changed = burnedMoved && eatenMoved ? .both : burnedMoved ? .burned : eatenMoved ? .eaten : nil
        }

        let balance = burned.map { eaten - $0 }
        let state = IslandAttributes.ContentState(
            form: .calories,
            glucoseText: "",
            unitText: "",
            arrow: "",
            deltaText: "",
            level: .inRange,
            measuredAt: now,
            side: nil,
            insulinText: nil,
            nextMealName: nil,
            nextMealAt: nil,
            curve: [],
            curveMinutes: 0,
            rangeLow: 0,
            rangeHigh: 0,
            burnedKcal: burned,
            eatenKcal: eaten,
            balanceText: balance.map { signed(Double($0), digits: 0) + " kcal" },
            kgText: balance.map { "≈ " + signed(WeightTrend.kgEquivalent(kcal: Double($0), digits: 2), digits: 2) + " kg" },
            changed: changed
        )
        let memory = IslandCaloriesMemory(day: day, restingKcal: resting, activeKcal: active,
                                          burnedKcal: burned, eatenKcal: eaten)
        return (state, memory)
    }

    /// Valeur lue dans Santé, nil si elle est vide ou nulle.
    private static func measured(_ kcal: Double?) -> Double? {
        guard let kcal, kcal > 0 else { return nil }
        return kcal
    }

    /// Part écoulée de la journée en heure murale (8 h → 1/3, même les jours de changement d'heure).
    private static func dayFraction(_ now: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: now)
        let seconds = Double((parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0))
        return min(max(seconds / 86_400, 0), 1)
    }

    /// Nombre signé au format français : « +550 », « −320 », « 0 ».
    private static func signed(_ value: Double, digits: Int) -> String {
        if value == 0 { return "0" }
        return (value > 0 ? "+" : "−") + number(abs(value), digits: digits)
    }

    /// Instant où la mesure devient périmée (pour que l'îlot passe en gris sans nouvelle donnée).
    static func staleDate(for state: IslandAttributes.ContentState) -> Date? {
        state.measuredAt?.addingTimeInterval(IslandRules.staleAfter)
    }

    /// Exemple réaliste pour « Voir un aperçu » : forme événement, glycémie haute en hausse (214 mg/dL),
    /// pouls, insuline active, dîner à 19:45 (demain s'il est passé) et courbe de 3 h.
    static func preview(now: Date, calendar: Calendar = .current) -> IslandAttributes.ContentState {
        let count = curveMinutes / 5
        // De ~130 à 214 mg/dL, avec une légère ondulation (valeurs fixes, pas de hasard).
        let curve = (0..<count).map { index -> Double in
            let progress = Double(index) / Double(count - 1)
            let wave = sin(Double(index) * 0.9) * 3 * (1 - progress)
            return index == count - 1 ? 214 : (130 + 84 * progress * progress + wave).rounded()
        }
        let today = calendar.date(bySettingHour: 19, minute: 45, second: 0, of: now) ?? now
        let dinner = today > now ? today : (calendar.date(byAdding: .day, value: 1, to: today) ?? today)
        var state = IslandAttributes.ContentState(
            form: .event,
            glucoseText: "214",
            unitText: GlucoseUnit.mgdl.label,
            arrow: "↗",
            deltaText: "+12",
            level: .high,
            measuredAt: now,
            side: .heart(72),
            insulinText: "2,1 U",
            nextMealName: "Dîner",
            nextMealAt: dinner,
            curve: curve,
            curveMinutes: curveMinutes,
            rangeLow: 70,
            rangeHigh: 180
        )
        // Îlot glycémie | pouls, sans bouton « Suivant » (l'aperçu n'est pas un îlot de la liste).
        state.left = IslandTile(brick: .glucose, icon: .blood, text: "214 ↗", short: "214↗", tint: .glucose)
        state.right = IslandTile(brick: .pulse, icon: .heart, text: "72", tint: .plain)
        state.canSwitch = false
        return state
    }

    // MARK: - Briques de « Mes îlots »

    /// Briques de l'îlot affiché posées dans l'état (seulement les deux : l'état reste petit), avec la ligne
    /// des protéines si l'îlot les montre et l'affichage du bouton « Suivant ».
    static func fill(_ state: inout IslandAttributes.ContentState, layout: IslandLayout, facts: IslandFacts,
                     canSwitch: Bool) {
        state.left = tile(layout.left, facts)
        state.right = tile(layout.right, facts)
        // Briques réellement montrées (l'alternance n'en montre qu'une à la fois).
        let shown = [state.left?.brick, state.right?.brick]
        state.proteinText = shown.contains(.protein) ? proteinText(protein: facts.protein, goal: facts.proteinGoal) : nil
        state.canSwitch = canSwitch
        // Chiffres des calories pour l'animation et la barre, même dans un îlot avec la glycémie.
        if shown.contains(.burned) || shown.contains(.eaten) {
            state.burnedKcal = facts.burnedKcal
            state.eatenKcal = facts.eatenKcal
        }
    }

    /// Brique prête à afficher (fonction pure).
    static func tile(_ brick: IslandBrick, _ facts: IslandFacts) -> IslandTile {
        switch brick {
        case .glucose:
            let text = facts.arrow.isEmpty ? facts.glucoseText : "\(facts.glucoseText) \(facts.arrow)"
            return IslandTile(brick: .glucose, icon: .blood, text: text, short: facts.glucoseText + facts.arrow, tint: .glucose)
        case .pulse:
            // Pouls de la montre de moins de 20 min ; sinon la variation sur 15 min (avec suivi du diabète seulement).
            if let heart = facts.heartRate, facts.now.timeIntervalSince(heart.at) < heartMaxAge {
                return IslandTile(brick: .pulse, icon: .heart, text: "\(Int(heart.bpm.rounded()))", tint: .plain)
            }
            guard facts.tracksGlucose else { return IslandTile(brick: .pulse, icon: .heart, text: "—", tint: .plain) }
            return IslandTile(brick: .pulse, icon: IslandIcon.trend(for: facts.deltaText),
                              text: facts.deltaText.isEmpty ? "—" : facts.deltaText, tint: .plain)
        case .burned:
            return IslandTile(brick: .burned, icon: .flame, text: IslandAttributes.ContentState.kcal(facts.burnedKcal), tint: .plain)
        case .eaten:
            return IslandTile(brick: .eaten, icon: .bowl, text: IslandAttributes.ContentState.kcal(facts.eatenKcal), tint: .plain)
        case .insulin:
            return IslandTile(brick: .insulin, icon: .syringe, text: insulinText(facts.insulinOnBoard) ?? "0 U", tint: .plain)
        case .nextMeal:
            // Heure fixe, jamais de compte à rebours : la vue n'est redessinée qu'aux mises à jour.
            guard let meal = facts.nextMeal else { return IslandTile(brick: .nextMeal, icon: .plate, text: "—", tint: .meal) }
            let clock = clockText(meal.time, calendar: facts.calendar)
            return IslandTile(brick: .nextMeal, icon: .plate, text: "\(meal.moment.label) \(clock)", short: clock, tint: .meal)
        case .protein:
            let eaten = number(facts.protein, digits: 0)
            let text = facts.proteinGoal > 0 ? "\(eaten)/\(number(facts.proteinGoal, digits: 0)) g" : "\(eaten) g"
            return IslandTile(brick: .protein, icon: .meat, text: text, tint: .plain)
        case .rotation:
            // La brique du créneau, avec sa place dans le tour.
            let turn = IslandRotation.current(at: facts.now, tracksGlucose: facts.tracksGlucose, calendar: facts.calendar)
            var tile = tile(turn.brick, facts)
            tile.cycle = "\(turn.position + 1)/\(turn.count)"
            return tile
        }
    }

    /// Ligne des protéines dans la vue dépliée : reste de l'objectif, nil sans objectif.
    static func proteinText(protein: Double, goal: Double) -> String? {
        guard goal > 0 else { return nil }
        switch ProteinStatus(protein: protein, goal: goal) {
        case .below(let remaining): return "Encore \(number(remaining, digits: 0)) g"
        case .onTarget: return "Objectif atteint"
        case .above(let excess): return "+\(number(excess, digits: 0)) g au-delà de l'objectif"
        }
    }

    /// Exemple fixe d'une brique, pour dessiner « Mes îlots » dans les réglages.
    static func sampleTile(_ brick: IslandBrick, tracksGlucose: Bool = true) -> IslandTile {
        var facts = IslandFacts(tracksGlucose: tracksGlucose, now: Date(timeIntervalSinceReferenceDate: 0))
        facts.glucoseText = "130"
        facts.arrow = "→"
        facts.heartRate = (72, facts.now)
        facts.burnedKcal = 1840
        facts.eatenKcal = 1520
        facts.insulinOnBoard = 2.1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        facts.calendar = calendar
        facts.nextMeal = MealSchedule.MealEvent(moment: .dinner, time: facts.now.addingTimeInterval((19 * 60 + 45) * 60))
        facts.protein = 42
        facts.proteinGoal = 65
        return tile(brick, facts)
    }

    /// « 19:45 ».
    private static func clockText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    // MARK: - Éléments

    /// Nombre au format français, `digits` décimales au plus.
    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(Locale(identifier: "fr_FR")))
    }

    /// Flèche selon la pente en mg/dL par minute.
    private static func arrow(_ sensor: [GlucoseReading]) -> String {
        guard let slope = GlucoseModel.trend(sensor, unit: .mgdl) else { return "" }
        if slope > 2 { return "↑" }
        if slope > 1 { return "↗" }
        if slope >= -1 { return "→" }
        if slope >= -2 { return "↘" }
        return "↓"
    }

    /// Dernière mesure moins la mesure d'il y a ~15 min (entre 10 et 20 min, la plus proche).
    private static func delta(_ sensor: [GlucoseReading], unit: GlucoseUnit) -> String {
        guard let last = sensor.last else { return "" }
        let candidates = sensor.dropLast().filter {
            let age = last.date.timeIntervalSince($0.date)
            return age >= 10 * 60 && age <= 20 * 60
        }
        guard let ref = candidates.min(by: {
            abs(last.date.timeIntervalSince($0.date) - 900) < abs(last.date.timeIntervalSince($1.date) - 900)
        }) else { return "" }
        let diff = (last.value(in: unit) - ref.value(in: unit))
        let factor = pow(10, Double(unit.fractionDigits))
        let rounded = (diff * factor).rounded() / factor
        if rounded == 0 { return "0" }
        return (rounded > 0 ? "+" : "−") + number(abs(rounded), digits: unit.fractionDigits)
    }

    /// 36 tranches de 5 min alignées sur `now` (la dernière se termine à `now`), du plus ancien au plus récent :
    /// dernière mesure de la tranche, 0 si elle est vide (l'extension y dessine un trou).
    /// Vide s'il n'y a aucune mesure sur les 180 min.
    private static func curveValues(_ sensor: [GlucoseReading], now: Date) -> [Double] {
        let count = curveMinutes / 5
        var values = [Double](repeating: 0, count: count)
        var found = false
        // `sensor` est trié : la dernière mesure de chaque tranche écrase les précédentes.
        for reading in sensor {
            let age = now.timeIntervalSince(reading.date)
            guard age >= 0, age < Double(curveMinutes) * 60 else { continue }
            values[count - 1 - Int(age / bucketSeconds)] = reading.mgdl
            found = true
        }
        return found ? values : []
    }

    private static func insulinText(_ iob: Double?) -> String? {
        guard let iob, iob >= 0.05 else { return nil }
        return number(iob, digits: 1) + " U"
    }
}

/// Données brutes d'où sont tirées les briques de « Mes îlots ».
struct IslandFacts {
    var tracksGlucose: Bool
    /// Glycémie déjà formatée (« 130 », « — »), flèche et variation sur 15 min (voir `IslandContent.make`).
    var glucoseText = "—"
    var arrow = ""
    var deltaText = ""
    var heartRate: (bpm: Double, at: Date)?
    /// Calories brûlées depuis minuit (nil : inconnues) et mangées.
    var burnedKcal: Int?
    var eatenKcal: Int?
    var insulinOnBoard: Double?
    var nextMeal: MealSchedule.MealEvent?
    /// Protéines mangées aujourd'hui et objectif du jour, en grammes.
    var protein = 0.0
    var proteinGoal = 0.0
    var now: Date
    var calendar = Calendar.current

    init(tracksGlucose: Bool, now: Date) {
        self.tracksGlucose = tracksGlucose
        self.now = now
    }
}

/// Mémoire de l'îlot des calories, gardée d'une mise à jour à l'autre (UserDefaults, datée du jour).
struct IslandCaloriesMemory: Codable, Equatable {
    /// Début du jour auquel la mémoire appartient.
    var day: Date
    /// Derniers chiffres lus dans Santé ce jour-là (nil : jamais lus, la part est estimée).
    var restingKcal: Double?
    var activeKcal: Double?
    /// Chiffres affichés, pour savoir ce qui a bougé à la mise à jour suivante.
    var burnedKcal: Int?
    var eatenKcal: Int
}
