import Foundation

// Diagnostic du débrief (contrôle de qualité des données) : ce dont Claude a besoin pour comprendre la journée au
// lieu de deviner. Fonctions pures, calculées à partir du journal, des entrées des boucles (veille à lendemain) et des
// réglages ; une seule source pour le rapport de 22 h et l'export pour un chat. Rien n'est envoyé à la pompe et
// rien ici ne change une décision : les seuils lus sont ceux du moteur (verrous, détection), jamais recopiés.
// - Chaque repas saisi, repéré ou non, avec son statut et sa raison (pente, seuil, fenêtre, verrous, trous).
// - Légende des verrous V1 à V10 et, pour chaque boucle verrouillée, la valeur mesurée contre le seuil.
// - Montées de plus de 40 mg/dL en 60 min, trace de la détection boucle par boucle, montées sans repas saisi.
// - Trous de capteur et de boucles, heures habituelles des repas, règle du petit-déjeuner manuel.
// - Effet de chaque correction récente sur le rejeu (un paramètre sans effet est dit tel quel).
// - Contrôles en tête (OK, KO, NON MESURÉ, INFO) ; un KO demande à Claude de ne proposer aucune correction.

public struct DebriefDiagnostics: Encodable, Equatable, Sendable {
    /// Contrôle de qualité. KO : Claude doit le signaler en tête et répondre {"changes":[]} ; NON MESURÉ (donnée
    /// absente) et INFO ne bloquent pas.
    public struct Check: Encodable, Equatable, Sendable {
        public enum State: String, Encodable, Sendable {
            case ok = "OK", ko = "KO", unmeasured = "NON MESURÉ", info = "INFO"
        }
        public var name: String
        public var state: State
        public var detail: String
        public var ok: Bool { state == .ok }
    }

    public enum MealStatus: String, Encodable, Equatable, Sendable {
        case detected = "repéré"
        case missed = "manqué"
        case unanalysable = "non analysable"
    }

    /// Repas saisi par André (Gluciprote), qu'il ait été repéré ou non.
    public struct EnteredMeal: Encodable, Equatable, Sendable {
        public var moment: String
        public var time: String
        public var enteredCarbs: Double
        /// Estimation basse des glucides de l'habitude de ce moment (le fantôme n'a pas d'estimation haute).
        public var ghostLowEstimate: Double?
        /// Insuline réellement délivrée de 30 min avant à 60 min après la saisie, en U.
        public var realUnits: Double
        public var status: MealStatus
        public var reason: String
        /// Repéré : retard de la détection (min, négatif = en avance) et erreur de glucides (estimé − saisi).
        public var detectionDelayMinutes: Double?
        public var carbError: Double?
        /// Manqué : plus forte pente sur 15 min dans ± 60 min, son heure, le seuil appliqué à cette boucle.
        public var maxSlope15: Double?
        public var maxSlopeTime: String?
        public var threshold: Double?
        public var thresholdParameter: String?
        public var inUsualWindow: Bool?
        /// Heure habituelle du moment ce jour-là (décalage réglable appliqué).
        public var usualTime: String?
        public var locks: [String]
    }

    public struct FalseDetection: Encodable, Equatable, Sendable {
        public var time: String
        public var estimatedCarbs: Double
    }

    /// Verrou : ce qu'il bloque et quand il se déclenche (valeurs lues dans `SafetyLocks`).
    public struct LockInfo: Encodable, Equatable, Sendable {
        public var code: String
        public var name: String
        public var blocks: String
        public var trigger: String
    }

    /// Un verrou actif à une boucle : valeur mesurée contre le seuil.
    public struct LockedLoop: Encodable, Equatable, Sendable {
        public var time: String
        public var code: String
        public var measured: String
        public var threshold: String
        /// Valeur absente : entrée de la boucle non enregistrée, le verrou n'est pas documenté.
        public var documented: Bool
    }

    /// Plage continue d'un même verrou (boucles à moins de 15 min d'écart).
    public struct LockPeriod: Encodable, Equatable, Sendable {
        public var code: String
        public var from: String
        public var to: String
        public var loops: Int
        public var measured: String
    }

    /// Détection à une boucle : pente sur 15 min, seuil appliqué, fenêtre habituelle, résultat.
    public struct LoopTrace: Encodable, Equatable, Sendable {
        public var time: String
        public var glucose: Double?
        public var slope15: Double?
        public var threshold: Double
        public var inUsualWindow: Bool
        public var locks: [String]
        public var result: String
        /// Montée confirmée selon la règle du moteur (seuil, fenêtre, glycémie > 140 hors fenêtre).
        public var confirmed: Bool
        /// Boucle dans la fenêtre du petit-déjeuner manuel : raison de la règle.
        public var manualBreakfast: String?
        /// Faux si le moteur n'a pas évalué les repas (journal illisible ou non enregistré).
        public var evaluated: Bool
    }

    /// Montée de plus de 40 mg/dL en 60 min.
    public struct Rise: Encodable, Equatable, Sendable {
        public var from: String
        public var to: String
        public var fromGlucose: Double
        public var toGlucose: Double
        /// Repas saisi d'1 h avant le début de la montée jusqu'à son pic.
        public var enteredMeal: String?
        public var result: String
        public var loops: [LoopTrace]
    }

    public struct Gap: Encodable, Equatable, Sendable {
        /// « capteur » (aucune glycémie) ou « boucles » (aucune décision du fantôme).
        public var kind: String
        public var from: String
        public var to: String
        public var minutes: Double
    }

    public struct UsualTime: Encodable, Equatable, Sendable {
        public var moment: String
        public var dayKind: String
        /// Heure habituelle, décalage `usualStartOffset` appliqué.
        public var time: String
        public var offsetMinutes: Double
        public var window: String
        public var knownMeals: Int
        public var insufficientHistory: Bool
        public var lowCarbs: Double
        public var usualRise: Double
    }

    public struct ManualBreakfast: Encodable, Equatable, Sendable {
        public var applies: Bool
        public var reason: String?
        /// Vrai si la règle s'applique : ni pré-bolus, ni détection, ni dose pour le petit-déjeuner.
        public var disablesDetection: Bool
        public var manualMoments: [String]
        public var window: String?
    }

    public struct ReplayEffect: Encodable, Equatable, Sendable {
        public var date: String
        public var changes: String
        public var accepted: Bool
        public var changedLoops: Int?
        public var extraGhostUnits: Double?
        /// Vrai si le rejeu est insensible (mesuré, ou déduit d'un temps dans la cible identique).
        public var noEffect: Bool
        public var effect: String
    }

    public var checks: [Check]
    public var loops: Int
    public var expectedLoops: Int
    public var enteredMeals: [EnteredMeal]
    public var falseDetections: [FalseDetection]
    public var lockLegend: [LockInfo]
    public var lockPeriods: [LockPeriod]
    public var lockedLoops: [LockedLoop]
    public var rises: [Rise]
    public var gaps: [Gap]
    public var usualTimes: [UsualTime]
    public var manualBreakfast: ManualBreakfast
    public var replayEffects: [ReplayEffect]

    /// Un contrôle est KO : Claude doit répondre {"changes":[]}.
    public var blockingFailure: Bool { checks.contains { $0.state == .ko } }

    /// JSON de l'export : sans le détail boucle par boucle des verrous (les plages suffisent, le fichier reste
    /// lisible dans un chat).
    enum CodingKeys: String, CodingKey {
        case checks, loops, expectedLoops, enteredMeals, falseDetections, lockLegend, lockPeriods, rises, gaps,
             usualTimes, manualBreakfast, replayEffects
    }

    // MARK: - Valeurs

    static let riseDelta = 40.0               // mg/dL…
    static let riseMinutes = 60.0             // … en 60 min
    static let gapMinutes = 30.0              // trou signalé au-delà
    static let lockPeriodGap = 15.0           // min : deux boucles verrouillées plus espacées = deux plages
    static let realDoseBefore = 30.0          // min : insuline réelle comptée autour d'un repas saisi
    static let realDoseAfter = 60.0
    static let maxUndocumentedShare = 0.05    // boucles verrouillées sans valeur mesurée tolérées
    static let recentReplayHours = 26.0       // correction sans effet : bloque le débrief suivant seulement

    /// Légende des verrous, seuils lus dans `SafetyLocks`.
    static var legend: [LockInfo] {
        func n(_ v: Double) -> String { MealReview.number(v) }
        let all = "toute dose automatique (correction et repas) et l'ouverture d'un nouvel épisode de repas"
        return [
            LockInfo(code: "V1", name: "glycémie basse", blocks: all,
                     trigger: "dernière glycémie < \(n(SafetyLocks.lowGlucoseLimit)) mg/dL"),
            LockInfo(code: "V2", name: "prévision basse", blocks: all,
                     trigger: "minimum prévu sur 3 h (Loop ou Gluciprote) < \(n(SafetyLocks.lowPredictionLimit)) mg/dL"),
            LockInfo(code: "V3", name: "baisse rapide", blocks: all,
                     trigger: "pente sur 15 min < \(n(SafetyLocks.fallingLimit)) mg/dL/min"),
            LockInfo(code: "V4", name: "insuline active élevée", blocks: all,
                     trigger: "insuline active > \(n(SafetyLocks.highIOBLimit)) U (en mode fantôme : celle des seules doses du fantôme)"),
            LockInfo(code: "V5", name: "glycémie ancienne", blocks: all,
                     trigger: "dernière mesure il y a plus de \(n(SafetyLocks.staleMinutes)) min, ou aucune"),
            LockInfo(code: "V6", name: "capteur douteux", blocks: all,
                     trigger: "mesure non fiable (saisie, LO/HI, session), saut > \(n(SafetyLocks.sensorJump)) mg/dL entre deux mesures à 7 min au plus (15 dernières min) ou donnée non finie"),
            LockInfo(code: "V7", name: "pompe incertaine", blocks: all,
                     trigger: "pompe injoignable, bolus en cours, ou réservoir inconnu (aucune lecture de moins d'1 h) ou < "
                        + "\(n(SafetyLocks.reservoirLimit)) U ; pompe simulée (PDM) : Loop fixe joignable et réservoir 100 U"),
            LockInfo(code: "V8", name: "activité", blocks: all, trigger: "préréglage Activité en cours"),
            LockInfo(code: "V9", name: "nuit", blocks: all, trigger: "heure locale entre 0 h et 6 h"),
            LockInfo(code: "V10", name: "alcool", blocks: all,
                     trigger: "verre noté il y a moins de \(n(SafetyLocks.alcoholHours)) h"),
        ]
    }

    // MARK: - Calcul

    /// - Parameters:
    ///   - inputs: entrées des boucles enregistrées (la veille, le jour et le lendemain suffisent).
    ///   - history: corrections proposées ; celles des 7 jours du débrief sont reprises.
    ///   - now: heure du calcul ; nil = jour terminé (toutes les fenêtres de repas sont écoulées).
    public static func compute(day: Date, timeZone tz: TimeZone, journal: GhostJournal, inputs allInputs: [GhostInput],
                               settings: AlgorithmSettings, versions: [AlgorithmSettings],
                               history: [SettingsVersionRecord], now realNow: Date? = nil) -> DebriefDiagnostics {
        let cal = DebriefSchedule.calendar(tz)
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let match = GhostJournal.matchMinutes * 60
        // `now` : fenêtres des repas écoulées (un repas de 23 h 10 se juge après minuit) ; `dayNow` : comptes du jour.
        let now = realNow ?? .distantFuture
        let dayNow = min(now, end)
        let hm = timeFormatter(tz)
        func time(_ d: Date) -> String { hm.string(from: d) }

        let decisions = journal.decisions(from: start, to: end, timeZone: tz)
        // Fenêtres des repas (± 60 min) : boucles d'1 h avant à 1 h après le jour.
        let around = journal.decisions(from: start.addingTimeInterval(-match), to: end.addingTimeInterval(match),
                                       timeZone: tz)
        let comparison = journal.comparison(on: start, timeZone: tz)
        let inputs = allInputs.filter { $0.date >= start.addingTimeInterval(-3600) && $0.date < end.addingTimeInterval(match) }
            .sorted { $0.date < $1.date }
        var inputAt: [TimeInterval: GhostInput] = [:]
        for i in inputs { inputAt[i.date.timeIntervalSinceReferenceDate] = i }

        // Glycémies du jour (montées, trous) : toutes celles vues par les boucles, sinon une par décision.
        var byDate: [TimeInterval: GlucosePoint] = [:]
        for i in inputs { for p in i.glucose where p.mgdl.isFinite { byDate[p.date.timeIntervalSinceReferenceDate] = p } }
        if byDate.isEmpty {
            for d in around { if let g = d.glucose, g.isFinite { byDate[d.date.timeIntervalSinceReferenceDate] = GlucosePoint(date: d.date, mgdl: g) } }
        }
        let series = byDate.values.sorted { $0.date < $1.date }
        /// Glycémies vues par le moteur à cette boucle : celles de son entrée (une mesure rattrapée plus tard n'y
        /// est pas), sinon la série du jour.
        func seen(_ d: GhostDecision) -> [GlucosePoint] {
            guard let input = inputAt[d.date.timeIntervalSinceReferenceDate] else { return series.filter { $0.date <= d.date } }
            return input.glucose.filter { $0.mgdl.isFinite && $0.date <= d.date }.sorted { $0.date < $1.date }
        }

        // Réglages en vigueur à une boucle : version notée dans la décision (« v4-2.6 » → 6).
        let byVersion = Dictionary(versions.map { ($0.version, $0) }, uniquingKeysWith: { _, b in b })
        func settingsFor(_ d: GhostDecision?) -> AlgorithmSettings {
            guard let label = d?.algorithmVersion, let dot = label.lastIndex(of: "."),
                  let v = Int(label[label.index(after: dot)...]) else {
                return d == nil ? settings : (byVersion[AlgorithmSettings.default.version] ?? .default)
            }
            return byVersion[v] ?? settings
        }
        // Habitudes à une heure donnée : repas vus par la dernière entrée enregistrée avant cette heure.
        var habitsCache: [String: [MealHabit]] = [:]
        func habits(at date: Date, _ s: AlgorithmSettings, _ zone: TimeZone) -> [MealHabit] {
            guard let input = inputs.last(where: { $0.date <= date }) ?? inputs.first else { return [] }
            let key = "\(input.meals.count)-\(input.meals.map(\.date).max()?.timeIntervalSinceReferenceDate ?? 0)-"
                + "\(input.meals.reduce(0) { $0 + ($1.carbs.isFinite ? $1.carbs : 0) })-\(s.version)-\(zone.identifier)-"
                + "\(cal.component(.day, from: date))"
            if let cached = habitsCache[key] { return cached }
            let h = MealHabits.habits(meals: input.meals, glucose: input.glucose, now: date, timeZone: zone, settings: s)
            habitsCache[key] = h
            return h
        }
        func vacations(at date: Date) -> [VacationPeriod] {
            (inputs.last(where: { $0.date <= date }) ?? inputs.first)?.vacations ?? []
        }

        // Trace de la détection à une boucle : même règle et même ordre que `MealPlanner.step` pour un nouvel
        // épisode (verrou d'abord, puis petit-déjeuner manuel, puis pente), dans le fuseau de la boucle.
        func trace(_ d: GhostDecision) -> LoopTrace {
            let date = d.date
            let s = settingsFor(d)
            let zone = inputAt[date.timeIntervalSinceReferenceDate]?.timeZone ?? tz
            let points = seen(d)
            let slope = SafetyLocks.glucoseSlope(points, over: 15, at: date)
            let kind = DayKind.of(date, timeZone: zone)
            let manual = MealPlanner.manualBreakfastReason(date, timeZone: zone, vacations: vacations(at: date))
            let known = habits(at: date, s, zone)
            let todays = known.filter { $0.dayKind == kind }.compactMap { h -> (MealHabit, Date)? in
                MealPlanner.startDate(h, on: date, timeZone: zone).map { (h, $0) }
            }
            let manualWindow = manual != nil && todays.contains { h, start in
                h.moment == .breakfast && date >= start.addingTimeInterval(-max(s.preBolusLead, MealPlanner.windowBefore) * 60)
                    && date <= start.addingTimeInterval(MealPlanner.windowAfter * 60)
            }
            let inWindow = todays.contains { h, start in
                !(manual != nil && h.moment == .breakfast) && MealPlanner.isInWindow(date, start: start)
            }
            let threshold = inWindow ? s.riseSlopeInWindow : s.riseSlope
            let glucose = d.glucose ?? points.last?.mgdl
            let confirmed = slope.map { $0 >= threshold && (inWindow || (glucose ?? 0) > MealPlanner.detectionGlucose) } ?? false
            let evaluated = !(d.reason.contains("journal illisible") || d.reason.contains("journal non enregistré"))
            let locks = d.locks.map(\.rawValue)
            let unknownWindow = known.isEmpty ? " (fenêtre habituelle inconnue : entrées des boucles absentes)" : ""
            let slopeText: String
            if let slope {
                slopeText = slope < threshold ? "pente sous le seuil" + unknownWindow
                    : !confirmed ? "pente au-dessus du seuil mais glycémie ≤ \(MealReview.number(MealPlanner.detectionGlucose)) hors fenêtre habituelle" + unknownWindow
                    : "montée confirmée"
            } else {
                slopeText = "pente incalculable (pas assez de mesures sur 15 min)"
            }
            let result: String
            if d.detectedMeal != nil {
                result = d.alert == .unusualTime ? "montée hors des heures habituelles : alerte, aucune dose"
                    : "épisode ouvert : repas repéré"
            } else if d.episode != nil {
                result = "épisode de repas déjà en cours"
            } else if !evaluated {
                result = "détection non évaluée : journal illisible ou non enregistré (aucune dose de repas pendant 6 h)"
            } else if !d.locks.isEmpty {
                result = (confirmed ? "montée confirmée, mais verrou" : "\(slopeText) ; verrou")
                    + " \(locks.joined(separator: ", ")) : aucun épisode ne s'ouvre sous verrou"
                    + (manualWindow ? " ; petit-déjeuner manuel de toute façon" : "")
            } else if manualWindow {
                result = "petit-déjeuner manuel (\(manual ?? "")) : détection désactivée"
            } else if confirmed {
                result = "montée confirmée sans épisode (estimation du bolus indisponible, ou écart entre cette trace et le moteur)"
            } else {
                result = slopeText
            }
            return LoopTrace(time: time(date), glucose: glucose.flatMap(DebriefExport.r), slope15: slope.flatMap(DebriefExport.r),
                             threshold: threshold, inUsualWindow: inWindow, locks: locks, result: result,
                             confirmed: confirmed, manualBreakfast: manualWindow ? manual : nil, evaluated: evaluated)
        }
        var traceCache: [Int: LoopTrace] = [:]
        func traces(from: Date, to: Date) -> [(GhostDecision, LoopTrace)] {
            around.indices.filter { around[$0].date >= from && around[$0].date <= to }.map { i in
                if let t = traceCache[i] { return (around[i], t) }
                let t = trace(around[i])
                traceCache[i] = t
                return (around[i], t)
            }
        }

        // Trous : capteur (glycémies) et boucles (décisions), plus de 30 min, jusqu'à l'heure du calcul.
        var gaps: [Gap] = []
        func addGaps(_ kind: String, _ dates: [Date]) {
            let points = [start] + dates.filter { $0 >= start && $0 < dayNow } + [dayNow]
            for (a, b) in zip(points, points.dropFirst()) where b.timeIntervalSince(a) > gapMinutes * 60 {
                gaps.append(Gap(kind: kind, from: time(a), to: b >= end ? "24:00" : time(b),
                                minutes: (b.timeIntervalSince(a) / 60).rounded()))
            }
        }
        addGaps("capteur", series.map(\.date))
        addGaps("boucles", decisions.map(\.date))
        let sensorGaps = gaps.filter { $0.kind == "capteur" }
        /// Boucles absentes pendant une période : cette partie n'a pas été vue par le fantôme.
        func loopGaps(_ from: Date, _ to: Date) -> String {
            let dates = around.map(\.date)
            let bounded = [from] + dates.filter { $0 > from && $0 < to } + [min(to, now)]
            let missing = zip(bounded, bounded.dropFirst()).filter { $0.1.timeIntervalSince($0.0) > gapMinutes * 60 }
            guard !missing.isEmpty else { return "" }
            return " ; aucune boucle " + missing.map { a, b in
                "de \(time(dates.last { $0 <= a } ?? a)) à \(time(dates.first { $0 >= b } ?? b))"
            }.joined(separator: ", ") + " : cette partie n'a pas été vue par le fantôme"
        }
        /// Trou de capteur pendant une fenêtre ; bornes réelles (dernière mesure avant, première après), jamais
        /// au-delà de l'heure du calcul (une mesure en retard n'est pas un trou).
        func sensorGap(covering from: Date, _ to: Date) -> Gap? {
            let lo = from.addingTimeInterval(-gapMinutes * 60), hi = min(to.addingTimeInterval(gapMinutes * 60), now)
            let dates = series.map(\.date)
            let bounded = [dates.last { $0 < lo } ?? lo] + dates.filter { $0 >= lo && $0 <= hi } + [hi]
            for (a, b) in zip(bounded, bounded.dropFirst()) where b.timeIntervalSince(a) > gapMinutes * 60 && b > from && a < to {
                let after = dates.first { $0 >= b } ?? b
                return Gap(kind: "capteur", from: time(a), to: time(after), minutes: (after.timeIntervalSince(a) / 60).rounded())
            }
            return nil
        }

        // Repas saisis : un par repas de la comparaison du jour (source des compteurs saisis / repérés / manqués).
        let enteredMeals = comparison.detections.map { row -> EnteredMeal in
            let meal = row.entered
            let s = settingsFor(around.last { $0.date <= meal.date } ?? around.first)
            let zone = inputs.last { $0.date <= meal.date }?.timeZone ?? tz
            let kind = DayKind.of(meal.date, timeZone: zone)
            let habit = habits(at: meal.date, s, zone).first { $0.moment == meal.moment && $0.dayKind == kind }
            let usual = habit.flatMap { MealPlanner.startDate($0, on: meal.date, timeZone: zone) }
            let real = around.filter {
                $0.date >= meal.date.addingTimeInterval(-realDoseBefore * 60) && $0.date <= meal.date.addingTimeInterval(realDoseAfter * 60)
            }.map(\.realBolusUnits).filter(\.isFinite).reduce(0, +)
            var m = EnteredMeal(moment: meal.moment.rawValue, time: time(meal.date), enteredCarbs: DebriefExport.r(meal.carbs) ?? 0,
                                ghostLowEstimate: habit.flatMap { DebriefExport.r($0.estimatedCarbs) },
                                realUnits: DebriefExport.r(real) ?? 0, status: .missed, reason: "",
                                detectionDelayMinutes: nil, carbError: nil, maxSlope15: nil, maxSlopeTime: nil,
                                threshold: nil, thresholdParameter: nil, inUsualWindow: nil,
                                usualTime: usual.map(time), locks: [])
            if let delay = row.delayMinutes {
                m.status = .detected
                m.detectionDelayMinutes = DebriefExport.r(delay)
                m.carbError = row.carbError.flatMap(DebriefExport.r)
                m.reason = "repéré \(MealReview.number(abs(delay))) min " + (delay >= 0 ? "après" : "avant") + " la saisie"
                    + (row.carbError.map { " ; glucides estimés − saisis : \(MealReview.number($0)) g" } ?? "")
                return m
            }
            let windowStart = meal.date.addingTimeInterval(-match), windowEnd = meal.date.addingTimeInterval(match)
            let window = traces(from: windowStart, to: windowEnd)
            m.locks = Array(Set(window.flatMap { $0.0.locks.map(\.rawValue) })).sorted { lockOrder($0) < lockOrder($1) }
            if now < windowEnd {
                m.status = .unanalysable
                m.reason = "fenêtre d'analyse pas encore écoulée (jusqu'à \(time(windowEnd)))"
                return m
            }
            guard !window.isEmpty else {
                m.status = .unanalysable
                m.reason = "aucune boucle enregistrée de \(time(windowStart)) à \(time(windowEnd))"
                return m
            }
            let best = window.filter { $0.1.slope15 != nil }.max { ($0.1.slope15 ?? 0) < ($1.1.slope15 ?? 0) }
            if let best {
                m.maxSlope15 = best.1.slope15
                m.maxSlopeTime = best.1.time
                m.threshold = best.1.threshold
                m.thresholdParameter = best.1.inUsualWindow ? "riseSlopeInWindow" : "riseSlope"
                m.inUsualWindow = best.1.inUsualWindow
            }
            if let gap = sensorGap(covering: meal.date.addingTimeInterval(-15 * 60), windowEnd) {
                m.status = .unanalysable
                m.reason = "trou de capteur de \(gap.from) à \(gap.to) (\(MealReview.number(gap.minutes)) min) pendant la fenêtre du repas"
                return m
            }
            if window.allSatisfy({ !$0.1.evaluated }) {
                m.status = .unanalysable
                m.reason = window[0].1.result
                return m
            }
            m.reason = explain(window.map(\.1), best: best?.1) + loopGaps(windowStart, windowEnd)
            if best == nil { m.status = .unanalysable }
            return m
        }

        // Fausses détections : celles que l'appariement du journal n'a rattachées à aucun repas saisi.
        let falseDetections = comparison.falseDetectionMeals
            .map { FalseDetection(time: time($0.start), estimatedCarbs: DebriefExport.r($0.estimatedCarbs) ?? 0) }

        // Verrous : valeur mesurée à chaque boucle verrouillée.
        var lockedLoops: [LockedLoop] = []
        var lockValues: [String: [(Date, Double?, String)]] = [:]
        for d in decisions where !d.locks.isEmpty {
            let input = inputAt[d.date.timeIntervalSinceReferenceDate]
            for lock in d.locks {
                let m = measure(lock, decision: d, input: input, series: series)
                lockedLoops.append(LockedLoop(time: time(d.date), code: lock.rawValue, measured: m.text,
                                              threshold: m.threshold, documented: m.documented))
                lockValues[lock.rawValue, default: []].append((d.date, m.value, m.text))
            }
        }
        var lockPeriods: [LockPeriod] = []
        for code in lockValues.keys.sorted(by: { lockOrder($0) < lockOrder($1) }) {
            var run: [(Date, Double?, String)] = []
            func flush() {
                guard let first = run.first, let last = run.last else { return }
                let values = run.compactMap(\.1)
                let measured: String
                if !values.isEmpty, let lo = values.min(), let hi = values.max() {
                    measured = lo == hi ? MealReview.number(lo) : "de \(MealReview.number(lo)) à \(MealReview.number(hi))"
                } else {
                    var seen: [String] = []
                    for (_, _, text) in run where !seen.contains(text) { seen.append(text) }
                    measured = seen.prefix(3).joined(separator: " | ") + (seen.count > 3 ? " | …" : "")
                }
                lockPeriods.append(LockPeriod(code: code, from: time(first.0), to: time(last.0), loops: run.count,
                                              measured: measured))
                run = []
            }
            for entry in lockValues[code] ?? [] {
                if let last = run.last, entry.0.timeIntervalSince(last.0) > lockPeriodGap * 60 { flush() }
                run.append(entry)
            }
            flush()
        }

        // Montées de plus de 40 mg/dL en 60 min (glycémies du jour), fusionnées. Fenêtre glissante : `upper`
        // n'avance jamais en arrière.
        let day = series.filter { $0.date >= start && $0.date < end }
        var spans: [(Int, Int)] = []
        var upper = 0
        for i in day.indices {
            let limit = day[i].date.addingTimeInterval(riseMinutes * 60)
            upper = max(upper, i)
            while upper + 1 < day.count && day[upper + 1].date <= limit { upper += 1 }
            guard upper > i else { continue }
            var j = i + 1
            for k in (i + 1)...upper where day[k].mgdl > day[j].mgdl { j = k }
            guard day[j].mgdl - day[i].mgdl > riseDelta else { continue }
            if let last = spans.last, i <= last.1 { spans[spans.count - 1].1 = max(last.1, j) } else { spans.append((i, j)) }
        }
        let rises = spans.map { span -> Rise in
            let segment = Array(day[span.0...span.1])
            let peak = segment.max { $0.mgdl < $1.mgdl } ?? segment[segment.count - 1]
            let low = segment.filter { $0.date <= peak.date }.min { $0.mgdl < $1.mgdl } ?? segment[0]
            let loops = traces(from: low.date.addingTimeInterval(-15 * 60), to: peak.date)
            let meal = comparison.detections.map(\.entered).first {
                $0.date >= low.date.addingTimeInterval(-match) && $0.date <= peak.date
            }
            let best = loops.filter { $0.1.slope15 != nil }.max { ($0.1.slope15 ?? 0) < ($1.1.slope15 ?? 0) }
            var result = loops.first { $0.0.detectedMeal != nil }.map { "repérée à \($0.1.time)" }
                ?? (loops.isEmpty ? "aucune boucle enregistrée pendant la montée" : explain(loops.map(\.1), best: best?.1))
            result += loopGaps(low.date, peak.date)
            if meal == nil { result += " ; aucun repas saisi : demander à la personne si elle a mangé (repas non saisi ?)" }
            return Rise(from: time(low.date), to: time(peak.date), fromGlucose: DebriefExport.r(low.mgdl) ?? 0,
                        toGlucose: DebriefExport.r(peak.mgdl) ?? 0,
                        enteredMeal: meal.map { "\($0.moment.rawValue) \(time($0.date)) (\(MealReview.number($0.carbs)) g)" },
                        result: result, loops: loops.map(\.1))
        }

        // Heures habituelles (réglages en vigueur, décalage appliqué) et petit-déjeuner manuel.
        let reference = min(dayNow, end.addingTimeInterval(-1))
        let current = habits(at: reference, settings, tz)
        let usualTimes = current.compactMap { h -> UsualTime? in
            guard let startDate = MealPlanner.startDate(h, on: reference, timeZone: tz) else { return nil }
            return UsualTime(moment: h.moment.rawValue, dayKind: h.dayKind.rawValue, time: time(startDate),
                             offsetMinutes: settings.value(of: AlgorithmSettings.offsetPrefix + h.moment.rawValue) ?? 0,
                             window: "\(time(startDate.addingTimeInterval(-MealPlanner.windowBefore * 60)))–"
                                + time(startDate.addingTimeInterval(MealPlanner.windowAfter * 60)),
                             knownMeals: h.knownMeals, insufficientHistory: h.insufficientHistory,
                             lowCarbs: DebriefExport.r(h.estimatedCarbs) ?? 0, usualRise: DebriefExport.r(h.usualRise) ?? 0)
        }
        let noon = start.addingTimeInterval(12 * 3600)
        let manualReason = MealPlanner.manualBreakfastReason(noon, timeZone: tz, vacations: vacations(at: noon))
        let breakfast = current.first { $0.moment == .breakfast && $0.dayKind == DayKind.of(noon, timeZone: tz) }
            .flatMap { MealPlanner.startDate($0, on: noon, timeZone: tz) }
        let manualBreakfast = ManualBreakfast(
            applies: manualReason != nil, reason: manualReason, disablesDetection: manualReason != nil,
            manualMoments: manualReason != nil ? ["breakfast"] : [],
            window: manualReason == nil ? nil : breakfast.map {
                "\(time($0.addingTimeInterval(-max(settings.preBolusLead, MealPlanner.windowBefore) * 60)))–"
                    + time($0.addingTimeInterval(MealPlanner.windowAfter * 60))
            })

        // Effet des corrections des 7 jours du débrief sur le rejeu.
        let weekStart = cal.date(byAdding: .day, value: -(DailyDebrief.weekDays - 1), to: start) ?? start
        let full = DateFormatter()
        full.locale = Locale(identifier: "en_US_POSIX")
        full.calendar = Calendar(identifier: .gregorian)
        full.timeZone = tz
        full.dateFormat = "yyyy-MM-dd HH:mm"
        let week = history.filter { $0.date >= weekStart && $0.date < end && $0.origin == .claude && !$0.changes.isEmpty }
            .sorted { $0.date < $1.date }
        func changesText(_ h: SettingsVersionRecord) -> String {
            h.changes.map { "\($0.parameter) \(DailyDebrief.exact($0.from)) → \(DailyDebrief.exact($0.to))" }
                .joined(separator: ", ")
        }
        let replayEffects = week.map { h -> ReplayEffect in
            let (noEffect, effect) = replayEffect(h)
            return ReplayEffect(date: full.string(from: h.date), changes: changesText(h), accepted: h.accepted,
                                changedLoops: h.changedLoops, extraGhostUnits: h.extraGhostUnits.flatMap(DebriefExport.r),
                                noEffect: noEffect, effect: effect)
        }

        // Contrôles. Un KO bloque (Claude le signale et répond {"changes":[]}) ; NON MESURÉ et INFO informent.
        var checks: [Check] = []
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n > 1 ? "s" : "")" }

        // 1. Repas : ceux du fichier de Gluciprote (vus par la dernière boucle) contre ceux exportés.
        let exported = comparison.detections.map(\.entered)
        let statuses = [MealStatus.detected, .missed, .unanalysable].compactMap { s -> String? in
            let c = enteredMeals.filter { $0.status == s }.count
            return c == 0 ? nil : "\(c) \(s.rawValue)\(c > 1 ? "s" : "")"
        }.joined(separator: ", ")
        let exportedText = plural(exported.count, "exporté") + " avec statut et raison" + (statuses.isEmpty ? "" : " (\(statuses))")
        if let last = inputs.last {
            func same(_ a: MealRecord, _ b: MealRecord) -> Bool {
                if let x = a.id, let y = b.id { return x == y }
                return abs(a.date.timeIntervalSince(b.date)) < 60 && a.moment == b.moment
            }
            let source = last.meals.filter { $0.date >= start && $0.date < end && $0.carbs.isFinite && $0.carbs > 0 }
            let missing = source.filter { m in !exported.contains { same($0, m) } }
            let extra = exported.filter { m in !source.contains { same($0, m) } }
            var detail = "\(plural(source.count, "saisi")) dans Gluciprote, " + exportedText
            if !missing.isEmpty { detail += " ; absents de l'export : " + missing.map { "\($0.moment.rawValue) \(time($0.date))" }.joined(separator: ", ") }
            if !extra.isEmpty { detail += " ; exportés mais absents de Gluciprote (supprimés ?) : " + extra.map { "\($0.moment.rawValue) \(time($0.date))" }.joined(separator: ", ") }
            checks.append(Check(name: "Repas saisis = repas exportés", state: missing.isEmpty && extra.isEmpty ? .ok : .ko,
                                detail: detail))
        } else {
            checks.append(Check(name: "Repas saisis = repas exportés", state: exported.isEmpty ? .unmeasured : .ok,
                                detail: "\(plural(comparison.mealsEntered, "saisi")) d'après le journal, " + exportedText
                                    + " ; entrées des boucles absentes : pas de recoupement avec Gluciprote"))
        }

        // 2. Verrous : chaque boucle verrouillée porte la valeur mesurée. Une entrée absente (donnée non finie,
        // ligne coupée) au-delà de 5 % des boucles verrouillées : KO.
        let lockedTimes = Set(lockedLoops.map(\.time))
        let undocumentedTimes = Set(lockedLoops.filter { !$0.documented }.map(\.time))
        let lockCodes = Set(decisions.flatMap { $0.locks.map(\.rawValue) })
        let share = lockedTimes.isEmpty ? 0 : Double(undocumentedTimes.count) / Double(lockedTimes.count)
        let perCode = lockCodes.sorted { lockOrder($0) < lockOrder($1) }
            .map { c in "\(c) : \(lockedLoops.filter { $0.code == c }.count)" }.joined(separator: ", ")
        checks.append(Check(
            name: "Verrous tous documentés",
            state: lockCodes.isSubset(of: Set(legend.map(\.code))) && share <= maxUndocumentedShare ? .ok : .ko,
            detail: lockCodes.isEmpty ? "aucun verrou actif ce jour-là"
                : "légende complète ; \(plural(lockedTimes.count, "boucle")) verrouillée\(lockedTimes.count > 1 ? "s" : "") (\(perCode))"
                    + (undocumentedTimes.isEmpty ? ", valeur mesurée contre le seuil pour chacune"
                        : " ; \(plural(undocumentedTimes.count, "boucle")) sans valeur mesurée (entrée non enregistrée) : "
                            + undocumentedTimes.sorted().prefix(5).joined(separator: ", ")
                            + (undocumentedTimes.count > 5 ? ", …" : ""))))

        // 3. Trous de capteur : listés (un repas touché est « non analysable »).
        checks.append(Check(
            name: "Trous de capteur listés", state: series.isEmpty ? .unmeasured : .ok,
            detail: series.isEmpty ? "aucune glycémie"
                : sensorGaps.isEmpty ? "aucun trou de plus de \(MealReview.number(gapMinutes)) min"
                : sensorGaps.map { "\($0.from) → \($0.to) (\(MealReview.number($0.minutes)) min)" }.joined(separator: ", ")))

        // 4. Rejeu : la dernière correction décide. Mesurée sans effet et de moins de 26 h → KO (le rejeu ne peut
        // pas juger ce paramètre aujourd'hui) ; plus ancienne → INFO, pour ne pas bloquer des jours entiers ;
        // non mesurée → NON MESURÉ. Les autres corrections des 7 jours sont rappelées.
        let unmeasured = week.filter { $0.changedLoops == nil }
        let noEffect = week.filter { $0.changedLoops == 0 }
        let replayState: Check.State
        var replayDetail: String
        if let last = week.last {
            let lastText = "dernière correction (\(changesText(last)), \(full.string(from: last.date)))"
            switch last.changedLoops {
            case 0? where last.date >= dayNow.addingTimeInterval(-recentReplayHours * 3600):
                replayState = .ko
                replayDetail = lastText + " : aucune dose du fantôme ne change au rejeu ; le rejeu ne peut pas juger ce "
                    + "paramètre, ne pas le re-proposer pour le même motif"
            case 0?:
                replayState = .info
                replayDetail = lastText + " : sans effet au rejeu (il y a plus de \(MealReview.number(recentReplayHours)) h)"
            case let changed?:
                replayState = .ok
                replayDetail = lastText + " : \(plural(changed, "boucle")) modifiée\(changed > 1 ? "s" : "") au rejeu"
            case nil:
                replayState = .unmeasured
                replayDetail = lastText + " : effet non mesuré (enregistrée avant cette mesure) ; un temps dans la cible "
                    + "identique avant/après ne prouve pas l'absence d'effet"
            }
            let earlierNoEffect = noEffect.filter { $0.date != last.date }
            let earlierUnmeasured = unmeasured.filter { $0.date != last.date }
            if !earlierNoEffect.isEmpty {
                replayDetail += " ; avant, sans effet : " + earlierNoEffect.map { "\(changesText($0)) (\(full.string(from: $0.date)))" }
                    .joined(separator: " ; ")
            }
            if !earlierUnmeasured.isEmpty {
                replayDetail += " ; avant, effet non mesuré : \(plural(earlierUnmeasured.count, "correction"))"
            }
        } else {
            replayState = .ok
            replayDetail = "aucune correction proposée sur 7 jours"
        }
        checks.append(Check(name: "Rejeu sensible aux paramètres proposés", state: replayState, detail: replayDetail))

        // Information : boucles enregistrées contre attendues.
        let expected = Int((max(0, dayNow.timeIntervalSince(start)) / 300).rounded(.down))
        let loopGapsOfDay = gaps.filter { $0.kind == "boucles" }
        checks.append(Check(
            name: "Boucles enregistrées", state: .info,
            detail: "\(plural(decisions.count, "boucle")) sur environ \(expected) attendue\(expected > 1 ? "s" : "") (une toutes les 5 min)"
                + (loopGapsOfDay.isEmpty ? "" : " ; sans boucle : " + loopGapsOfDay.map { "\($0.from) → \($0.to)" }.joined(separator: ", "))))

        return DebriefDiagnostics(
            checks: checks, loops: decisions.count, expectedLoops: expected, enteredMeals: enteredMeals,
            falseDetections: falseDetections, lockLegend: legend, lockPeriods: lockPeriods, lockedLoops: lockedLoops,
            rises: rises, gaps: gaps, usualTimes: usualTimes, manualBreakfast: manualBreakfast,
            replayEffects: replayEffects)
    }

    /// Effet d'une correction sur le rejeu. « Aucun effet » seulement s'il est mesuré : deux temps dans la cible
    /// identiques ne le prouvent pas (une dose peut changer sans faire franchir 70 ou 180).
    public static func replayEffect(_ h: SettingsVersionRecord) -> (noEffect: Bool, text: String) {
        if let changed = h.changedLoops {
            guard changed > 0 else {
                return (true, "AUCUN EFFET : aucune dose du fantôme ne change au rejeu, le temps dans la cible est "
                        + "identique par construction")
            }
            return (false, "\(changed) boucle\(changed > 1 ? "s" : "") modifiée\(changed > 1 ? "s" : "") au rejeu"
                    + (h.extraGhostUnits.map { ", insuline du fantôme \($0 >= 0 ? "+" : "")\(MealReview.number($0)) U" } ?? ""))
        }
        guard h.currentTimeInRange != nil || h.candidateTimeInRange != nil else {
            return (false, "pas de rejeu (refusée avant, ou retour arrière) : effet non évalué")
        }
        return (false, "effet non mesuré (correction enregistrée avant cette mesure)"
                + (h.currentTimeInRange == h.candidateTimeInRange
                   ? " ; temps dans la cible identique avant/après, ce qui ne prouve pas l'absence d'effet" : ""))
    }

    /// Raison d'une détection qui n'a rien ouvert, d'après les boucles d'une fenêtre.
    static func explain(_ traces: [LoopTrace], best: LoopTrace?) -> String {
        if let blocked = traces.first(where: { $0.confirmed && !$0.locks.isEmpty && $0.manualBreakfast == nil }) {
            return "montée confirmée à \(blocked.time) (pente \(slope(blocked.slope15)) ≥ seuil "
                + "\(slope(blocked.threshold)) mg/dL/min), mais verrou \(blocked.locks.joined(separator: ", ")) "
                + "actif : aucun épisode de repas ne s'ouvre sous verrou"
        }
        if let ongoing = traces.first(where: { $0.result == "épisode de repas déjà en cours" }) {
            return "épisode de repas déjà en cours à \(ongoing.time) (repas précédent)"
        }
        guard let best, let value = best.slope15 else {
            return "pente incalculable (pas assez de mesures sur 15 min) : rien ne pouvait être repéré"
        }
        let locks = best.locks.isEmpty ? "" : " ; verrous actifs à cette boucle : \(best.locks.joined(separator: ", "))"
        if let manual = best.manualBreakfast {
            return "détection désactivée : petit-déjeuner manuel (\(manual)) ; pente max \(slope(value)) mg/dL/min à "
                + best.time + locks
        }
        if !best.evaluated { return best.result }
        let window = best.inUsualWindow ? "dans la fenêtre habituelle (riseSlopeInWindow)" : "hors fenêtre habituelle (riseSlope)"
        if value < best.threshold {
            return "pente max \(slope(value)) mg/dL/min à \(best.time), sous le seuil \(slope(best.threshold)) " + window + locks
        }
        return "pente max \(slope(value)) mg/dL/min à \(best.time) " + window + " : " + best.result
    }

    /// Valeur mesurée (nombre si possible, texte), seuil d'un verrou à une boucle, et si la valeur est connue.
    static func measure(_ lock: SafetyLock, decision d: GhostDecision, input: GhostInput?,
                        series: [GlucosePoint]) -> (value: Double?, text: String, threshold: String, documented: Bool) {
        func n(_ v: Double) -> String { MealReview.number(v) }
        let missing = "valeur non enregistrée (entrée de la boucle absente)"
        let now = d.date
        let past = (input?.glucose ?? series).filter { $0.date <= now && $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        switch lock {
        case .lowGlucose:
            let threshold = "< \(n(SafetyLocks.lowGlucoseLimit)) mg/dL"
            guard let g = (input == nil ? nil : past.last?.mgdl) ?? d.glucose else { return (nil, missing, threshold, false) }
            return (g, "glycémie \(n(g)) mg/dL", threshold, true)
        case .lowPrediction:
            let threshold = "< \(n(SafetyLocks.lowPredictionLimit)) mg/dL sur 3 h"
            guard let input else { return (nil, missing, threshold, false) }
            let horizon = now.addingTimeInterval(3 * 3600)
            let loop = input.predicted.filter { $0.date > now && $0.date <= horizon }.map(\.mgdl).min()
            let custom = input.customPredicted.flatMap { ForecastGuard.minimum($0, now: now, hours: 3) }
            let minimum = ([loop, custom].compactMap { $0 }).min()
            return (minimum, "minimum prévu " + (minimum.map { n($0) } ?? "?") + " mg/dL (Loop " + (loop.map { n($0) } ?? "—")
                    + ", Gluciprote " + (custom.map { n($0) } ?? "—") + ")", threshold, true)
        case .falling:
            let threshold = "< \(n(SafetyLocks.fallingLimit)) mg/dL/min sur 15 min"
            guard input != nil, let slope = SafetyLocks.glucoseSlope(past, over: 15, at: now) else {
                return (nil, missing, threshold, false)
            }
            return (slope, "pente \(n(slope)) mg/dL/min", threshold, true)
        case .highIOB:
            let iob = d.insulinOnBoard
            return (iob.isFinite ? iob : nil, iob.isFinite ? "insuline active \(n(iob)) U" : "insuline active inconnue",
                    "> \(n(SafetyLocks.highIOBLimit)) U", true)
        case .staleGlucose:
            let threshold = "> \(n(SafetyLocks.staleMinutes)) min"
            guard input != nil else { return (nil, missing, threshold, false) }
            guard let last = past.last else { return (nil, "aucune mesure", threshold, true) }
            let age = now.timeIntervalSince(last.date) / 60
            return (age, "dernière mesure il y a \(n(age)) min", threshold, true)
        case .unreliableSensor:
            let threshold = "mesure non fiable, saut > \(n(SafetyLocks.sensorJump)) mg/dL en 7 min au plus ou donnée non finie"
            guard let input else {
                return (nil, "valeur non enregistrée (entrée absente ; une donnée non finie empêche son enregistrement)",
                        threshold, false)
            }
            var causes: [String] = []
            if !input.sensorReliable { causes.append("mesure non fiable (saisie, LO/HI ou session)") }
            if SafetyLocks.hasJump(past, at: now) { causes.append("saut de plus de \(n(SafetyLocks.sensorJump)) mg/dL") }
            if SafetyLocks.hasNonFiniteData(input) { causes.append("donnée non finie") }
            return (nil, causes.isEmpty ? "cause non retrouvée" : causes.joined(separator: ", "), threshold, true)
        case .pumpUncertain:
            let threshold = "injoignable, bolus en cours, ou réservoir inconnu ou < \(n(SafetyLocks.reservoirLimit)) U"
            guard let input else { return (nil, missing, threshold, false) }
            let simulated = (input.notes ?? []).contains { $0.contains("pompe simulée") }
            var parts: [String] = []
            if !input.pumpReachable { parts.append("pompe injoignable") }
            if input.bolusInProgress { parts.append("bolus en cours") }
            if let r = input.reservoir, r.isFinite { if r < SafetyLocks.reservoirLimit { parts.append("réservoir \(n(r)) U") } }
            else { parts.append("réservoir inconnu (aucune lecture de moins d'1 h)") }
            parts.append(simulated ? "pompe simulée" : "pompe non simulée : vraie pompe déclarée dans Loop")
            return (nil, parts.joined(separator: ", "), threshold, true)
        case .activity:
            return (nil, input == nil ? missing : "préréglage Activité en cours", "préréglage Activité actif", input != nil)
        case .night:
            return (nil, "heure locale dans la nuit", "de 0 h à 6 h", true)
        case .alcohol:
            let threshold = "< \(n(SafetyLocks.alcoholHours)) h"
            guard let input else { return (nil, missing, threshold, false) }
            guard let drink = input.lastAlcohol else { return (nil, "aucun verre noté", threshold, true) }
            let hours = now.timeIntervalSince(drink) / 3600
            guard hours >= 0 else { return (nil, "verre noté à une heure future", threshold, true) }
            return (hours, "dernier verre il y a \(n(hours)) h", threshold, true)
        }
    }

    /// Pente ou seuil au centième (1,29 sous le seuil 1,3 ne doit pas s'afficher « 1,3 sous le seuil 1,3 »).
    static func slope(_ v: Double?) -> String { DailyDebrief.exact(DebriefExport.r(v)) }

    static func lockOrder(_ code: String) -> Int {
        SafetyLock.allCases.firstIndex { $0.rawValue == code } ?? Int.max
    }

    static func timeFormatter(_ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = tz
        f.dateFormat = "HH:mm"
        return f
    }

    // MARK: - Texte (rapport de 22 h et export)

    /// Section « Qualité des données », en tête du rapport.
    public func qualityLines() -> [String] {
        var lines = ["## Qualité des données"]
        for c in checks {
            lines.append("- \(c.state.rawValue) | \(c.name) : \(c.detail)")
        }
        if blockingFailure {
            lines.append("ATTENTION : au moins un contrôle est KO. Les données ne permettent pas de juger les "
                         + "réglages : le signaler, ne rien inventer, répondre {\"changes\":[]}.")
        }
        return lines
    }

    /// Sections détaillées : repas saisis, montées, trous, verrous, heures habituelles, effet du rejeu.
    public func detailLines() -> [String] {
        func n(_ v: Double?) -> String { v.map { $0.isFinite ? MealReview.number($0) : "?" } ?? "—" }
        var lines: [String] = []
        lines.append("## Repas saisis du jour (statut et raison)")
        if enteredMeals.isEmpty { lines.append("Aucun repas saisi.") }
        for m in enteredMeals {
            var line = "- \(m.moment) saisi à \(m.time) | glucides saisis \(n(m.enteredCarbs)) g, estimation basse du fantôme "
                + "\(n(m.ghostLowEstimate)) g (pas d'estimation haute) | insuline réelle connue de Loop de −30 à +60 min \(n(m.realUnits)) U"
                + " | heure habituelle \(m.usualTime ?? "—") | \(m.status.rawValue) : \(m.reason)"
            if m.status != .detected, let slope = m.maxSlope15 {
                line += " | pente max 15 min \(Self.slope(slope)) à \(m.maxSlopeTime ?? "—"), seuil \(Self.slope(m.threshold)) (\(m.thresholdParameter ?? "—")), "
                    + "fenêtre habituelle : \(m.inUsualWindow == true ? "oui" : "non")"
            }
            if !m.locks.isEmpty { line += " | verrous dans ± 60 min : \(m.locks.joined(separator: ", "))" }
            lines.append(line)
        }
        if !falseDetections.isEmpty {
            lines.append("Fausses détections (aucun repas saisi à ± 60 min) : "
                         + falseDetections.map { "\($0.time) (\(n($0.estimatedCarbs)) g estimés)" }.joined(separator: ", "))
        }
        lines.append("")
        lines.append("## Montées de plus de \(n(Self.riseDelta)) mg/dL en \(n(Self.riseMinutes)) min")
        if rises.isEmpty { lines.append("Aucune.") }
        for r in rises {
            lines.append("- \(r.from) → \(r.to) : \(n(r.fromGlucose)) → \(n(r.toGlucose)) mg/dL | repas saisi : "
                         + (r.enteredMeal ?? "AUCUN") + " | \(r.result)")
            for t in r.loops {
                lines.append("  - \(t.time) | glycémie \(n(t.glucose)) | pente 15 min \(Self.slope(t.slope15)) | seuil \(Self.slope(t.threshold)) | "
                             + "fenêtre \(t.inUsualWindow ? "oui" : "non") | " + (t.locks.isEmpty ? "" : "verrous \(t.locks.joined(separator: ", ")) | ")
                             + t.result)
            }
        }
        lines.append("")
        lines.append("## Trous de données (plus de \(n(Self.gapMinutes)) min)")
        if gaps.isEmpty { lines.append("Aucun.") }
        for g in gaps { lines.append("- \(g.kind) : \(g.from) → \(g.to) (\(n(g.minutes)) min)") }
        lines.append("")
        lines.append("## Verrous : légende")
        for l in lockLegend { lines.append("- \(l.code) \(l.name) : se déclenche si \(l.trigger) ; bloque \(l.blocks)") }
        lines.append("- Petit-déjeuner manuel : " + (manualBreakfast.applies
            ? "s'applique ce jour (\(manualBreakfast.reason ?? "")) ; moment déclaré manuel : breakfast ; dans sa fenêtre "
                + "\(manualBreakfast.window ?? "—") la détection, le pré-bolus et les doses du petit-déjeuner sont désactivés"
            : "ne s'applique pas ce jour (samedi, dimanche et vacances seulement) ; quand elle s'applique, elle désactive "
                + "la détection, le pré-bolus et les doses du petit-déjeuner dans sa fenêtre"))
        lines.append("")
        lines.append("## Verrous actifs : valeur mesurée contre le seuil (plages de boucles)")
        if lockPeriods.isEmpty { lines.append("Aucun verrou actif.") }
        for p in lockPeriods {
            let threshold = lockedLoops.first { $0.code == p.code }?.threshold ?? ""
            lines.append("- \(p.code) de \(p.from) à \(p.to) (\(p.loops) boucle\(p.loops > 1 ? "s" : "")) : mesuré \(p.measured) ; seuil \(threshold)")
        }
        lines.append("")
        lines.append("## Heures habituelles des repas (décalage usualStartOffset appliqué)")
        if usualTimes.isEmpty { lines.append("Aucune habitude calculée (entrées des boucles absentes).") }
        for (i, u) in usualTimes.enumerated() {
            // Moins de 15 repas par type de jour : semaine et week-end partagent la même habitude, écrite une fois.
            let twin = usualTimes.indices.contains(where: { $0 != i && usualTimes[$0].moment == u.moment
                && usualTimes[$0].time == u.time && usualTimes[$0].knownMeals == u.knownMeals })
            if twin, usualTimes[..<i].contains(where: { $0.moment == u.moment }) { continue }
            let kind = twin ? "tous les jours, historique commun" : u.dayKind
            lines.append("- \(u.moment) (\(kind)) : \(u.time), décalage \(n(u.offsetMinutes)) min, fenêtre \(u.window), "
                         + "\(u.knownMeals) repas connu\(u.knownMeals > 1 ? "s" : "")\(u.insufficientHistory ? " (moins de 30)" : ""), glucides bas \(n(u.lowCarbs)) g, "
                         + "montée habituelle \(n(u.usualRise)) mg/dL")
        }
        lines.append("")
        lines.append("## Effet des corrections des 7 derniers jours sur le rejeu")
        if replayEffects.isEmpty { lines.append("Aucune correction proposée.") }
        for e in replayEffects {
            lines.append("- \(e.date) : \(e.changes) (\(e.accepted ? "adoptée" : "refusée")) : \(e.effect)")
        }
        return lines
    }
}
