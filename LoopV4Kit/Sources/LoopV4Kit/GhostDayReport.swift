import Foundation

// Données d'un jour pour l'onglet Fantôme (tâche 8) : glycémies, doses réelles et simulées, repas prévus face aux
// repas réels, décisions marquantes, propositions de basale. Fonctions pures, lecture seule : rien ici ne peut
// écrire le journal ni envoyer quoi que ce soit à la pompe.

/// Un repas de la journée : prévu par le fantôme (avec son analyse) et/ou saisi.
public struct GhostMealRow: Equatable, Sendable, Identifiable {
    public var id: String
    /// `nil` : repas saisi que le fantôme n'avait ni prévu ni repéré.
    public var forecast: MealForecast?
    public var review: MealReviewResult?
    public var entered: MealRecord?
    /// Prévision faite sur moins de 30 repas connus.
    public var insufficientHistory: Bool
    /// Doses réelles et simulées de la fenêtre du repas (ouverture − 30 min à + 4 h, ou repas saisi ± même fenêtre).
    public var realUnits: Double
    /// Doses réellement données par le fantôme (pas le plan), total = `ghostUnits`.
    public var ghostDoses: [PlannedDose] = []
    public var ghostUnits: Double
    /// Ce qui a bloqué le fantôme autour du repas (45 min avant à 60 min après) : verrous, petit-déjeuner manuel.
    public var blockers: [String] = []
    /// Heure de référence pour le tri.
    public var date: Date
}

/// Une proposition de basale temporaire du jour et ce qu'elle est devenue.
public struct GhostProposalRow: Equatable, Sendable, Identifiable {
    public var id: UUID { proposal.id }
    public var proposal: TempBasalProposal
    /// Dernier événement connu (proposée, validée, envoyée, refusée, expirée…).
    public var outcome: ProposalEvent.Kind
    public var outcomeDate: Date
    public var detail: String?

    /// Libellé du sort de la proposition.
    public var outcomeText: String {
        switch outcome {
        case .proposed: return "sans réponse"
        case .accepted: return "validée, envoi en cours"
        case .applied: return "appliquée"
        case .failed: return "échec de l'envoi"
        case .refused: return "refusée"
        case .expired: return "expirée"
        case .cancelled: return "arrêtée"
        case .declared: return "notée, à faire sur le PDM"
        }
    }
}

/// Tout ce que l'onglet montre pour un jour local.
public struct GhostDayReport {
    public var day: Date
    public var timeZone: TimeZone
    public var comparison: DayComparison
    public var glucose: [GlucosePoint]
    public var realDoses: [PlannedDose]
    public var ghostDoses: [PlannedDose]
    public var meals: [GhostMealRow]
    /// Décisions du jour, ordre chronologique.
    public var decisions: [GhostDecision]
    public var proposals: [GhostProposalRow]

    /// Décisions du jour reconstituées après coup (« Reconstitution ») : toutes, une partie ou aucune.
    public var reconstructedDecisions: Int { decisions.filter(\.reconstructed).count }
    /// Étiquette du jour : « Reconstitué », « Reconstitué en partie » ou `nil` (décisions prises en direct).
    public var reconstructionLabel: String? {
        let n = reconstructedDecisions
        guard n > 0 else { return nil }
        return n == decisions.count ? "Reconstitué" : "Reconstitué en partie"
    }

    /// Décisions où il s'est passé quelque chose (dose, repas, alerte, validation, verrous qui changent).
    public var notableDecisions: [GhostDecision] {
        var previousLocks: [SafetyLock]? = nil
        var result: [GhostDecision] = []
        for d in decisions {
            if Self.isNotable(d, previousLocks: previousLocks) { result.append(d) }
            previousLocks = d.locks
        }
        return result
    }

    /// La nuit (V9), les verrous qui basculent ne comptent pas : aucune dose n'est possible de toute façon.
    static func isNotable(_ d: GhostDecision, previousLocks: [SafetyLock]?) -> Bool {
        let lockChange = !d.locks.contains(.night)
            && (previousLocks.map { Set($0) != Set(d.locks) } ?? !d.locks.isEmpty)
        return d.totalUnits > 0 || d.proposedMealUnits > 0 || d.realBolusUnits > 0 || d.alert != nil || d.detectedMeal != nil || d.needsValidation
            || d.mealForecast != nil || lockChange
    }

    static let mealMatchMinutes = 90.0        // repas saisi ↔ prévision (autour de l'heure prévue)
    static let blockerBeforeMinutes = 45.0    // verrous cherchés de 45 min avant…
    static let blockerAfterMinutes = 60.0     // … à 60 min après le repas

    /// « V1 glycémie < 120 », « V10 alcool »… (valeurs lues dans les constantes des verrous).
    public static func lockLabel(_ lock: SafetyLock) -> String {
        let n = MealReview.number
        let text: String
        switch lock {
        case .lowGlucose: text = "glycémie < \(n(SafetyLocks.lowGlucoseLimit))"
        case .lowPrediction: text = "prévision < \(n(SafetyLocks.lowPredictionLimit))"
        case .falling: text = "baisse rapide"
        case .highIOB: text = "insuline active > \(n(SafetyLocks.highIOBLimit)) U"
        case .staleGlucose: text = "glycémie trop ancienne"
        case .unreliableSensor: text = "capteur peu fiable"
        case .pumpUncertain: text = "pompe incertaine"
        case .activity: text = "activité"
        case .night: text = "nuit"
        case .alcohol: text = "alcool"
        }
        return lock.rawValue + " " + text
    }

    /// Construit le rapport du jour local contenant `day`.
    public static func build(journal: GhostJournal, proposals events: [ProposalEvent], day: Date,
                             timeZone: TimeZone) -> GhostDayReport {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        // Le jour et ses voisins (repas saisis vus jusqu'à 6 h après, épisodes ouverts la veille).
        let all = journal.decisions(from: start.addingTimeInterval(-86400), to: end.addingTimeInterval(86400),
                                    timeZone: timeZone)
        let ofDay = all.filter { $0.date >= start && $0.date < end }

        let glucose = ofDay.compactMap { d in d.glucose.flatMap { $0.isFinite ? GlucosePoint(date: d.date, mgdl: $0) : nil } }
        let real = ofDay.filter { $0.realBolusUnits > 0 && $0.realBolusUnits.isFinite }
            .map { PlannedDose(date: $0.date, units: $0.realBolusUnits) }
        let ghost = ofDay.filter { $0.totalUnits > 0 && $0.totalUnits.isFinite }
            .map { PlannedDose(date: $0.date, units: $0.totalUnits) }

        return GhostDayReport(day: start, timeZone: timeZone,
                              comparison: journal.comparison(on: start, timeZone: timeZone),
                              glucose: glucose, realDoses: real, ghostDoses: ghost,
                              meals: mealRows(all, from: start, to: end),
                              decisions: ofDay, proposals: proposalRows(events, from: start, to: end))
    }

    /// Analyses des repas dont l'épisode s'est ouvert entre `start` et `end` (pour le débrief sur 7 jours).
    public static func reviews(journal: GhostJournal, from start: Date, to end: Date) -> [MealReviewResult] {
        let all = journal.decisions(from: start.addingTimeInterval(-86400), to: end.addingTimeInterval(86400))
        return mealRows(all, from: start, to: end).compactMap(\.review)
    }

    /// Lignes de repas : une par prévision ouverte dans la période, puis les repas saisis qu'aucune prévision ne
    /// couvre (± 90 min autour de l'heure prévue).
    static func mealRows(_ chronological: [GhostDecision], from start: Date, to end: Date) -> [GhostMealRow] {
        let entered = GhostJournal.enteredMeals(chronological)
            .filter { $0.carbs.isFinite && $0.carbs > 0 }
            .sorted { $0.date < $1.date }
        let forecasts = chronological.compactMap { d -> (GhostDecision, MealForecast)? in
            guard let f = d.mealForecast, f.createdAt >= start, f.createdAt < end else { return nil }
            return (d, f)
        }
        // Appariement prévision ↔ repas saisi : les paires les plus proches d'abord, chacune une seule fois.
        var pairs: [(f: Int, m: Int, distance: TimeInterval)] = []
        for (i, item) in forecasts.enumerated() {
            for (j, meal) in entered.enumerated() {
                let distance = abs(meal.date.timeIntervalSince(item.1.expectedStart))
                if distance <= mealMatchMinutes * 60 { pairs.append((i, j, distance)) }
            }
        }
        pairs.sort { $0.distance < $1.distance }
        var match: [Int: Int] = [:]
        var used = Set<Int>()
        for p in pairs where match[p.f] == nil && !used.contains(p.m) {
            match[p.f] = p.m
            used.insert(p.m)
        }

        let glucose = chronological.compactMap { d in d.glucose.flatMap { $0.isFinite ? GlucosePoint(date: d.date, mgdl: $0) : nil } }
        func given(around date: Date) -> [PlannedDose] {
            let from = date.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60)
            let to = date.addingTimeInterval(MealReview.windowHours * 3600)
            return chronological.filter { $0.date >= from && $0.date <= to && $0.totalUnits > 0 && $0.totalUnits.isFinite }
                .map { PlannedDose(date: $0.date, units: $0.totalUnits) }
        }
        func blockers(around date: Date) -> [String] {
            let around = chronological.filter {
                $0.date >= date.addingTimeInterval(-blockerBeforeMinutes * 60)
                    && $0.date <= date.addingTimeInterval(blockerAfterMinutes * 60)
            }
            var result = SafetyLock.allCases.filter { l in around.contains { $0.locks.contains(l) } }.map(lockLabel)
            for rule in ["petit-déjeuner manuel le week-end", "vacances : petit-déjeuner manuel"]
                where around.contains(where: { $0.reason.contains(rule) }) {
                result.append(rule)
            }
            return result
        }
        let realDoses = chronological.filter { $0.realBolusUnits > 0 }.map { ($0.date, $0.realBolusUnits) }
        let ghostDoses = chronological.filter { $0.totalUnits > 0 }.map { ($0.date, $0.totalUnits) }
        func nextLimit(_ date: Date) -> Date {
            entered.first(where: { $0.date > date }).map { $0.date.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60) }
                ?? .distantFuture
        }
        /// Doses de la fenêtre d'un repas saisi : 30 min avant jusqu'à 4 h après, arrêtée 30 min avant le repas
        /// saisi suivant (le bolus du repas suivant n'est pas compté deux fois).
        func total(_ doses: [(Date, Double)], around date: Date) -> Double {
            let from = date.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60)
            var to = date.addingTimeInterval(MealReview.windowHours * 3600)
            if let next = entered.first(where: { $0.date > date }) {
                to = min(to, next.date.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60))
            }
            return doses.filter { $0.0 >= from && $0.0 < to && $0.1.isFinite }.reduce(0) { $0 + $1.1 }
        }

        var rows: [GhostMealRow] = forecasts.enumerated().map { i, item in
            let decision = item.0
            var forecast = item.1
            // Ancienne prévision (courbe de Loop sans le repas) : pas de glycémie attendue à comparer.
            if forecast.expectedIncludesMeal != true { forecast.expectedGlucose = [] }
            let meal = match[i].map { entered[$0] }
            var review = MealReview.review(forecast: forecast, actual: glucose, enteredMeal: meal,
                                           realDoses: realDoses, ghostDoses: ghostDoses)
            // Fenêtre arrêtée 30 min avant le repas saisi suivant (hors repas apparié) : liste et totaux cohérents.
            let limit = entered.enumerated().first(where: { $0.offset != match[i] && $0.element.date > forecast.createdAt })
                .map(\.element)
                .map { $0.date.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60) } ?? .distantFuture
            let given = given(around: forecast.createdAt).filter { $0.date < limit }
            review.ghostUnits = given.reduce(0) { $0 + $1.units }
            let from = forecast.createdAt.addingTimeInterval(-MealReview.dosesBeforeMinutes * 60)
            let to = min(forecast.createdAt.addingTimeInterval(MealReview.windowHours * 3600), limit)
            review.realUnits = realDoses.filter { $0.0 >= from && $0.0 <= to && $0.0 < limit && $0.1.isFinite }
                .reduce(0) { $0 + $1.1 }
            return GhostMealRow(id: "prevision-\(decision.sequence)", forecast: forecast, review: review,
                                entered: meal, insufficientHistory: decision.insufficientHistory
                                    || decision.detectedMeal?.insufficientHistory == true,
                                realUnits: review.realUnits, ghostDoses: given,
                                ghostUnits: review.ghostUnits,
                                blockers: blockers(around: forecast.expectedStart), date: forecast.createdAt)
        }
        for (j, meal) in entered.enumerated() where !used.contains(j) && meal.date >= start && meal.date < end {
            rows.append(GhostMealRow(id: "saisi-\(meal.id ?? String(meal.date.timeIntervalSinceReferenceDate))",
                                     forecast: nil, review: nil, entered: meal, insufficientHistory: false,
                                     realUnits: total(realDoses, around: meal.date),
                                     ghostDoses: given(around: meal.date).filter { $0.date < nextLimit(meal.date) },
                                     ghostUnits: total(ghostDoses, around: meal.date),
                                     blockers: blockers(around: meal.date), date: meal.date))
        }
        return rows.sorted { $0.date < $1.date }
    }

    /// Propositions notifiées dans la période, avec leur dernier événement.
    static func proposalRows(_ events: [ProposalEvent], from start: Date, to end: Date) -> [GhostProposalRow] {
        var order: [UUID] = []
        var rows: [UUID: GhostProposalRow] = [:]
        for e in events.sorted(by: { $0.date < $1.date }) {
            let id = e.proposal.id
            if e.kind == .proposed {
                guard e.date >= start, e.date < end, rows[id] == nil else { continue }
                order.append(id)
                rows[id] = GhostProposalRow(proposal: e.proposal, outcome: .proposed, outcomeDate: e.date, detail: nil)
            } else if var row = rows[id] {
                row.outcome = e.kind
                row.outcomeDate = e.date
                row.detail = e.detail
                rows[id] = row
            }
        }
        return order.compactMap { rows[$0] }
    }
}

extension GhostJournal {
    /// Journal lu sans jamais écrire (ni copie de côté, ni purge sur le disque) : pour l'onglet Fantôme, qui ne
    /// doit pas toucher au fichier que la boucle écrit. Fichier absent ou illisible : journal vide, et
    /// `readable == false` si le fichier existait.
    public static func readOnly(fileURL: URL = GhostJournal.journalURL) -> (journal: GhostJournal, readable: Bool) {
        // Les jours archivés (fichiers par jour, résumés) sont lus à la demande, jamais écrits.
        let journal = GhostJournal.readingArchives(in: fileURL.deletingLastPathComponent())
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return (journal, true) }
        guard let data = try? Data(contentsOf: fileURL),
              var content = try? JSONDecoder().decode(FileContent.self, from: data) else { return (journal, false) }
        content.normalizeSequence()
        journal.load(content)
        return (journal, true)
    }

    /// Repas saisis connus du journal (dernière version de chaque saisie).
    public var knownEnteredMeals: [MealRecord] {
        Self.enteredMeals(decisions.sorted { ($0.date, $0.sequence) < ($1.date, $1.sequence) })
    }
}
