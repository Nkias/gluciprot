import Foundation

// Journal du fantôme : une décision simulée par boucle, écrite de façon atomique. Rien n'y est envoyé à la pompe.
// Borné en taille (revue finale, I2) : le fichier vivant `ghost-journal.json`, réécrit à chaque boucle, ne garde
// que les décisions d'hier et d'aujourd'hui (environ 300 Ko) ; les jours précédents passent dans un fichier par
// jour, gardé 30 jours, puis dans un résumé par jour (voir `GhostArchive`). Les lectures par période
// (`decisions(from:to:)`, `comparison(on:)`) réunissent les deux.
// - Contenu invalide (JSON corrompu) : copié à côté (jamais perdu), nouveau journal qui note depuis quand
//   (`unreadableSince`).
// - Fichier présent mais impossible à lire (ex. protection des données avant le premier déverrouillage) :
//   ni déplacé ni écrasé ; le journal démarre vide avec `unreadableSince`, relit le fichier à chaque écriture
//   et fusionne l'historique dès qu'il redevient lisible.
// - Écriture impossible : la décision reste en mémoire (épisode compris), `unsavedSince` est noté (aussi dans un
//   petit marqueur à côté, pour survivre à un redémarrage) et l'écriture est retentée à la boucle suivante.
// Dans ces trois cas, le moteur ne donne aucune dose de repas pendant 6 h (on ne sait plus si un pré-bolus a
// déjà été donné).
// Toute valeur non finie est assainie avant l'ajout : l'encodeur JSON n'en reçoit jamais.
// Les entrées des boucles, pour le rejeu des corrections (§ 11 bis), ne sont PAS dans ce fichier : elles vont
// dans un fichier par jour à côté (`GhostInputStore`), pour que le journal des décisions reste léger.

/// Comparaison d'un jour : vrai Loop contre fantôme, repas saisis contre repas repérés.
public struct DayComparison {
    /// Unités réellement délivrées.
    public var realUnits: Double
    /// Unités simulées par le fantôme (correction + repas).
    public var ghostUnits: Double
    public var mealsEntered: Int
    /// Repas saisis qu'une détection du fantôme a trouvés (± 60 min).
    public var mealsDetected: Int
    /// Un élément par repas saisi : retard de la détection (min, négatif = en avance) et erreur de glucides
    /// (g, estimé − saisi) ; `nil` si le repas n'a pas été repéré.
    public var detections: [(entered: MealRecord, delayMinutes: Double?, carbError: Double?)]
    /// Détections sans repas saisi dans ± 60 min.
    public var falseDetections: Int
    /// Nombre de boucles où chaque verrou était actif.
    public var lockCounts: [SafetyLock: Int]
    /// Corrections de plus de 5 U que le fantôme aurait soumises à validation (absentes de `ghostUnits`).
    public var validationsRequested: Int
    /// Détections rattachées à aucun repas saisi (appariement ci-dessous), pour les lister.
    public var falseDetectionMeals: [DetectedMeal] = []

    public init(realUnits: Double, ghostUnits: Double, mealsEntered: Int, mealsDetected: Int,
                detections: [(entered: MealRecord, delayMinutes: Double?, carbError: Double?)],
                falseDetections: Int, lockCounts: [SafetyLock: Int], validationsRequested: Int = 0) {
        self.realUnits = realUnits
        self.ghostUnits = ghostUnits
        self.mealsEntered = mealsEntered
        self.mealsDetected = mealsDetected
        self.detections = detections
        self.falseDetections = falseDetections
        self.lockCounts = lockCounts
        self.validationsRequested = validationsRequested
    }
}

public final class GhostJournal {
    /// App Group de Loop, lu dans l'Info.plist (`AppGroupIdentifier`) : il suit l'équipe Apple de la personne qui compile.
    public static let appGroup: String = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
        ?? "group.com.example.loopkit.LoopGroup"
    static let retentionDays = 120.0
    /// Fichier vivant : décisions à partir du début d'hier (jour local). Au-delà, archivées.
    static let liveDays = 1
    /// Archivage impossible (fichier du jour inaccessible) : les décisions restent dans le fichier vivant, mais au
    /// plus 7 jours, pour qu'il reste borné.
    static let liveFallbackDays = 7.0
    static let matchMinutes = 60.0            // repas saisi ↔ détection
    static let sameDetectionMinutes = 90.0    // deux détections à moins de 90 min : le même repas
    static let mealHistoryDays = 90.0         // repas fournis par Loop à chaque boucle

    /// `<App Group>/Library/Application Support/LoopV4/ghost-journal.json`.
    /// Sans conteneur d'App Group (tests sur Mac, ou droit manquant), le dossier Bibliothèque de l'utilisateur :
    /// voir `journalInAppGroup`.
    public static let journalURL: URL = location.url
    /// `false` si le conteneur d'App Group est introuvable : sur iPhone, l'app lectrice ne verrait pas le journal.
    public static let journalInAppGroup: Bool = location.inGroup

    private static let location: (url: URL, inGroup: Bool) = {
        let fm = FileManager.default
        let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        let base = group?.appendingPathComponent("Library", isDirectory: true)
            ?? fm.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory.appendingPathComponent("Library", isDirectory: true)
        let url = base.appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("LoopV4", isDirectory: true)
            .appendingPathComponent("ghost-journal.json")
        return (url, group != nil)
    }()

    /// Contenu du fichier. Champs facultatifs au décodage : on pourra y ajouter, par exemple, les prévisions
    /// par repas (tâche 5 bis) sans rendre illisibles les journaux existants.
    struct FileContent: Codable {
        var format: Int
        var unreadableSince: Date?
        var unsavedSince: Date?
        var nextSequence: Int
        /// Dans l'ordre d'ajout (numéros `sequence` croissants), pas forcément dans l'ordre des dates.
        var decisions: [GhostDecision]

        init(format: Int = 1, unreadableSince: Date? = nil, unsavedSince: Date? = nil, nextSequence: Int = 0,
             decisions: [GhostDecision] = []) {
            self.format = format
            self.unreadableSince = unreadableSince
            self.unsavedSince = unsavedSince
            self.nextSequence = nextSequence
            self.decisions = decisions
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
            unreadableSince = try c.decodeIfPresent(Date.self, forKey: .unreadableSince)
            unsavedSince = try c.decodeIfPresent(Date.self, forKey: .unsavedSince)
            nextSequence = try c.decodeIfPresent(Int.self, forKey: .nextSequence) ?? 0
            decisions = try c.decode([GhostDecision].self, forKey: .decisions)
        }

        /// Ordre d'ajout fiable : tri stable par numéro ; numéros absents ou en double (ancien journal) →
        /// renumérotés dans l'ordre du fichier.
        mutating func normalizeSequence() {
            let sorted = decisions.enumerated().sorted {
                ($0.element.sequence, $0.offset) < ($1.element.sequence, $1.offset)
            }.map(\.element)
            let strictlyIncreasing = zip(sorted, sorted.dropFirst()).allSatisfy { $0.sequence < $1.sequence }
            if strictlyIncreasing {
                decisions = sorted
            } else {
                for i in decisions.indices { decisions[i].sequence = i }
            }
            nextSequence = max(nextSequence, (decisions.map(\.sequence).max() ?? -1) + 1)
        }
    }

    private enum DiskState { case missing, unreadable, corrupt(Data), loaded(FileContent) }

    public let fileURL: URL
    /// `false` : journal en mémoire (rejeu), jamais écrit sur le disque.
    private let persistent: Bool
    /// Archives des jours passés (fichiers par jour, résumés) ; `nil` pour un journal en mémoire.
    private let archive: GhostArchive?
    /// Journal en mémoire : décisions gardées (rejeu : quelques heures suffisent au moteur, ce qui le rend linéaire).
    private let memoryRetention: TimeInterval
    /// Dernier jour où les archives ont été compactées (une fois par jour).
    private var lastCompaction: String?
    /// Entrées des boucles, un fichier par jour dans le même dossier ; `nil` pour un journal en mémoire.
    public let inputStore: GhostInputStore?
    private var markerURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("ghost-journal.unsaved")
    }
    private let lock = NSLock()
    private var content: FileContent
    /// Le fichier existait mais n'a pas pu être lu : ne jamais l'écraser avant de l'avoir relu.
    private var pendingLoad = false
    private var saveError: Error?
    /// Encodage du fichier (remplaçable dans les tests pour simuler une panne).
    var encodeContent: (FileContent) throws -> Data = { try JSONEncoder().encode($0) }

    public var decisions: [GhostDecision] { lock.withLock { content.decisions } }
    /// Le fichier précédent était illisible : depuis quand (le moteur bloque les doses de repas 6 h).
    public var unreadableSince: Date? { lock.withLock { content.unreadableSince } }
    /// Dernière écriture ratée : quand (le moteur bloque les doses de repas 6 h).
    public var unsavedSince: Date? { lock.withLock { content.unsavedSince } }
    /// Dernière erreur d'écriture, `nil` après une écriture réussie.
    public var lastSaveError: Error? { lock.withLock { saveError } }

    /// - Parameter now: heure de l'ouverture (notée si le fichier est illisible, base de la purge).
    public init(fileURL: URL, now: Date = Date()) {
        self.fileURL = fileURL
        persistent = true
        inputStore = GhostInputStore(directory: fileURL.deletingLastPathComponent())
        archive = GhostArchive(directory: fileURL.deletingLastPathComponent(), readOnly: false)
        memoryRetention = Self.retentionDays * 86400
        content = FileContent()
        lock.withLock {
            switch readDisk() {
            case .missing:
                break
            case .loaded(let loaded):
                content = loaded
                content.decisions = Self.pruned(content.decisions, now: now)
            case .unreadable:
                content.unreadableSince = now
                pendingLoad = true
            case .corrupt(let data):
                content.unreadableSince = now
                if !setAside(data, now: now) { pendingLoad = true }
                save(now: now)
            }
            // Écriture ratée avant un redémarrage : le marqueur garde le blocage.
            if let text = try? String(contentsOf: markerURL, encoding: .utf8),
               let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), seconds.isFinite {
                let marker = Date(timeIntervalSinceReferenceDate: seconds)
                content.unsavedSince = max(content.unsavedSince ?? marker, marker)
            }
        }
    }

    /// Journal en mémoire, jamais écrit, sans entrées gardées : sert au rejeu des corrections (et aux tests).
    /// - Parameter keepingHours: décisions gardées (par défaut 120 jours) ; le rejeu garde 24 h, assez pour le
    ///   moteur (6 h de doses, épisode de la dernière décision), ce qui rend chaque boucle rejouée de coût borné.
    public static func inMemory(keepingHours: Double? = nil) -> GhostJournal {
        GhostJournal(memoryOnly: (), archiveDirectory: nil, retention: keepingHours.map { $0 * 3600 })
    }

    private init(memoryOnly: Void, archiveDirectory: URL?, retention: TimeInterval?) {
        fileURL = URL(fileURLWithPath: "/dev/null")
        persistent = false
        inputStore = nil
        archive = archiveDirectory.map { GhostArchive(directory: $0, readOnly: true) }
        memoryRetention = min(retention ?? Self.retentionDays * 86400, Self.retentionDays * 86400)
        content = FileContent()
    }

    /// Journal en mémoire qui lit (sans jamais écrire) les archives du dossier : onglet Fantôme.
    static func readingArchives(in directory: URL) -> GhostJournal {
        GhostJournal(memoryOnly: (), archiveDirectory: directory, retention: nil)
    }

    /// Remplace le contenu d'un journal en mémoire (lecture seule de l'onglet Fantôme) ; sans effet sur un
    /// journal écrit sur le disque.
    func load(_ loaded: FileContent) {
        guard !persistent else { return }
        lock.withLock { content = loaded }
    }

    /// Prévisions de repas enregistrées (une par épisode), dans l'ordre d'ajout.
    public var forecasts: [MealForecast] { decisions.compactMap(\.mealForecast) }
    /// Entrées des 14 derniers jours avec leurs repas, par ordre chronologique, et jours illisibles ignorés.
    public func replayInputs() -> (inputs: [GhostInput], unreadableDays: [String]) {
        inputStore?.load() ?? ([], [])
    }

    /// Ajoute une décision (assainie, numérotée), archive les jours sortis du fichier vivant, réécrit le fichier
    /// vivant. Renvoie la décision telle qu'enregistrée.
    /// - Parameters:
    ///   - now: heure réelle de l'appelant (par défaut la date de la décision) ; les décisions datées
    ///     après `now` ne sont jamais purgées ni archivées et ne déplacent pas la purge.
    ///   - input: entrée de la boucle, gardée 14 jours pour le rejeu dans le fichier de son jour (ignorée si
    ///     elle contient une valeur non finie ; un échec d'écriture ne bloque rien).
    ///   - timeZone: fuseau des jours locaux (archives), celui de l'entrée de la boucle.
    @discardableResult
    public func append(_ d: GhostDecision, now: Date? = nil, input: GhostInput? = nil,
                       timeZone: TimeZone = .current) -> GhostDecision {
        lock.withLock {
            var stored = Self.sanitized(d)
            stored.sequence = content.nextSequence
            content.nextSequence += 1
            content.decisions.append(stored)
            let reference = now ?? stored.date
            if persistent {
                content.decisions = Self.pruned(content.decisions, now: reference)
                archiveOldDays(now: reference, timeZone: timeZone)
            } else {
                let limit = reference.addingTimeInterval(-memoryRetention)
                content.decisions = content.decisions.filter { $0.date >= limit }
            }
            save(now: reference)
            if let input { inputStore?.append(input) }
            return stored
        }
    }

    // MARK: - Reconstitution

    /// Écrit des décisions reconstituées (« Reconstitution ») DIRECTEMENT dans les fichiers de leurs jours
    /// (`ghost-decisions-AAAA-MM-JJ.json`), jamais dans le fichier vivant : le moteur en direct ne les voit donc
    /// pas. Chaque décision est assainie et marquée `reconstructed` ; son numéro d'ordre (négatif, fixé par
    /// l'appelant) est gardé : un jour réécrit après une interruption ne crée pas de doublon.
    /// - Returns: `false` si un fichier de jour n'a pas pu être écrit (rien n'est perdu côté direct).
    @discardableResult
    func addReconstructed(_ decisions: [GhostDecision], timeZone: TimeZone, now: Date) -> Bool {
        lock.withLock {
            guard let archive, persistent else { return false }
            let marked = decisions.map { d -> GhostDecision in
                var s = Self.sanitized(d)
                s.reconstructed = true
                s.sequence = d.sequence
                return s
            }
            let byDay = Dictionary(grouping: marked) { GhostInputStore.dayName($0.date, timeZone: timeZone) }
            var ok = true
            for (day, ofDay) in byDay.sorted(by: { $0.key < $1.key }) where !archive.add(ofDay, day: day, now: now) {
                ok = false
            }
            return ok
        }
    }

    /// Date de la première décision prise EN DIRECT connue (fichier vivant et archives des `lookbackDays` jours
    /// avant `now`) : le point d'ancrage de la reconstitution. `nil` tant que le fantôme n'a jamais tourné.
    func firstLiveDecisionDate(now: Date, lookbackDays: Double = Double(GhostArchive.detailDays),
                               timeZone: TimeZone) -> Date? {
        decisions(from: now.addingTimeInterval(-lookbackDays * 86400), to: now.addingTimeInterval(86400),
                  timeZone: timeZone)
            .first { !$0.reconstructed }?.date
    }

    /// Jours « AAAA-MM-JJ » gardés dans les archives (fichier par jour ou résumé).
    func storedDays() -> Set<String> {
        lock.withLock {
            guard let archive else { return [] }
            return Set(archive.archivedDays()).union(archive.summaries().map(\.day))
        }
    }

    // MARK: - Archives (appelé sous verrou)

    /// Début du jour local d'hier par rapport à `now` : avant, les décisions quittent le fichier vivant.
    static func liveStart(now: Date, timeZone: TimeZone) -> Date? {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(byAdding: .day, value: -liveDays, to: cal.startOfDay(for: now))
    }

    /// Déplace les décisions d'avant hier dans le fichier de leur jour, puis (une fois par jour) compacte les
    /// archives de plus de 30 jours en résumés. Archivage raté : décisions gardées, au plus 7 jours.
    private func archiveOldDays(now: Date, timeZone: TimeZone) {
        // Journal pas encore relu (illisible) : rien ne bouge, la fusion se fera à la relecture.
        guard let archive, !pendingLoad, let start = Self.liveStart(now: now, timeZone: timeZone) else { return }
        let today = GhostInputStore.dayName(now, timeZone: timeZone)
        let detailLimit = GhostArchive.shift(today, days: -GhostArchive.detailDays, timeZone: timeZone)
        var archivedVeryOld = false
        let old = content.decisions.filter { $0.date < start }
        if !old.isEmpty {
            var archived = Set<Int>()
            let byDay = Dictionary(grouping: old) { GhostInputStore.dayName($0.date, timeZone: timeZone) }
            for (day, decisions) in byDay where archive.add(decisions, day: day, now: now) {
                archived.formUnion(decisions.map(\.sequence))
                if day < detailLimit { archivedVeryOld = true }
            }
            let fallbackLimit = now.addingTimeInterval(-Self.liveFallbackDays * 86400)
            content.decisions.removeAll { $0.date < start && (archived.contains($0.sequence) || $0.date < fallbackLimit) }
        }
        // Une fois par jour, ou tout de suite si un jour de plus de 30 jours vient d'être archivé (ancien journal).
        if lastCompaction != today || archivedVeryOld {
            lastCompaction = today
            archive.compact(today: today, timeZone: timeZone) { day in
                guard let s = GhostArchive.date(of: day, timeZone: timeZone) else { return nil }
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = timeZone
                return (s, cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86400))
            }
        }
    }

    /// Décisions dont la date est dans [start, end[, fichier vivant et archives réunis, dans l'ordre
    /// chronologique (ordre d'ajout à date égale), sans doublon.
    public func decisions(from start: Date, to end: Date, timeZone: TimeZone = .current) -> [GhostDecision] {
        lock.withLock {
            var all = content.decisions.filter { $0.date >= start && $0.date < end }
            if let archive, start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite {
                // Un jour de plus de chaque côté : un changement de fuseau peut décaler le nom du fichier.
                let fromDay = GhostInputStore.dayName(start.addingTimeInterval(-86400), timeZone: timeZone)
                let toDay = GhostInputStore.dayName(end.addingTimeInterval(86400), timeZone: timeZone)
                var seen = Set(all.map { Key($0) })
                for d in archive.decisions(fromDay: fromDay, toDay: toDay)
                where d.date >= start && d.date < end && !seen.contains(Key(d)) {
                    seen.insert(Key(d))
                    all.append(d)
                }
            }
            return all.sorted { ($0.date, $0.sequence) < ($1.date, $1.sequence) }
        }
    }

    /// Résumés des jours dont le détail n'est plus gardé (plus de 30 jours).
    public var summaries: [GhostDaySummary] {
        lock.withLock { archive?.summaries() ?? [] }
    }

    /// Identité d'une décision (numéro d'ordre et date) : dédoublonnage fichier vivant / archives.
    private struct Key: Hashable {
        var sequence: Int
        var date: Double
        init(_ d: GhostDecision) {
            sequence = d.sequence
            date = d.date.timeIntervalSinceReferenceDate
        }
    }

    // MARK: - Assainissement

    /// Valeurs non finies : 0 (ou absentes) pour les données informatives ; dose, épisode ou date incohérents →
    /// doses à 0, épisode arrêté, raison « donnée incohérente ».
    static func sanitized(_ d: GhostDecision) -> GhostDecision {
        var s = d
        var incoherent = false
        func info(_ x: Double) -> Double { x.isFinite ? x : 0 }
        func valid(_ date: Date) -> Bool { date.timeIntervalSinceReferenceDate.isFinite }

        if !valid(s.date) { s.date = Date(timeIntervalSinceReferenceDate: 0); incoherent = true }
        s.insulinOnBoard = info(s.insulinOnBoard)
        s.realBolusUnits = info(s.realBolusUnits)
        if let g = s.glucose, !g.isFinite { s.glucose = nil }
        s.enteredMeals = s.enteredMeals.filter { valid($0.date) }.map {
            var meal = $0
            meal.carbs = info(meal.carbs)
            return meal
        }
        if var f = s.mealForecast {
            if valid(f.createdAt) && valid(f.expectedStart) {
                f.estimatedCarbs = info(f.estimatedCarbs)
                f.plannedDoses = f.plannedDoses.filter { valid($0.date) && $0.units.isFinite }
                f.expectedGlucose = f.expectedGlucose.filter { $0.minutes.isFinite && $0.mgdl.isFinite }
                s.mealForecast = f
            } else {
                s.mealForecast = nil
            }
        }
        if let m = s.detectedMeal {
            if valid(m.start) { s.detectedMeal?.estimatedCarbs = info(m.estimatedCarbs) } else { s.detectedMeal = nil }
        }
        if var e = s.episode {
            let datesOK = valid(e.expectedStart) && (e.riseConfirmedAt.map(valid) ?? true)
            if !datesOK || !e.estimatedBolus.isFinite || !e.given.isFinite {
                if !valid(e.expectedStart) { e.expectedStart = s.date }
                if let r = e.riseConfirmedAt, !valid(r) { e.riseConfirmedAt = s.date }
                e.estimatedBolus = info(e.estimatedBolus)
                e.given = info(e.given)
                e.stopped = true
                s.episode = e
                incoherent = true
            }
        }
        if !s.correctionUnits.isFinite || !s.mealUnits.isFinite || s.correctionUnits < 0 || s.mealUnits < 0 {
            incoherent = true
        }
        if incoherent {
            s.correctionUnits = 0
            s.mealUnits = 0
            s.reason += s.reason.isEmpty ? "donnée incohérente" : " ; donnée incohérente"
        }
        return s
    }

    // MARK: - Disque (appelé sous verrou)

    private static func pruned(_ decisions: [GhostDecision], now: Date) -> [GhostDecision] {
        let limit = now.addingTimeInterval(-retentionDays * 86400)
        return decisions.filter { $0.date >= limit }
    }

    private func readDisk() -> DiskState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
        guard let data = try? Data(contentsOf: fileURL) else { return .unreadable }
        guard var decoded = try? JSONDecoder().decode(FileContent.self, from: data) else { return .corrupt(data) }
        decoded.normalizeSequence()
        return .loaded(decoded)
    }

    /// Copie du contenu invalide à côté du journal ; `false` si la copie a échoué (le journal n'est alors pas
    /// écrasé).
    private func setAside(_ data: Data, now: Date) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let directory = fileURL.deletingLastPathComponent()
        var aside = directory.appendingPathComponent("ghost-journal.corrupt-\(formatter.string(from: now)).json")
        if FileManager.default.fileExists(atPath: aside.path) {
            aside = directory.appendingPathComponent(
                "ghost-journal.corrupt-\(formatter.string(from: now))-\(UUID().uuidString).json")
        }
        do {
            try data.write(to: aside, options: .withoutOverwriting)
            return true
        } catch {
            return false
        }
    }

    private func save(now: Date) {
        guard persistent else { return }
        do {
            if pendingLoad {
                // Relire avant d'écrire : ne jamais écraser un historique qu'on n'a pas pu lire.
                switch readDisk() {
                case .missing:
                    pendingLoad = false
                case .loaded(let previous):
                    // Numéros du fichier relu conservés (ils peuvent être dans les archives) ; les décisions notées
                    // entre-temps sont renumérotées à la suite.
                    var next = max(previous.nextSequence, (previous.decisions.map(\.sequence).max() ?? -1) + 1)
                    var merged = previous.decisions
                    for var d in content.decisions {
                        d.sequence = next
                        next += 1
                        merged.append(d)
                    }
                    content.decisions = Self.pruned(merged, now: now)
                    content.nextSequence = next
                    pendingLoad = false
                case .corrupt(let data):
                    if setAside(data, now: now) { pendingLoad = false }
                case .unreadable:
                    break
                }
                if pendingLoad { throw CocoaError(.fileReadNoPermission) }
            }
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try encodeContent(content).write(to: fileURL, options: .atomic)
            saveError = nil
            try? FileManager.default.removeItem(at: markerURL)
        } catch {
            saveError = error
            content.unsavedSince = now
            try? Data(String(now.timeIntervalSinceReferenceDate).utf8).write(to: markerURL, options: .atomic)
        }
    }

    // MARK: - Comparaison du jour

    /// Comparaison du jour local contenant `day` (détail des décisions, ou résumé au-delà de 30 jours).
    public func comparison(on day: Date, timeZone: TimeZone) -> DayComparison {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        // Un jour autour : les repas saisis d'un jour sont vus par les boucles de 1 h avant à 6 h après.
        let around = decisions(from: start.addingTimeInterval(-86400), to: end.addingTimeInterval(86400),
                               timeZone: timeZone)
        let ofDay = around.filter { $0.date >= start && $0.date < end }
        if ofDay.isEmpty,
           let summary = summaries.last(where: { $0.day == GhostInputStore.dayName(start, timeZone: timeZone) }) {
            return Self.comparison(summary)
        }

        let realUnits = ofDay.reduce(0) { $0 + $1.realBolusUnits }
        let ghostUnits = ofDay.reduce(0) { $0 + $1.totalUnits }
        var lockCounts: [SafetyLock: Int] = [:]
        for d in ofDay { for l in d.locks { lockCounts[l, default: 0] += 1 } }
        let entered = Self.enteredMeals(around).filter {
            $0.date >= start && $0.date < end && $0.carbs.isFinite && $0.carbs > 0
        }.sorted { $0.date < $1.date }
        return Self.comparison(realUnits: realUnits, ghostUnits: ghostUnits, entered: entered,
                               detected: ofDay.compactMap(\.detectedMeal), lockCounts: lockCounts,
                               validationsRequested: ofDay.filter(\.needsValidation).count)
    }

    /// Comparaison d'un jour résumé.
    static func comparison(_ s: GhostDaySummary) -> DayComparison {
        var locks: [SafetyLock: Int] = [:]
        for (raw, n) in s.lockCounts { if let l = SafetyLock(rawValue: raw) { locks[l] = n } }
        let entered = s.enteredMeals.filter { $0.carbs.isFinite && $0.carbs > 0 }.sorted { $0.date < $1.date }
        return comparison(realUnits: s.realUnits, ghostUnits: s.ghostUnits, entered: entered, detected: s.detections,
                          lockCounts: locks, validationsRequested: s.validationsRequested)
    }

    /// Appariement repas saisis ↔ détections (dans l'ordre des boucles) : une détection à moins de 90 min de la
    /// précédente est le même repas ; les paires les plus proches d'abord, chacune utilisée une seule fois.
    static func comparison(realUnits: Double, ghostUnits: Double, entered: [MealRecord], detected: [DetectedMeal],
                           lockCounts: [SafetyLock: Int], validationsRequested: Int) -> DayComparison {
        var detections: [DetectedMeal] = []
        for detected in detected {
            if let previous = detections.last,
               detected.start.timeIntervalSince(previous.start) < Self.sameDetectionMinutes * 60 { continue }
            detections.append(detected)
        }

        var pairs: [(meal: Int, detection: Int, distance: TimeInterval)] = []
        for (i, meal) in entered.enumerated() {
            for (j, detection) in detections.enumerated() {
                let distance = abs(detection.start.timeIntervalSince(meal.date))
                if distance <= Self.matchMinutes * 60 { pairs.append((i, j, distance)) }
            }
        }
        pairs.sort { $0.distance < $1.distance }
        var mealMatch: [Int: Int] = [:]
        var usedDetections = Set<Int>()
        for pair in pairs where mealMatch[pair.meal] == nil && !usedDetections.contains(pair.detection) {
            mealMatch[pair.meal] = pair.detection
            usedDetections.insert(pair.detection)
        }

        let rows: [(entered: MealRecord, delayMinutes: Double?, carbError: Double?)] = entered.enumerated().map { i, meal in
            guard let j = mealMatch[i] else { return (meal, nil, nil) }
            let detection = detections[j]
            return (meal, detection.start.timeIntervalSince(meal.date) / 60, detection.estimatedCarbs - meal.carbs)
        }
        var result = DayComparison(realUnits: realUnits, ghostUnits: ghostUnits, mealsEntered: entered.count,
                                   mealsDetected: mealMatch.count, detections: rows,
                                   falseDetections: detections.count - usedDetections.count, lockCounts: lockCounts,
                                   validationsRequested: validationsRequested)
        result.falseDetectionMeals = detections.indices.filter { !usedDetections.contains($0) }.map { detections[$0] }
        return result
    }

    /// Repas saisis reconstitués à partir des instantanés des décisions (dans l'ordre chronologique).
    /// Avec identifiant : dernière version connue (une heure corrigée compte une fois) ; supprimé si un
    /// instantané plus récent dont la fenêtre couvre son heure ne le contient plus.
    /// Sans identifiant (anciennes données) : dernière version vue pour chaque heure.
    static func enteredMeals(_ chronological: [GhostDecision]) -> [MealRecord] {
        var byId: [String: MealRecord] = [:]
        var byDate: [Date: MealRecord] = [:]
        for d in chronological {
            let windowStart = d.date.addingTimeInterval(-GhostEngine.enteredMealsHours * 3600)
            let windowEnd = d.date.addingTimeInterval(GhostEngine.enteredMealsFutureHours * 3600)
            let present = Set(d.enteredMeals.compactMap(\.id))
            let removed = byId.filter { id, meal in
                !present.contains(id) && meal.date >= windowStart && meal.date <= windowEnd
            }.keys
            for id in removed { byId[id] = nil }
            for meal in d.enteredMeals {
                if let id = meal.id { byId[id] = meal } else { byDate[meal.date] = meal }
            }
        }
        return Array(byId.values) + Array(byDate.values)
    }
}
