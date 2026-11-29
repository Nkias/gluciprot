import Foundation

// « Reconstitution » : au premier lancement de Loop v4, le fantôme refait les 14 jours d'avant sa première
// décision en direct, à partir des données déjà là (glycémies, doses réelles, glucides de Loop, repas de
// Gluciprote, réglages). Sans elle, l'onglet Fantôme, les débriefs et le rapport hebdomadaire restent vides
// pendant deux semaines.
//
// Règles :
// - Mode fantôme (contrefactuel), exactement comme une boucle en direct : `GhostEngine.run(mode: .ghost)` avec
//   `now` = heure du pas (5 min), mêmes verrous (nuit 0 h – 6 h comprise), mêmes règles du petit-déjeuner
//   (week-end, vacances). Les réglages de l'algorithme sont ceux en vigueur à l'heure du pas.
// - La prévision de Loop de l'époque n'est gardée nulle part : elle est ESTIMÉE (effet de l'insuline et des
//   glucides, comme la démonstration `GhostDemoTests`) et la raison de chaque décision le dit.
// - Les décisions vont dans les fichiers par jour (`ghost-decisions-AAAA-MM-JJ.json`), marquées
//   `reconstructed`, avec des numéros d'ordre NÉGATIFS et fixes (−k pour le pas k × 5 min avant l'ancrage) :
//   jamais dans le fichier vivant, jamais en collision avec les numéros du direct, et un jour refait après une
//   interruption ne crée pas de doublon.
// - Règle de sécurité (choisie et testée) : le fantôme en direct repart de zéro. Il ne lit jamais une décision
//   reconstituée (ni épisode, ni règle des 6 h des doses de repas, ni insuline active du fantôme) : elles ne
//   servent qu'à l'affichage et à l'analyse. Aucune proposition, aucune notification, aucun appel à Claude ici.
// - Un jour à la fois (l'appelant rend la main entre deux jours) ; l'état (`ghost-reconstruction.json`) permet
//   de reprendre après une interruption, et de refaire un jour dont le fichier a disparu.

/// Insuline réellement délivrée : bolus (`start == end`), ou écart de basale par rapport à la programmée
/// (négatif pour une basale basse ou une coupure) sur [start, end].
public struct PastInsulinDelivery: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var units: Double
    public var isBolus: Bool

    public init(start: Date, end: Date, units: Double, isBolus: Bool) {
        self.start = start
        self.end = end
        self.units = units
        self.isBolus = isBolus
    }
}

/// Glucides saisis dans Loop.
public struct CarbIntake: Codable, Equatable, Sendable {
    public var date: Date
    public var grams: Double

    public init(date: Date, grams: Double) {
        self.date = date
        self.grams = grams
    }
}

/// Réglages thérapeutiques d'une journée, par tranche de 30 min (les programmes de Loop changent au plus toutes
/// les 30 min). Ce sont les programmes ACTUELS : l'historique des réglages n'est pas gardé par Loop.
public struct TherapySchedule: Codable, Equatable, Sendable {
    public static let slotMinutes = 30
    public static let slotCount = 24 * 60 / slotMinutes

    public var timeZone: TimeZone
    /// `slotCount` valeurs, de minuit à 23 h 30.
    public var slots: [TherapyValues]

    public init?(timeZone: TimeZone, slots: [TherapyValues]) {
        guard slots.count == Self.slotCount else { return nil }
        self.timeZone = timeZone
        self.slots = slots
    }

    /// Lit les programmes à chaque tranche d'une journée (`day`, par défaut aujourd'hui).
    public static func sampling(timeZone: TimeZone, day: Date = Date(),
                                _ value: (Date) -> TherapyValues) -> TherapySchedule {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let slots = (0..<slotCount).map { i -> TherapyValues in
            let minutes = i * slotMinutes
            let date = cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: start)
                ?? start.addingTimeInterval(Double(minutes) * 60)
            return value(date)
        }
        return TherapySchedule(timeZone: timeZone, slots: slots)!
    }

    /// Valeurs en vigueur à l'heure locale de `date`.
    public func values(at date: Date) -> TherapyValues {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        let index = ((c.hour ?? 0) * 60 + (c.minute ?? 0)) / Self.slotMinutes
        return slots[min(max(index, 0), slots.count - 1)]
    }
}

/// Tout ce que la reconstitution lit, réuni une fois par l'appelant (magasins de Loop, `glucoprot.json`).
public struct ReconstructionHistory: Sendable {
    /// Mesures du capteur (pas les saisies à la main).
    public var glucose: [GlucosePoint]
    public var insulin: [PastInsulinDelivery]
    /// Glucides pour la prévision estimée (Loop, complétés par Gluciprote : voir `mergeCarbs`).
    public var carbs: [CarbIntake]
    /// Repas de Gluciprote (habitudes, comparaison).
    public var meals: [MealRecord]
    /// Heures des repas de Gluciprote avec alcool.
    public var alcohol: [Date]
    public var therapy: TherapySchedule
    public var vacations: [VacationPeriod]
    public var timeZone: TimeZone
    /// Avant cette date, les doses de Loop manquent (Loop n'en garde que 7 jours) : bolus de Gluciprote,
    /// basale supposée programmée. `nil` : aucune dose de Loop.
    public var doseCoverageStart: Date?
    /// Courbes d'insuline datées du réglage de Loop : chaque dose avec celle de sa date.
    public var insulinCurves: InsulinCurveHistory

    public init(glucose: [GlucosePoint], insulin: [PastInsulinDelivery], carbs: [CarbIntake], meals: [MealRecord],
                alcohol: [Date], therapy: TherapySchedule, vacations: [VacationPeriod], timeZone: TimeZone,
                doseCoverageStart: Date?, insulinCurves: InsulinCurveHistory) {
        self.glucose = glucose
        self.insulin = insulin
        self.carbs = carbs
        self.meals = meals
        self.alcohol = alcohol
        self.therapy = therapy
        self.vacations = vacations
        self.timeZone = timeZone
        self.doseCoverageStart = doseCoverageStart
        self.insulinCurves = insulinCurves
    }

    /// Glycémies de Loop, complétées par celles de Gluciprote là où Loop n'a rien à moins de 4 min (Loop ne
    /// garde que 7 jours).
    public static func mergeGlucose(loop: [GlucosePoint], gluciprote: [GlucosePoint]) -> [GlucosePoint] {
        let base = loop.filter { $0.mgdl.isFinite && $0.date.timeIntervalSinceReferenceDate.isFinite }
            .sorted { $0.date < $1.date }
        let dates = base.map(\.date)
        let extra = gluciprote.filter { p in
            guard p.mgdl.isFinite, p.date.timeIntervalSinceReferenceDate.isFinite else { return false }
            let i = Sorted.firstIndex(dates, after: p.date.addingTimeInterval(-240), inclusive: true)
            return !(i < dates.count && dates[i] <= p.date.addingTimeInterval(240))
        }
        return (base + extra).sorted { $0.date < $1.date }
    }

    /// Doses de Loop, et bolus de Gluciprote d'AVANT la première dose de Loop (après, la pompe les connaît déjà :
    /// pas de double compte).
    public static func mergeInsulin(loop: [PastInsulinDelivery], gluciproteBoluses: [PlannedDose]) -> [PastInsulinDelivery] {
        let valid = loop.filter { $0.units.isFinite && $0.start.timeIntervalSinceReferenceDate.isFinite
            && $0.end.timeIntervalSinceReferenceDate.isFinite }
        let coverage = valid.map(\.start).min()
        let extra = gluciproteBoluses.filter { b in
            b.units.isFinite && b.units > 0 && coverage.map { b.date < $0 } ?? true
        }.map { PastInsulinDelivery(start: $0.date, end: $0.date, units: $0.units, isBolus: true) }
        return (valid + extra).sorted { $0.start < $1.start }
    }

    /// Glucides de Loop, et repas de Gluciprote sans saisie Loop correspondante (même heure à 30 min près,
    /// glucides à 20 % ou 5 g près).
    public static func mergeCarbs(loop: [CarbIntake], meals: [MealRecord]) -> [CarbIntake] {
        let base = loop.filter { $0.grams.isFinite && $0.grams > 0 }
        let extra = meals.filter { m in
            m.carbs.isFinite && m.carbs > 0 && !base.contains {
                abs($0.date.timeIntervalSince(m.date)) <= 1800 && abs($0.grams - m.carbs) <= max(5, 0.2 * m.carbs)
            }
        }.map { CarbIntake(date: $0.date, grams: $0.carbs) }
        return (base + extra).sorted { $0.date < $1.date }
    }
}

/// Recherche dans un tableau de dates trié.
enum Sorted {
    /// Premier indice dont la date est après `date` (ou égale si `inclusive`).
    static func firstIndex(_ dates: [Date], after date: Date, inclusive: Bool = false) -> Int {
        var low = 0, high = dates.count
        while low < high {
            let mid = (low + high) / 2
            if dates[mid] < date || (!inclusive && dates[mid] == date) { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// Construit l'entrée du fantôme à une heure passée, comme le connecteur l'aurait fait en direct. Tableaux triés
/// une fois, recherches par dichotomie : chaque pas coûte la même chose, quelle que soit la durée de l'historique.
public final class ReconstructionInputBuilder {
    /// Note recopiée dans chaque décision reconstituée.
    public static let note = "reconstitué après coup : prévision de Loop estimée, réglages actuels"
    static let noLoopDosesNote = "doses : bolus de Gluciprote, basale inconnue"
    static let mealHistoryDays = 90.0
    static let glucoseWindow: TimeInterval = 3 * 3600

    let history: ReconstructionHistory
    private let glucose: [GlucosePoint]
    private let glucoseDates: [Date]
    /// Insuline découpée en morceaux de 5 min au plus (une basale temporaire agit pendant sa durée).
    /// `start` : début de la dose, qui choisit la courbe d'insuline (comme dans Loop).
    private let pieces: [(date: Date, units: Double, start: Date)]
    private let pieceDates: [Date]
    private let boluses: [(date: Date, units: Double)]
    private let bolusDates: [Date]
    private let carbs: [CarbIntake]
    private let carbDates: [Date]
    private let meals: [MealRecord]
    private let mealDates: [Date]
    private let alcohol: [Date]

    public init(_ history: ReconstructionHistory) {
        self.history = history
        glucose = history.glucose.filter { $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        glucoseDates = glucose.map(\.date)
        var pieces: [(date: Date, units: Double, start: Date)] = []
        var boluses: [(date: Date, units: Double)] = []
        for d in history.insulin where d.units.isFinite && d.units != 0 {
            let duration = d.end.timeIntervalSince(d.start)
            if d.isBolus || duration <= 0 {
                pieces.append((d.start, d.units, d.start))
                if d.isBolus { boluses.append((d.start, d.units)) }
            } else {
                let count = max(1, Int((duration / 300).rounded(.up)))
                let step = duration / Double(count)
                for i in 0..<count {
                    pieces.append((d.start.addingTimeInterval(step * (Double(i) + 0.5)), d.units / Double(count), d.start))
                }
            }
        }
        self.pieces = pieces.sorted { $0.date < $1.date }
        pieceDates = self.pieces.map(\.date)
        self.boluses = boluses.sorted { $0.date < $1.date }
        bolusDates = self.boluses.map(\.date)
        carbs = history.carbs.filter { $0.grams.isFinite }.sorted { $0.date < $1.date }
        carbDates = carbs.map(\.date)
        meals = history.meals.filter { $0.date.timeIntervalSinceReferenceDate.isFinite }.sorted { $0.date < $1.date }
        mealDates = meals.map(\.date)
        alcohol = history.alcohol.sorted()
    }

    /// Entrée de la boucle de `now` ; `previous` = boucle précédente (bolus réels dans ]previous, now]).
    /// `nil` sans aucune glycémie dans les 3 h (le fantôme n'aurait rien à juger).
    public func input(at now: Date, previous: Date?) -> GhostInput? {
        let g0 = Sorted.firstIndex(glucoseDates, after: now.addingTimeInterval(-Self.glucoseWindow))
        let g1 = Sorted.firstIndex(glucoseDates, after: now)
        guard g0 < g1 else { return nil }
        let past = Array(glucose[g0..<g1])
        let current = past[past.count - 1].mgdl
        let therapy = history.therapy.values(at: now)
        let isf = therapy.sensitivity, ratio = therapy.carbRatio

        // Insuline encore en action (au-delà de la plus longue durée réglée, son effet est fini).
        let curves = history.insulinCurves
        let p0 = Sorted.firstIndex(pieceDates, after: now.addingTimeInterval(-curves.longestMinutes * 60))
        let p1 = Sorted.firstIndex(pieceDates, after: now)
        let recent = pieces[p0..<p1]
        let c0 = Sorted.firstIndex(carbDates, after: now.addingTimeInterval(-GhostEngine.carbAbsorptionMinutes * 60))
        let c1 = Sorted.firstIndex(carbDates, after: now)
        let recentCarbs = carbs[c0..<c1]

        func absorbed(_ minutes: Double) -> Double { min(1, max(0, minutes / GhostEngine.carbAbsorptionMinutes)) }
        var insulinOnly: [GlucosePoint] = []
        var predicted: [GlucosePoint] = []
        insulinOnly.reserveCapacity(72)
        predicted.reserveCapacity(72)
        // Au moins 6 h, et toute la durée de la plus longue courbe réglée (jusqu'à 8 h 10).
        let horizon = max(360, (curves.longestMinutes / 5).rounded(.up) * 5)
        for minutes in stride(from: 5.0, through: horizon, by: 5) {
            let later = now.addingTimeInterval(minutes * 60)
            var drop = 0.0
            for p in recent {
                let elapsed = now.timeIntervalSince(p.date) / 60
                let curve = curves.curve(at: p.start)
                drop += p.units * (curve.cumulativeEffect(minutes: elapsed + minutes) - curve.cumulativeEffect(minutes: elapsed))
            }
            var rise = 0.0
            for c in recentCarbs {
                let elapsed = now.timeIntervalSince(c.date) / 60
                rise += c.grams * (absorbed(elapsed + minutes) - absorbed(elapsed))
            }
            let base = current - drop * isf
            insulinOnly.append(GlucosePoint(date: later, mgdl: base))
            predicted.append(GlucosePoint(date: later, mgdl: base + rise * isf / ratio))
        }
        let iob = recent.reduce(0.0) {
            $0 + $1.units * (1 - curves.curve(at: $1.start).cumulativeEffect(minutes: now.timeIntervalSince($1.date) / 60))
        }
        // Correction complète estimée : rien si la prévision passe sous le seuil, sinon de la glycémie finale à la
        // cible, au plus le bolus maximum (comme la correction de Loop transmise en direct).
        var correction = 0.0
        if let eventual = predicted.last?.mgdl, let minimum = predicted.map(\.mgdl).min(), isf.isFinite, isf > 0,
           !(minimum < therapy.suspendThreshold) {
            correction = max(0, (eventual - therapy.target) / isf)
            if therapy.maxBolus.isFinite { correction = min(correction, therapy.maxBolus) }
        }

        let since = max(previous ?? now.addingTimeInterval(-300), now.addingTimeInterval(-24 * 3600))
        let b0 = Sorted.firstIndex(bolusDates, after: since)
        let realBolus = boluses[b0..<Sorted.firstIndex(bolusDates, after: now)].reduce(0.0) { $0 + $1.units }

        // Repas connus à cette heure : ceux des 90 jours d'avant (un repas plus tard n'était pas encore saisi).
        let m0 = Sorted.firstIndex(mealDates, after: now.addingTimeInterval(-Self.mealHistoryDays * 86400),
                                   inclusive: true)
        let m1 = Sorted.firstIndex(mealDates, after: now)
        let lastAlcohol = alcohol.last { $0 <= now }

        var notes = [Self.note]
        if history.doseCoverageStart.map({ now < $0 }) ?? true { notes.append(Self.noLoopDosesNote) }
        return GhostInput(
            date: now, timeZone: history.timeZone, glucose: past, predicted: predicted, insulinOnBoard: iob,
            loopCorrectionUnits: correction,
            // Capteur, pompe et activité de l'époque inconnus : supposés normaux (la raison le dit).
            sensorReliable: true, pumpReachable: true, reservoir: 100, bolusInProgress: false, activityActive: false,
            lastAlcohol: lastAlcohol, meals: Array(meals[m0..<m1]), therapy: therapy, realBolusUnits: realBolus,
            predictedInsulinOnly: insulinOnly, notes: notes, vacations: history.vacations, insulinCurves: curves)
    }
}

/// État de la reconstitution, `ghost-reconstruction.json` dans le dossier du journal.
public struct ReconstructionState: Codable, Equatable, Sendable {
    public var format = 1
    /// Première décision en direct : la reconstitution couvre les `totalDays` jours d'avant.
    public var anchor: Date
    public var totalDays: Int
    /// Jours (tranches de 24 h depuis le début) déjà écrits.
    public var completedDays: Int
    /// Jours sans aucune glycémie (rien à écrire, rien à refaire).
    public var emptyDays: [Int]
    public var finished: Bool
    public var updatedAt: Date
    /// Durée de calcul cumulée (s), pour le journal de Loop.
    public var computeSeconds: Double

    public var start: Date { anchor.addingTimeInterval(-Double(totalDays) * 86400) }
    /// « Reconstitution : 6/14 jours ».
    public var progressText: String { "Reconstitution : \(completedDays)/\(totalDays) jours" }
}

public final class GhostReconstruction {
    public static let fileName = "ghost-reconstruction.json"
    public static let days = 14
    static let step: TimeInterval = 300
    static let stepsPerDay = 288

    let journal: GhostJournal
    let stateURL: URL
    /// Journal en mémoire du fantôme reconstitué : continuité d'un jour à l'autre dans la même session.
    private var memory: GhostJournal?
    /// Jour que `memory` est prêt à enchaîner.
    private var memoryNextDay: Int?

    public init(journal: GhostJournal) {
        self.journal = journal
        stateURL = journal.fileURL.deletingLastPathComponent().appendingPathComponent(Self.fileName)
    }

    /// État lu sans rien écrire (onglet Fantôme) ; `nil` si absent ou illisible.
    public static func readState(directory: URL) -> ReconstructionState? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(ReconstructionState.self, from: data)
    }

    public var state: ReconstructionState? { Self.readState(directory: stateURL.deletingLastPathComponent()) }

    private func write(_ state: ReconstructionState) -> Bool {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// À appeler après une boucle en direct. Crée l'état au premier appel (ancrage = première décision en direct),
    /// ou rouvre la reconstitution si le journal ne couvre plus les 14 jours (fichier de jour disparu).
    /// - Returns: `nil` tant qu'aucune décision en direct n'existe, ou si le journal est plus ancien que ce que
    ///   la reconstitution saurait compléter sans chevaucher le direct.
    public func prepare(now: Date, timeZone: TimeZone) -> ReconstructionState? {
        if var state = state {
            guard state.finished else { return state }
            if let missing = firstMissingDay(state, now: now, timeZone: timeZone) {
                state.completedDays = missing
                state.finished = false
                state.updatedAt = now
                memory = nil
                return write(state) ? state : nil
            }
            return state
        }
        guard let anchor = journal.firstLiveDecisionDate(now: now, timeZone: timeZone) else { return nil }
        // Des jours résumés pris en direct avant l'ancrage : le fantôme tourne depuis plus de 30 jours, rien à faire.
        let anchorDay = GhostInputStore.dayName(anchor, timeZone: timeZone)
        if journal.summaries.contains(where: { $0.day < anchorDay && ($0.reconstructedDecisions ?? 0) < $0.decisions }) {
            return nil
        }
        let state = ReconstructionState(anchor: anchor, totalDays: Self.days, completedDays: 0, emptyDays: [],
                                        finished: false, updatedAt: now, computeSeconds: 0)
        return write(state) ? state : nil
    }

    /// Premier jour écrit dont un fichier (une tranche de 24 h touche deux jours locaux) a disparu. Seulement les
    /// jours de moins de 29 jours : au-delà, ils deviennent des résumés, c'est normal.
    func firstMissingDay(_ state: ReconstructionState, now: Date, timeZone: TimeZone) -> Int? {
        let stored = journal.storedDays()
        for day in 0..<min(state.completedDays, state.totalDays) where !state.emptyDays.contains(day) {
            let first = date(day: day, step: 0, state: state)
            let last = date(day: day, step: Self.stepsPerDay - 1, state: state)
            guard now.timeIntervalSince(first) < 29 * 86400 else { continue }
            let names = [first, last].map { GhostInputStore.dayName($0, timeZone: timeZone) }
            if names.contains(where: { !stored.contains($0) }) { return day }
        }
        return nil
    }

    /// Heure du pas `step` du jour `day` : ancrage − k × 5 min.
    func date(day: Int, step: Int, state: ReconstructionState) -> Date {
        state.anchor.addingTimeInterval(-Double(stepsBefore(day: day, step: step, state: state)) * Self.step)
    }

    /// k : nombre de pas avant l'ancrage (le numéro d'ordre de la décision est −k).
    func stepsBefore(day: Int, step: Int, state: ReconstructionState) -> Int {
        state.totalDays * Self.stepsPerDay - (day * Self.stepsPerDay + step)
    }

    /// Reconstitue le jour suivant (288 pas) et l'écrit. L'appelant rend la main entre deux appels.
    /// - Parameters:
    ///   - settings: réglages de l'algorithme en vigueur à une heure donnée.
    ///   - now: heure réelle (état, archives).
    /// - Returns: l'état après ce jour (inchangé si l'écriture a raté : le jour sera refait).
    @discardableResult
    public func runNextDay(builder: ReconstructionInputBuilder, settings: (Date) -> AlgorithmSettings,
                           now: Date = Date()) -> ReconstructionState? {
        guard var state = state, !state.finished, state.completedDays < state.totalDays else { return state }
        let started = Date()
        let day = state.completedDays
        let timeZone = builder.history.timeZone
        let memory = continuation(day: day, state: state, timeZone: timeZone)
        var produced: [GhostDecision] = []
        produced.reserveCapacity(Self.stepsPerDay)
        for step in 0..<Self.stepsPerDay {
            let k = stepsBefore(day: day, step: step, state: state)
            let date = state.anchor.addingTimeInterval(-Double(k) * Self.step)
            // Même boucle précédente que le connecteur en direct : la dernière décision du fantôme.
            let previous = memory.decisions.last.map(\.date).flatMap { $0 < date ? $0 : nil }
            guard let input = builder.input(at: date, previous: previous) else { continue }
            var decision = GhostEngine.run(input, journal: memory, settings: settings(date), mode: .ghost)
            decision.sequence = -k
            produced.append(decision)
        }
        if produced.isEmpty {
            state.emptyDays.append(day)
        } else if !journal.addReconstructed(produced, timeZone: timeZone, now: now) {
            self.memory = nil
            return state
        }
        state.completedDays = day + 1
        state.finished = state.completedDays >= state.totalDays
        state.updatedAt = now
        state.computeSeconds += Date().timeIntervalSince(started)
        guard write(state) else {
            self.memory = nil
            return state
        }
        memoryNextDay = day + 1
        if state.finished { self.memory = nil }
        return state
    }

    /// Journal en mémoire prêt pour `day` : celui de la session, ou (reprise) les décisions reconstituées des
    /// 24 h d'avant relues dans les archives, démarquées : le fantôme reprend exactement où il en était.
    private func continuation(day: Int, state: ReconstructionState, timeZone: TimeZone) -> GhostJournal {
        if let memory, memoryNextDay == day { return memory }
        let fresh = GhostJournal.inMemory(keepingHours: 24)
        let start = date(day: day, step: 0, state: state)
        if day > 0 {
            let previous = journal.decisions(from: start.addingTimeInterval(-86400), to: start, timeZone: timeZone)
                .filter(\.reconstructed)
                .map { d -> GhostDecision in
                    var copy = d
                    copy.reconstructed = false
                    return copy
                }
            fresh.load(GhostJournal.FileContent(nextSequence: previous.count, decisions: previous))
        }
        memory = fresh
        memoryNextDay = day
        return fresh
    }
}

extension AlgorithmSettingsStore {
    /// Réglages en vigueur à une heure donnée : la dernière version adoptée avant elle, sinon ceux d'origine.
    /// Lu une fois (fichier), pour la reconstitution.
    public func settingsTimeline() -> (Date) -> AlgorithmSettings {
        let adopted = history.filter(\.accepted).sorted { $0.date < $1.date }
        return { date in adopted.last { $0.date <= date }?.settings ?? .default }
    }
}
