import Foundation

// Moteur du fantôme : à chaque boucle de Loop, ce que la boucle fermée v4 AURAIT fait. Rien n'est envoyé à la
// pompe ; la décision est seulement écrite dans le journal.
// Ordre d'une boucle : verrous → correction → repas, puis plafond de 2 U pour la boucle.
// Les doses du fantôme étant simulées, Loop ne les connaît pas : sa prévision et sa correction les ignorent.
// Le moteur les retire donc lui-même (correction de Loop diminuée, doses « pas encore prévues » pour le repas).

/// Habitudes de repas gardées pour la journée : recalculées au changement de jour local ou des repas saisis.
final class HabitsCache {
    private struct Key: Equatable {
        var day: DateComponents
        var timeZone: String
        var mealCount: Int
        var lastMeal: Date?
        var carbSum: Double
        /// Centile et heures habituelles réglables : un changement de réglage recalcule les habitudes.
        var settings: AlgorithmSettings
    }

    private let lock = NSLock()
    private var key: Key?
    private var cached: [MealHabit] = []
    /// Nombre de calculs réellement faits (tests).
    private(set) var computations = 0

    func habits(for input: GhostInput, settings: AlgorithmSettings = .default) -> [MealHabit] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = input.timeZone
        let current = Key(day: cal.dateComponents([.year, .month, .day], from: input.date),
                          timeZone: input.timeZone.identifier,
                          mealCount: input.meals.count,
                          lastMeal: input.meals.map(\.date).max(),
                          carbSum: input.meals.reduce(0) { $0 + $1.carbs },
                          settings: settings)
        return lock.withLock {
            // NaN dans les glucides : jamais égal à lui-même, donc recalcul (MealHabits les ignore).
            if let key, key == current { return cached }
            cached = MealHabits.habits(meals: input.meals, glucose: input.glucose, now: input.date,
                                       timeZone: input.timeZone, settings: settings)
            key = current
            computations += 1
            return cached
        }
    }
}

public enum GhostEngine {
    /// v4-2 : prévision sur mesure, Loop en garde-fou (`ForecastGuard`).
    public static let algorithmVersion = "v4-2"
    static var maxPerLoop: Double { DoseLimits.current.maxPerLoop }   // U, correction + repas d'une même boucle
    static let unforecastHours = 6.0          // doses du fantôme absentes des prévisions de Loop
    static let unreadableHours = 6.0          // pas de dose de repas après un journal illisible
    static let enteredMealsHours = 6.0        // repas saisis recopiés dans chaque décision : 6 h avant…
    static let enteredMealsFutureHours = 1.0  // … et 1 h après l'heure de la boucle
    static let futureToleranceHours = 1.0     // décision datée au-delà : ignorée pour reprendre l'épisode
    /// Échéances de la glycémie attendue notée dans la prévision d'un repas, en min après le début de l'épisode.
    static let forecastCheckpoints: [Double] = [30, 60, 120, 180]
    static let forecastTolerance = 10.0       // min autour de chaque échéance

    static let habitsCache = HabitsCache()

    /// Libellé de version : « v4-1 » pour les réglages d'origine, « v4-1.n » pour la version n des réglages.
    public static func versionLabel(_ settings: AlgorithmSettings) -> String {
        settings.version == AlgorithmSettings.default.version ? algorithmVersion : "\(algorithmVersion).\(settings.version)"
    }

    /// Décide puis écrit la décision dans le journal, avec l'entrée de la boucle (gardée 14 jours pour le rejeu).
    /// À appeler à chaque boucle.
    /// - Parameter mode: `.ghost` pour le fantôme (seul face au réel), `.live` pour le semi-fermé et le fermé.
    /// - Parameter rules: règles du mode de boucle choisi (§ 2 bis) ; par défaut la référence (boucle ouverte).
    /// - Parameter dosesKnownToLoop: l'algorithme pilote vraiment la pompe (15/11/2026) : ses doses passées sont
    ///   inscrites dans Loop, donc déjà dans l'insuline active réelle et dans la correction de Loop. Elles ne sont
    ///   alors PAS retranchées une deuxième fois (sinon chaque dose compterait double pendant 6 h).
    @discardableResult
    public static func run(_ input: GhostInput, journal: GhostJournal,
                           settings: AlgorithmSettings = .default, mode: EngineMode = .live,
                           rules: GhostRules? = nil, dosesKnownToLoop: Bool = false) -> GhostDecision {
        journal.append(decide(input, journal: journal, settings: settings, mode: mode, rules: rules,
                              dosesKnownToLoop: dosesKnownToLoop), now: input.date,
                       input: input, timeZone: input.timeZone)
    }

    /// Décision de cette boucle, sans l'écrire. L'épisode de repas et l'historique des doses viennent du journal.
    /// Les doses simulées datées du futur restent comptées (dans le doute, moins d'insuline).
    /// - Parameter settings: réglages bornés de l'algorithme (les sécurités n'en dépendent pas).
    /// - Parameter mode: en `.ghost`, l'insuline active des verrous est celle des seules doses du fantôme et
    ///   les repas saisis n'arrêtent rien (voir `EngineMode`) ; en `.live`, insuline active réelle et saisies.
    /// - Parameter rules: règles du mode de boucle. Semi-fermée : la dose de repas devient une proposition, notée
    ///   à part (`proposedMealUnits`) et jamais comptée comme donnée ; l'épisode la garde comme faite (pas de
    ///   nouvelle proposition de la même dose, dans le sens de moins d'insuline). nil : référence, sans mode noté.
    public static func decide(_ original: GhostInput, journal: GhostJournal,
                              settings: AlgorithmSettings = .default, mode: EngineMode = .live,
                              rules: GhostRules? = nil, dosesKnownToLoop: Bool = false) -> GhostDecision {
        var decision = decideReference(original, journal: journal, settings: settings, mode: mode,
                                       dosesKnownToLoop: dosesKnownToLoop)
        guard let rules else { return decision }
        decision.loopMode = rules.mode
        if rules.mealDoses == .proposed, decision.mealUnits > 0 {
            let proposed = decision.mealUnits
            decision.proposedMealUnits = proposed
            decision.mealUnits = 0
            decision.reason += " ; Semi-fermée : repas \(format(proposed)) U proposé à la personne, non injecté dans la simulation"
        }
        return decision
    }

    private static func decideReference(_ original: GhostInput, journal: GhostJournal,
                                        settings: AlgorithmSettings, mode: EngineMode,
                                        dosesKnownToLoop: Bool = false) -> GhostDecision {
        let now = original.date
        // Décisions reconstituées après coup : jamais lues ici (ni épisode, ni doses des 6 h, ni insuline active).
        // Elles ne sont pas dans le fichier vivant ; ce filtre le garantit quand même.
        let history = journal.decisions.filter { !$0.reconstructed }
        let recent = history.filter { $0.date >= now.addingTimeInterval(-unforecastHours * 3600) }
        // Doses simulées des 6 dernières heures (doses datées du futur comptées).
        // Pilotage réel : ces doses sont déjà dans Loop (insuline active, correction), rien à retrancher en plus.
        let ghostRecent = dosesKnownToLoop ? 0 : recent.reduce(0) { $0 + $1.totalUnits }
        var input = original
        if mode == .ghost {
            input.insulinOnBoard = ghostInsulinOnBoard(recent, now: now, curves: input.curves)
        }

        // 1. Verrous.
        let locks = SafetyLocks.active(for: input)

        // 2. Correction : celle de Loop moins ce que le fantôme a déjà « donné » sans que Loop le sache.
        var correctionInput = input
        correctionInput.loopCorrectionUnits = ghostRecent.isFinite && input.loopCorrectionUnits.isFinite
            ? max(0, input.loopCorrectionUnits - ghostRecent) : 0
        let previousCorrections = recent.filter { $0.correctionUnits != 0 }.map { ($0.date, $0.correctionUnits) }
        // Moteur v4-2 : correction d'après la prévision sur mesure, diminuée de la même façon ; la plus petite des
        // deux est retenue (Loop en garde-fou).
        let customFull = input.customPredicted.map { predicted -> Double in
            let full = ForecastGuard.fullCorrection(predicted, therapy: input.therapy, curve: input.curves.curve(at: now),
                                                    now: now)
            return ghostRecent.isFinite && full.isFinite ? max(0, full - ghostRecent) : 0
        }
        let correction = CorrectionPolicy.decide(for: correctionInput, locks: locks, previousAutomatic: previousCorrections,
                                                 customFull: customFull)
        // Ce que les verrous ont empêché (journal des actions) : la même correction, sans eux.
        let blocked = locks.isEmpty ? 0
            : CorrectionPolicy.decide(for: correctionInput, locks: [], previousAutomatic: previousCorrections,
                                      customFull: customFull).units

        // 3. Repas.
        // Repas sautés ou différés par l'utilisateur : appliqués aux habitudes du jour, pour tout ce qui suit.
        let habits = MealDayChanges.apply(habitsCache.habits(for: input, settings: settings),
                                          changes: input.mealChanges ?? [], on: now, timeZone: input.timeZone)
        func blocking(_ since: Date?) -> Bool { since.map { now < $0.addingTimeInterval(unreadableHours * 3600) } ?? false }
        let unreadable = blocking(journal.unreadableSince)
        let unsaved = blocking(journal.unsavedSince)
        // Épisode de la dernière décision AJOUTÉE (l'horloge peut reculer) ; une décision datée de plus d'1 h
        // dans le futur est ignorée.
        let previousEpisode = history.last {
            $0.date <= now.addingTimeInterval(futureToleranceHours * 3600)
        }?.episode
        var mealUnits = 0.0
        var episode: MealEpisode?
        var alert: MealAlert?
        var clamped = false
        var capped = 0.0
        if !unreadable && !unsaved {
            let step = MealPlanner.step(
                input: input, habits: habits, state: previousEpisode,
                previousMealDoses: recent.filter { $0.mealUnits != 0 }.map { ($0.date, $0.mealUnits) },
                unforecastDoses: ghostRecent + correction.units, requireFullHistory: false, settings: settings,
                ignoreEnteredMeals: mode == .ghost)
            episode = step.episode
            alert = step.alert
            // 4. Plafond de la boucle : 2 U au total, le repas est réduit en premier. Si la correction prend
            // les 2 U, le repas tombe à 0 mais l'épisode garde son état (pré-bolus « fait » avec `given`
            // diminué) : il ne sera pas redonné, dans le sens de moins d'insuline.
            mealUnits = CorrectionPolicy.roundDown(min(step.dose, max(0, maxPerLoop - correction.units)))
            if mealUnits < step.dose {
                clamped = true
                capped = step.dose - mealUnits
                episode?.given -= capped
            }
        }

        // Nouvel épisode à cette boucle : un repas repéré.
        var detected: DetectedMeal?
        var forecast: MealForecast?
        if let e = episode, e.expectedStart != previousEpisode?.expectedStart || e.moment != previousEpisode?.moment {
            let habit = habits.first { $0.moment == e.moment && $0.dayKind == e.dayKind }
            detected = DetectedMeal(start: now, estimatedCarbs: habit?.estimatedCarbs ?? 0,
                                    insufficientHistory: e.insufficientHistory, knownMeals: habit?.knownMeals ?? 0)
            forecast = mealForecast(e, carbs: habit?.estimatedCarbs ?? 0, firstDose: mealUnits, input: input,
                                    settings: settings,
                                    previousGhost: recent.filter { $0.totalUnits > 0 }.map { ($0.date, $0.totalUnits) })
        }

        let current = input.glucose.filter { $0.date <= now && $0.mgdl.isFinite }.max { $0.date < $1.date }?.mgdl
        let entered = input.meals.filter {
            $0.date >= now.addingTimeInterval(-enteredMealsHours * 3600)
                && $0.date <= now.addingTimeInterval(enteredMealsFutureHours * 3600)
        }
        var decision = GhostDecision(
            date: now, correctionUnits: correction.units, mealUnits: mealUnits, locks: locks,
            detectedMeal: detected,
            reason: reason(locks: locks, correction: correction, mealUnits: mealUnits, episode: episode,
                           alert: alert, unreadable: unreadable, unsaved: unsaved, clamped: clamped,
                           notes: (mealUnits == 0 ? [MealPlanner.manualBreakfastNote(input: input, habits: habits,
                                                                                      settings: settings)] : [])
                               .compactMap { $0 } + (input.notes ?? [])),
            realBolusUnits: input.realBolusUnits, glucose: current, insulinOnBoard: input.insulinOnBoard,
            needsValidation: correction.needsValidation, alert: alert, episode: episode,
            insufficientHistory: episode?.insufficientHistory ?? false,
            algorithmVersion: versionLabel(settings), enteredMeals: entered, mealForecast: forecast)
        if blocked > 0 && blocked.isFinite { decision.blockedCorrectionUnits = blocked }
        if capped > 0 && capped.isFinite { decision.cappedMealUnits = capped }
        if correction.needsValidation, let units = correction.validationUnits, units > 0, units.isFinite {
            decision.validationUnits = units
        }
        return decision
    }

    /// Insuline active des seules doses du fantôme (modèle de Loop), pour le mode `.ghost`.
    static func ghostInsulinOnBoard(_ recent: [GhostDecision], now: Date, curves: InsulinCurveHistory) -> Double {
        // Dose datée du futur (horloge revenue en arrière) : comptée entière, dans le doute.
        recent.filter { $0.totalUnits > 0 && $0.totalUnits.isFinite }.reduce(0) {
            $0 + $1.totalUnits
                * (1 - curves.curve(at: $1.date).cumulativeEffect(minutes: max(0, now.timeIntervalSince($1.date) / 60)))
        }
    }

    /// Absorption des glucides estimés : linéaire sur 3 h à partir de l'heure prévue du repas (les habitudes ne
    /// donnent pas de durée).
    static let carbAbsorptionMinutes = 180.0

    // MARK: - Prévision du repas

    /// Ce que le fantôme prévoit au début de l'épisode : heure, glucides, doses (dose de cette boucle puis le reste
    /// jusqu'à la part totale), glycémie attendue d'après la prévision de Loop (qui contient le repas s'il est
    /// saisi) à +30, +60, +120 et +180 min.
    private static func mealForecast(_ e: MealEpisode, carbs: Double, firstDose: Double, input: GhostInput,
                                     settings: AlgorithmSettings, previousGhost: [(Date, Double)]) -> MealForecast {
        let now = input.date
        var doses: [PlannedDose] = []
        if firstDose > 0 { doses.append(PlannedDose(date: now, units: firstDose)) }
        if !e.stopped, e.estimatedBolus.isFinite {
            let total = CorrectionPolicy.roundDown(min(MealPlanner.maxTotalShare, settings.totalShare) * e.estimatedBolus)
            let rest = CorrectionPolicy.roundDown(total - firstDose)
            if rest > 0 { doses.append(PlannedDose(date: max(now, e.riseConfirmedAt ?? e.expectedStart), units: rest)) }
        }
        let expected = expectedGlucose(input: input, carbs: carbs, mealStart: e.expectedStart,
                                       ghostDoses: previousGhost + doses.map { ($0.date, $0.units) })
        return MealForecast(createdAt: now, moment: e.moment, expectedStart: e.expectedStart,
                            estimatedCarbs: carbs.isFinite ? carbs : 0, plannedDoses: doses,
                            expectedGlucose: expected, anticipated: e.anticipated,
                            algorithmVersion: settings.version, expectedIncludesMeal: true)
    }

    /// Glycémie attendue à +30, +60, +120, +180 min avec le repas : prévision « insuline seule » de Loop
    /// + effet des glucides estimés (sensibilité ÷ ratio, absorption linéaire sur 3 h depuis l'heure prévue)
    /// − effet des doses du fantôme (déjà données et prévues ; courbe d'action de l'insuline de Loop).
    /// Tout ou rien : une échéance impossible à calculer → aucune (l'onglet affiche « prévision indisponible »).
    static func expectedGlucose(input: GhostInput, carbs: Double, mealStart: Date,
                                ghostDoses: [(Date, Double)]) -> [ExpectedGlucose] {
        let now = input.date
        let isf = input.therapy.sensitivity, ratio = input.therapy.carbRatio
        guard isf.isFinite, isf > 0, ratio.isFinite, ratio > 0, carbs.isFinite, carbs >= 0,
              ghostDoses.allSatisfy({ $0.1.isFinite }) else { return [] }
        let base = input.predictedInsulinOnly.filter { $0.mgdl.isFinite }
        func absorbed(_ date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(mealStart) / 60 / carbAbsorptionMinutes))
        }
        var result: [ExpectedGlucose] = []
        for minutes in forecastCheckpoints {
            let target = now.addingTimeInterval(minutes * 60)
            guard let nearest = base.min(by: {
                abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
            }), abs(nearest.date.timeIntervalSince(target)) <= forecastTolerance * 60 else { return [] }
            let carbEffect = carbs * isf / ratio * (absorbed(target) - absorbed(now))
            let doseEffect = ghostDoses.reduce(0) { sum, dose in
                let curve = input.curves.curve(at: dose.0)
                return sum + dose.1 * isf * (curve.cumulativeEffect(minutes: target.timeIntervalSince(dose.0) / 60)
                                             - curve.cumulativeEffect(minutes: now.timeIntervalSince(dose.0) / 60))
            }
            let value = nearest.mgdl + carbEffect - doseEffect
            guard value.isFinite else { return [] }
            result.append(ExpectedGlucose(minutes: minutes, mgdl: value))
        }
        return result
    }

    // MARK: - Raison

    private static func reason(locks: [SafetyLock], correction: CorrectionDecision, mealUnits: Double,
                               episode: MealEpisode?, alert: MealAlert?, unreadable: Bool, unsaved: Bool,
                               clamped: Bool, notes: [String]) -> String {
        var parts: [String] = []
        if locks.contains(.night) {
            parts.append("nuit (0 h – 6 h) : aucune dose automatique")
        }
        let others = locks.filter { $0 != .night }
        if !others.isEmpty {
            parts.append("Verrous actifs : " + others.map(\.rawValue).joined(separator: ", "))
        }
        if locks.isEmpty { parts.append(correction.reason) }
        if unreadable {
            parts.append("Repas : journal illisible, aucune dose de repas pendant 6 h")
        } else if unsaved {
            parts.append("Repas : journal non enregistré, aucune dose de repas pendant 6 h")
        } else if let alert {
            parts.append("Alerte repas : " + alert.label)
        } else if mealUnits > 0 {
            var meal = "Repas : \(format(mealUnits)) U"
            if clamped { meal += " (réduit, 2 U au plus par boucle)" }
            parts.append(meal)
        } else if episode?.stopped == true {
            parts.append("Repas : épisode arrêté")
        }
        if episode?.insufficientHistory == true, alert != .unusualTime {
            parts.append("historique de moins de 30 repas")
        }
        // Remarques du connecteur (« pompe simulée », repas illisibles…), toujours en dernier.
        parts.append(contentsOf: notes.filter { !$0.isEmpty })
        return parts.joined(separator: " ; ")
    }

    private static func format(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        let trimmed = text.replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        return trimmed.replacingOccurrences(of: ".", with: ",")
    }
}
