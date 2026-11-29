import Foundation

// Repas en mode fermé (spec § 4 bis) : pré-bolus anticipé, attente de la montée, fractions, anomalies.
// Garantie anti-hypo cumulative : aucune dose ne peut faire passer le scénario sans repas (prévision
// « insuline seule », moins les doses pas encore prises en compte) sous 100 mg/dL sur 4 h.
// Fonction pure appelée toutes les 5 min : rien n'est envoyé à la pompe. En cas de doute, rien.
// Les alertes de l'épisode passent avant les verrous : un verrou bloque les doses, jamais les alertes.

/// Épisode de repas en cours (anticipé ou détecté).
public struct MealEpisode: Codable, Equatable, Sendable {
    public var moment: MealMoment
    public var dayKind: DayKind
    /// Début habituel du repas ce jour-là (détection hors habitude : montée − 15 min).
    public var expectedStart: Date
    /// Bolus de l'estimation basse, en U.
    public var estimatedBolus: Double
    /// Doses de repas déjà données pour cet épisode, en U.
    public var given: Double
    public var riseConfirmedAt: Date?
    /// Arrêté par une alerte, une saisie de repas ou une détection inhabituelle : plus aucune dose.
    public var stopped: Bool
    /// Habitude calculée sur moins de 30 repas (fantôme, semi-fermé : décision à prendre avec réserve).
    public var insufficientHistory: Bool
    /// Ouvert par un pré-bolus : soumis à l'échéance « aucune montée à début + 25 min ».
    public var anticipated: Bool

    public init(moment: MealMoment, dayKind: DayKind, expectedStart: Date, estimatedBolus: Double,
                given: Double, riseConfirmedAt: Date?, stopped: Bool, insufficientHistory: Bool,
                anticipated: Bool) {
        self.moment = moment
        self.dayKind = dayKind
        self.expectedStart = expectedStart
        self.estimatedBolus = estimatedBolus
        self.given = given
        self.riseConfirmedAt = riseConfirmedAt
        self.stopped = stopped
        self.insufficientHistory = insufficientHistory
        self.anticipated = anticipated
    }
}

/// Alerte « André mange-t-il ? » : toute alerte arrête l'épisode.
public enum MealAlert: String, Codable, Sendable {
    case falling, riseStalled, riseTooStrong, unusualTime, noRiseAtUsualTime
}

public enum MealPlanner {
    // Valeurs de la spec § 4 bis. Avance et part du pré-bolus, part totale et seuils de montée sont réglables
    // (`AlgorithmSettings`, dans des bornes) ; les sécurités ci-dessous sont des constantes gelées.
    static let windowBefore = 15.0            // min : fenêtre habituelle [début − 15 ; début + 45]
    static let maxTotalShare = 0.8            // jamais plus de 80 % du bolus estimé, quel que soit le réglage
    static let maxPerDose = 2.0               // U
    static let maxPerHour = 6.0               // U de doses de repas sur 60 min glissantes
    static let noRiseDelay = 25.0             // min après l'heure habituelle
    static let windowAfter = 45.0             // fenêtre habituelle [début − 15 ; début + 45] min
    static let detectionGlucose = 140.0       // hors fenêtre
    static let preBolusMinGlucose = 100.0
    static let recentMealMinutes = 90.0
    static let noMealFloor = 100.0            // mg/dL, scénario sans repas sur 4 h
    static let noMealHours = 4.0
    static let strongRise = 1.5               // × montée habituelle
    static let episodeHours = 3.0
    // Prévision « insuline seule » complète : dernier point ≥ 4 h − 10 min, aucun trou de plus de 15 min.
    static let horizonTolerance = 10.0        // min
    static let maxForecastGap = 15.0          // min
    // Montée « arrêtée » : pente sur 10 min sous ce seuil (valeur retenue pour cette tâche).
    static let stalledSlope = 0.5

    /// - Parameters:
    ///   - previousMealDoses: doses de repas automatiques déjà données (plafond de 6 U/h).
    ///   - unforecastDoses: doses automatiques (repas et correction) des 6 dernières heures que la prévision
    ///     « insuline seule » ne contient pas encore ; NaN ou négatif → aucune dose.
    ///   - requireFullHistory: `true` en mode fermé (moins de 30 repas connus → aucune dose) ; `false` pour le
    ///     fantôme et le semi-fermé (calcul normal, `insufficientHistory` reporté dans l'épisode).
    ///   - ignoreEnteredMeals: `true` pour le fantôme (`EngineMode.ghost`) : un repas saisi n'arrête ni la
    ///     détection ni le pré-bolus (seul, le fermé ne verrait pas la saisie). `false` en semi-fermé et fermé.
    public static func step(input: GhostInput, habits: [MealHabit], state: MealEpisode?,
                            previousMealDoses: [(date: Date, units: Double)], unforecastDoses: Double,
                            requireFullHistory: Bool, settings: AlgorithmSettings = .default,
                            ignoreEnteredMeals: Bool = false)
        -> (dose: Double, episode: MealEpisode?, alert: MealAlert?) {
        let totalShare = min(maxTotalShare, settings.totalShare)
        let now = input.date
        // Repas sautés ou différés par l'utilisateur : l'habitude du jour disparaît ou change d'heure.
        let changes = input.mealChanges ?? []
        let habits = MealDayChanges.apply(habits, changes: changes, on: now, timeZone: input.timeZone)
        var episode = state
        // Fin de l'épisode 3 h après le début habituel ou la montée.
        if let e = episode, now >= max(e.expectedStart, e.riseConfirmedAt ?? e.expectedStart)
            .addingTimeInterval(episodeHours * 3600) {
            episode = nil
        }
        let locked = !SafetyLocks.active(for: input).isEmpty

        let past = input.glucose.filter { $0.date <= now && $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        let current = past.last?.mgdl
        let slope15 = SafetyLocks.glucoseSlope(past, over: 15, at: now)
        // Glycémies parfois espacées de 15 min : sans pente sur 10 min, celle sur 15 min.
        let slope10 = SafetyLocks.glucoseSlope(past, over: 10, at: now) ?? slope15
        // Repas saisi dans les 90 dernières minutes, jamais un repas daté du futur.
        let recentMeal = !ignoreEnteredMeals && input.meals.contains {
            $0.date >= now.addingTimeInterval(-recentMealMinutes * 60) && $0.date <= now
        }
        let kind = DayKind.of(now, timeZone: input.timeZone)
        // Petit-déjeuner manuel (samedi, dimanche, vacances) : ni pré-bolus ni fraction automatique.
        let manualBreakfast = manualBreakfastReason(now, timeZone: input.timeZone, vacations: input.vacations ?? []) != nil
        func dose(_ e: MealEpisode, _ habit: MealHabit, cap: Double) -> Double {
            fraction(e, habit: habit, cap: cap, input: input, previous: previousMealDoses,
                     unforecast: unforecastDoses, requireFullHistory: requireFullHistory)
        }

        // Épisode en cours : alertes d'abord (même sous verrou), puis dose (jamais sous verrou).
        if var e = episode {
            if e.stopped { return (0, e, nil) }
            // Repas sauté, ou différé à une autre heure que celle de l'épisode : plus aucune dose pour cet épisode
            // (une dose déjà donnée reste comptée dans `given` ; rien n'est redonné à la nouvelle heure avant sa fin).
            if let change = MealDayChanges.change(for: e.moment, on: e.expectedStart, timeZone: input.timeZone, in: changes),
               change.isSkipped || habits.first(where: { $0.moment == e.moment && $0.dayKind == e.dayKind })
                   .flatMap({ startDate($0, on: e.expectedStart, timeZone: input.timeZone) }) != e.expectedStart {
                e.stopped = true
                return (0, e, nil)
            }
            if manualBreakfast && e.moment == .breakfast { e.stopped = true; return (0, e, nil) }
            // Repas saisi : la saisie prend le relais, plus de fraction automatique.
            if recentMeal { e.stopped = true; return (0, e, nil) }
            let deadline = e.expectedStart.addingTimeInterval(noRiseDelay * 60)
            // Montée confirmée au plus tard à l'échéance (une montée vue ensuite ne rouvre rien).
            if e.riseConfirmedAt == nil, now <= deadline, let current,
               riseConfirmed(slope15, current: current, inWindow: isInWindow(now, start: e.expectedStart),
                             settings: settings) {
                e.riseConfirmedAt = now
            }
            // Échéance du pré-bolus : pas de montée à début + 25 min → arrêt définitif.
            if e.anticipated, e.riseConfirmedAt.map({ $0 > deadline }) ?? (now >= deadline) {
                e.stopped = true
                return (0, e, .noRiseAtUsualTime)
            }
            guard let habit = habits.first(where: { $0.moment == e.moment && $0.dayKind == e.dayKind }) else {
                return (0, e, nil)
            }
            // Anomalies dès qu'une dose a été donnée ou que la montée est confirmée.
            if e.given > 0 || e.riseConfirmedAt != nil {
                switch anomaly(e, habit: habit, past: past, current: current, slope10: slope10) {
                case .unknown: return (0, e, nil)   // impossible à vérifier : rien
                case .alert(let alert): e.stopped = true; return (0, e, alert)
                case .none: break
                }
            }
            // Rien avant la montée, rien sous verrou, rien si la glycémie baisse.
            guard e.riseConfirmedAt != nil, !locked, let s = slope10, s >= 0 else { return (0, e, nil) }
            let units = dose(e, habit, cap: totalShare)
            e.given += units
            return (units, e, nil)
        }

        // Nouvel épisode : jamais sous verrou (nuit comprise, V9) ni après un repas saisi.
        if locked || recentMeal { return (0, nil, nil) }
        guard let current else { return (0, nil, nil) }
        let allToday = habits.compactMap { h -> (habit: MealHabit, start: Date)? in
            guard h.dayKind == kind, let start = startDate(h, on: now, timeZone: input.timeZone) else { return nil }
            return (h, start)
        }
        // Petit-déjeuner manuel : dans sa fenêtre (pré-bolus compris), rien du tout, pas même une alerte.
        if manualBreakfast, allToday.contains(where: {
            $0.habit.moment == .breakfast && now >= $0.start.addingTimeInterval(-max(settings.preBolusLead, windowBefore) * 60)
                && now <= $0.start.addingTimeInterval(windowAfter * 60)
        }) {
            return (0, nil, nil)
        }
        let todays = manualBreakfast ? allToday.filter { $0.habit.moment != .breakfast } : allToday

        // Pré-bolus anticipé dans [début − 15 min ; début[.
        if let (habit, start) = todays.first(where: {
            now >= $0.start.addingTimeInterval(-settings.preBolusLead * 60) && now < $0.start
        }), current >= preBolusMinGlucose, let s = slope15, s >= 0,
           let bolus = estimatedBolus(habit, therapy: input.therapy) {
            var e = MealEpisode(moment: habit.moment, dayKind: kind, expectedStart: start, estimatedBolus: bolus,
                                given: 0, riseConfirmedAt: nil, stopped: false,
                                insufficientHistory: habit.insufficientHistory, anticipated: true)
            let units = dose(e, habit, cap: min(settings.preBolusShare, totalShare))
            if units > 0 {
                e.given = units
                return (units, e, nil)
            }
        }

        // Montée sans épisode : repas détecté.
        let windowed = todays.filter { isInWindow(now, start: $0.start) }
            .min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
        guard riseConfirmed(slope15, current: current, inWindow: windowed != nil, settings: settings) else { return (0, nil, nil) }
        guard let (habit, start) = windowed else {
            // Hors des heures habituelles : alerte, aucune dose.
            let e = MealEpisode(moment: suggestedMoment(now, timeZone: input.timeZone), dayKind: kind,
                                expectedStart: now.addingTimeInterval(-windowBefore * 60), estimatedBolus: 0,
                                given: 0, riseConfirmedAt: now, stopped: true,
                                insufficientHistory: true, anticipated: false)
            return (0, e, .unusualTime)
        }
        guard let bolus = estimatedBolus(habit, therapy: input.therapy) else { return (0, nil, nil) }
        var e = MealEpisode(moment: habit.moment, dayKind: kind, expectedStart: start, estimatedBolus: bolus,
                            given: 0, riseConfirmedAt: now, stopped: false,
                            insufficientHistory: habit.insufficientHistory, anticipated: false)
        switch anomaly(e, habit: habit, past: past, current: current, slope10: slope10) {
        case .unknown: return (0, e, nil)
        case .alert(let alert): e.stopped = true; return (0, e, alert)
        case .none: break
        }
        guard let s = slope10, s >= 0 else { return (0, e, nil) }
        let units = dose(e, habit, cap: totalShare)
        e.given = units
        return (units, e, nil)
    }

    /// Raison du petit-déjeuner manuel ce jour-là : samedi ou dimanche, ou jour de vacances ; `nil` sinon
    /// (jours fériés non compris : règle de Caroline, samedi et dimanche seulement).
    public static func manualBreakfastReason(_ date: Date, timeZone: TimeZone, vacations: [VacationPeriod]) -> String? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let weekday = cal.component(.weekday, from: date)
        if weekday == 1 || weekday == 7 { return "petit-déjeuner manuel le week-end" }
        let day = GhostInputStore.dayName(date, timeZone: timeZone)
        if vacations.contains(where: { $0.contains(day: day) }) { return "vacances : petit-déjeuner manuel" }
        return nil
    }

    /// Raison à noter dans la décision si la règle du petit-déjeuner manuel s'applique à cette boucle (dans la
    /// fenêtre du petit-déjeuner du jour, pré-bolus compris).
    static func manualBreakfastNote(input: GhostInput, habits: [MealHabit], settings: AlgorithmSettings) -> String? {
        guard let reason = manualBreakfastReason(input.date, timeZone: input.timeZone,
                                                 vacations: input.vacations ?? []) else { return nil }
        let now = input.date
        let kind = DayKind.of(now, timeZone: input.timeZone)
        let inWindow = habits.contains { h in
            guard h.moment == .breakfast, h.dayKind == kind,
                  let start = startDate(h, on: now, timeZone: input.timeZone) else { return false }
            return now >= start.addingTimeInterval(-max(settings.preBolusLead, windowBefore) * 60)
                && now <= start.addingTimeInterval(windowAfter * 60)
        }
        return inWindow ? reason : nil
    }

    /// Dose maximale qui garde le scénario sans repas au-dessus de 100 mg/dL sur 4 h, moins les doses
    /// `pendingUnits` pas encore dans la prévision, arrondie à 0,05 U. Prévision « insuline seule » absente,
    /// incomplète (dernier point avant 4 h − 10 min, trou de plus de 15 min) ou incohérente : 0.
    /// Moteur v4-2 : les deux scénarios (Loop et sur mesure) doivent rester au-dessus : la plus petite dose.
    public static func noMealSafeUnits(input: GhostInput, pendingUnits: Double) -> Double {
        let loop = noMealSafeUnits(input.predictedInsulinOnly, input: input, pendingUnits: pendingUnits)
        guard let custom = input.customPredictedInsulinOnly else { return loop }
        return min(loop, noMealSafeUnits(custom, input: input, pendingUnits: pendingUnits))
    }

    private static func noMealSafeUnits(_ insulinOnly: [GlucosePoint], input: GhostInput, pendingUnits: Double) -> Double {
        let now = input.date
        let horizon = now.addingTimeInterval(noMealHours * 3600)
        let window = insulinOnly.filter { $0.date > now && $0.date <= horizon }
            .sorted { $0.date < $1.date }
        let sensitivity = input.therapy.sensitivity
        guard pendingUnits.isFinite, pendingUnits >= 0,
              sensitivity.isFinite, sensitivity > 0,
              let last = window.last, window.allSatisfy({ $0.mgdl.isFinite }),
              last.date >= horizon.addingTimeInterval(-horizonTolerance * 60),
              let minimum = window.map(\.mgdl).min() else { return 0 }
        let dates = [now] + window.map(\.date)
        if zip(dates, dates.dropFirst()).contains(where: { $1.timeIntervalSince($0) > maxForecastGap * 60 }) {
            return 0
        }
        return CorrectionPolicy.roundDown(max(0, (minimum - noMealFloor) / sensitivity - pendingUnits))
    }

    // MARK: - Détails

    /// Dose de cet épisode : jusqu'à `cap` du bolus estimé au total, ≤ 2 U, ≤ 6 U/h, ≤ garantie sans repas.
    private static func fraction(_ e: MealEpisode, habit: MealHabit, cap: Double, input: GhostInput,
                                 previous: [(date: Date, units: Double)], unforecast: Double,
                                 requireFullHistory: Bool) -> Double {
        // Mode fermé et moins de 30 repas connus (§ 4) : rien.
        if requireFullHistory && habit.insufficientHistory { return 0 }
        // Historique ou doses en attente incohérents (NaN, négatif) : rien.
        if previous.contains(where: { !$0.units.isFinite || $0.units < 0 || !$0.date.timeIntervalSince1970.isFinite }) {
            return 0
        }
        guard unforecast.isFinite, unforecast >= 0 else { return 0 }
        guard e.estimatedBolus.isFinite, e.estimatedBolus > 0, e.given.isFinite, e.given >= 0 else { return 0 }
        // Bornes incluses, doses datées du futur comptées.
        let hourStart = input.date.addingTimeInterval(-3600)
        let hourTotal = previous.filter { $0.date >= hourStart }.reduce(0) { $0 + $1.units }
        let allowed = min(cap * e.estimatedBolus - e.given, maxPerDose,
                          noMealSafeUnits(input: input, pendingUnits: unforecast), maxPerHour - hourTotal)
        return CorrectionPolicy.roundDown(allowed)
    }

    private static func estimatedBolus(_ habit: MealHabit, therapy: TherapyValues) -> Double? {
        guard habit.estimatedCarbs.isFinite, habit.estimatedCarbs > 0,
              therapy.carbRatio.isFinite, therapy.carbRatio > 0 else { return nil }
        let bolus = habit.estimatedCarbs / therapy.carbRatio
        return bolus.isFinite && bolus > 0 ? bolus : nil
    }

    /// Montée confirmée : ≥ +1,5 mg/dL/min (réglable) sur 15 min dans la fenêtre habituelle, sinon ≥ +2
    /// (réglable) et glycémie > 140.
    private static func riseConfirmed(_ slope15: Double?, current: Double, inWindow: Bool,
                                      settings: AlgorithmSettings) -> Bool {
        guard let slope = slope15 else { return false }
        return inWindow ? slope >= settings.riseSlopeInWindow
            : slope >= settings.riseSlope && current > detectionGlucose
    }

    static func isInWindow(_ date: Date, start: Date) -> Bool {
        date >= start.addingTimeInterval(-windowBefore * 60) && date <= start.addingTimeInterval(windowAfter * 60)
    }

    private enum Anomaly { case none, alert(MealAlert), unknown }

    /// Anomalie d'un épisode actif ; `unknown` si elle ne peut pas être vérifiée (dans le doute, rien).
    /// Baisse : toujours contrôlée. Montée trop forte ou arrêtée : seulement une fois la montée confirmée.
    private static func anomaly(_ e: MealEpisode, habit: MealHabit, past: [GlucosePoint], current: Double?,
                                slope10: Double?) -> Anomaly {
        guard let slope = slope10 else { return .unknown }
        if slope < 0 { return .alert(.falling) }
        guard let riseAt = e.riseConfirmedAt else { return .none }
        guard let current, habit.usualRise.isFinite, habit.usualRise > 0 else { return .unknown }
        // Point de départ : plus basse glycémie entre (début habituel ou montée) − 15 min et la montée.
        let from = min(e.expectedStart, riseAt).addingTimeInterval(-windowBefore * 60)
        guard let base = past.filter({ $0.date >= from && $0.date <= riseAt }).map(\.mgdl).min() else { return .unknown }
        let rise = current - base
        if rise > strongRise * habit.usualRise { return .alert(.riseTooStrong) }
        if slope < stalledSlope && rise < habit.usualRise / 2 { return .alert(.riseStalled) }
        return .none
    }

    /// Début habituel à la date du jour, heure locale.
    static func startDate(_ habit: MealHabit, on date: Date, timeZone: TimeZone) -> Date? {
        guard let hour = habit.usualStart.hour, let minute = habit.usualStart.minute else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(bySettingHour: hour, minute: minute, second: 0, of: date)
    }

    /// Moment selon l'heure, comme Gluciprote (petit-déjeuner 5 h–10 h, collation –11 h 30, déjeuner –14 h 30,
    /// goûter –18 h 30, dîner –21 h 30, puis collation du soir).
    private static func suggestedMoment(_ date: Date, timeZone: TimeZone) -> MealMoment {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        switch (c.hour ?? 0) * 60 + (c.minute ?? 0) {
        case 300..<600: return .breakfast
        case 600..<690: return .morningSnack
        case 690..<870: return .lunch
        case 870..<1110: return .afternoonSnack
        case 1110..<1290: return .dinner
        default: return .eveningSnack
        }
    }
}
