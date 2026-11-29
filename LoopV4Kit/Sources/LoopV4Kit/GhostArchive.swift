import Foundation

// Archives du journal du fantôme, pour que le fichier réécrit à chaque boucle reste petit (revue finale, I2).
// - `ghost-journal.json` (fichier vivant) : décisions d'hier et d'aujourd'hui seulement (environ 300 Ko), plus
//   celles datées du futur. C'est le seul fichier de décisions réécrit à chaque boucle.
// - `ghost-decisions-AAAA-MM-JJ.json` : décisions d'un jour local passé, écrites une fois quand le jour sort du
//   fichier vivant (environ 150 Ko), gardées 30 jours.
// - `ghost-summaries.json` : au-delà de 30 jours, un résumé par jour (doses, glycémies, détections, repas saisis)
//   suffisant pour le rapport hebdomadaire et les critères d'activation ; gardé 400 jours.
// Un fichier de jour illisible n'est jamais écrasé : copié à côté s'il est corrompu, laissé tel quel s'il est
// seulement inaccessible (les décisions restent alors dans le fichier vivant, au plus 7 jours).

/// Résumé d'un jour local dont le détail des décisions n'est plus gardé.
public struct GhostDaySummary: Codable, Equatable, Sendable {
    /// Jour local « AAAA-MM-JJ ».
    public var day: String
    /// Nombre de décisions (boucles) du jour.
    public var decisions: Int
    public var realUnits: Double
    public var ghostUnits: Double
    /// Corrections de plus de 5 U que le fantôme aurait soumises à validation.
    public var validationsRequested: Int
    /// Glycémies connues aux boucles du jour : nombre, entre 70 et 180, sous 70.
    public var glucoseCount: Int
    public var glucoseInRange: Int
    public var glucoseBelow70: Int
    /// Boucles où chaque verrou était actif (« V1 » : n).
    public var lockCounts: [String: Int]
    /// Repas repérés par le fantôme, dans l'ordre des boucles (non dédoublonnés : même règle que le journal).
    public var detections: [DetectedMeal]
    /// Repas saisis du jour (dernière version connue de chaque saisie).
    public var enteredMeals: [MealRecord]
    /// Décisions reconstituées après coup parmi celles du jour (absent : aucune ; ancien résumé).
    public var reconstructedDecisions: Int?

    public init(day: String, decisions: Int, realUnits: Double, ghostUnits: Double, validationsRequested: Int,
                glucoseCount: Int, glucoseInRange: Int, glucoseBelow70: Int, lockCounts: [String: Int],
                detections: [DetectedMeal], enteredMeals: [MealRecord], reconstructedDecisions: Int? = nil) {
        self.day = day
        self.decisions = decisions
        self.realUnits = realUnits
        self.ghostUnits = ghostUnits
        self.validationsRequested = validationsRequested
        self.glucoseCount = glucoseCount
        self.glucoseInRange = glucoseInRange
        self.glucoseBelow70 = glucoseBelow70
        self.lockCounts = lockCounts
        self.detections = detections
        self.enteredMeals = enteredMeals
        self.reconstructedDecisions = reconstructedDecisions
    }

    /// Résumé des décisions du jour `day` ; `neighbours` : décisions chronologiques couvrant le jour et les heures
    /// qui l'entourent (pour reconstituer les repas saisis, supprimés ou déplacés).
    static func make(day: String, ofDay: [GhostDecision], neighbours: [GhostDecision], start: Date,
                     end: Date) -> GhostDaySummary {
        func finite(_ x: Double) -> Double { x.isFinite ? x : 0 }
        let glucose = ofDay.compactMap(\.glucose).filter(\.isFinite)
        var locks: [String: Int] = [:]
        for d in ofDay { for l in d.locks { locks[l.rawValue, default: 0] += 1 } }
        let meals = GhostJournal.enteredMeals(neighbours)
            .filter { $0.date >= start && $0.date < end && $0.carbs.isFinite }
            .sorted { $0.date < $1.date }
        return GhostDaySummary(
            day: day, decisions: ofDay.count,
            realUnits: ofDay.reduce(0) { $0 + finite($1.realBolusUnits) },
            ghostUnits: ofDay.reduce(0) { $0 + finite($1.totalUnits) },
            validationsRequested: ofDay.filter(\.needsValidation).count,
            glucoseCount: glucose.count,
            glucoseInRange: glucose.filter { $0 >= 70 && $0 <= 180 }.count,
            glucoseBelow70: glucose.filter { $0 < 70 }.count,
            lockCounts: locks,
            detections: ofDay.compactMap(\.detectedMeal).filter {
                $0.start.timeIntervalSinceReferenceDate.isFinite && $0.estimatedCarbs.isFinite
            },
            enteredMeals: meals,
            reconstructedDecisions: ofDay.contains(where: \.reconstructed) ? ofDay.filter(\.reconstructed).count : nil)
    }
}

/// Lecture et écriture des archives (appelé sous le verrou du journal, ou en lecture seule par l'onglet).
final class GhostArchive {
    static let dayPrefix = "ghost-decisions-"
    static let summariesName = "ghost-summaries.json"
    /// Jours gardés en détail (décisions complètes).
    static let detailDays = 30
    /// Jours gardés en résumé.
    static let summaryDays = 400

    private struct DayFile: Codable {
        var format: Int = 1
        var day: String
        var decisions: [GhostDecision]
    }

    private struct SummaryFile: Codable {
        var format: Int = 1
        var days: [GhostDaySummary]
    }

    let directory: URL
    /// Lecture seule (onglet Fantôme) : jamais d'écriture, de copie de côté ni de suppression.
    let readOnly: Bool
    /// Derniers jours lus, gardés tant que le fichier ne change pas (date de modification et taille).
    private var cache: [String: (stamp: String, decisions: [GhostDecision])] = [:]
    private var cacheOrder: [String] = []
    private static let cacheLimit = 10

    init(directory: URL, readOnly: Bool) {
        self.directory = directory
        self.readOnly = readOnly
    }

    func dayURL(_ day: String) -> URL { directory.appendingPathComponent("\(Self.dayPrefix)\(day).json") }
    var summariesURL: URL { directory.appendingPathComponent(Self.summariesName) }

    /// Jours archivés en détail (noms « AAAA-MM-JJ »), triés.
    func archivedDays() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> String? in
            guard name.hasPrefix(Self.dayPrefix), name.hasSuffix(".json"), !name.contains(".corrupt-") else { return nil }
            let day = String(name.dropFirst(Self.dayPrefix.count).dropLast(".json".count))
            return day.count == 10 ? day : nil
        }.sorted()
    }

    private enum Read { case missing, unreadable, corrupt(Data), loaded([GhostDecision]) }

    private func readDay(_ day: String) -> Read {
        let url = dayURL(day)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\((attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1)-"
            + "\((attributes?[.size] as? NSNumber)?.int64Value ?? -1)"
        if let cached = cache[day], cached.stamp == stamp { return .loaded(cached.decisions) }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let file = try? JSONDecoder().decode(DayFile.self, from: data) else { return .corrupt(data) }
        remember(day, stamp: stamp, decisions: file.decisions)
        return .loaded(file.decisions)
    }

    private func remember(_ day: String, stamp: String, decisions: [GhostDecision]) {
        cache[day] = (stamp, decisions)
        cacheOrder.removeAll { $0 == day }
        cacheOrder.append(day)
        while cacheOrder.count > Self.cacheLimit { cache[cacheOrder.removeFirst()] = nil }
    }

    /// Décisions archivées des jours `fromDay` à `toDay` inclus (fichiers illisibles ignorés).
    func decisions(fromDay: String, toDay: String) -> [GhostDecision] {
        archivedDays().filter { $0 >= fromDay && $0 <= toDay }.flatMap { day -> [GhostDecision] in
            if case .loaded(let d) = readDay(day) { return d }
            return []
        }
    }

    /// Ajoute des décisions au fichier de leur jour (fusion par numéro d'ordre, sans doublon). `false` si le
    /// fichier existant n'a pas pu être lu ni mis de côté, ou si l'écriture a échoué : rien n'est alors perdu,
    /// l'appelant garde les décisions.
    func add(_ decisions: [GhostDecision], day: String, now: Date) -> Bool {
        guard !readOnly else { return false }
        var merged: [GhostDecision] = []
        switch readDay(day) {
        case .missing:
            break
        case .loaded(let existing):
            merged = existing
        case .unreadable:
            return false
        case .corrupt(let data):
            let aside = directory.appendingPathComponent("\(Self.dayPrefix)\(day).corrupt-\(UUID().uuidString).json")
            guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return false }
        }
        let known = Set(merged.map(\.sequence))
        merged += decisions.filter { !known.contains($0.sequence) }
        merged.sort { ($0.sequence, $0.date) < ($1.sequence, $1.date) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(DayFile(day: day, decisions: merged)).write(to: dayURL(day), options: .atomic)
            cache[day] = nil
            return true
        } catch {
            return false
        }
    }

    // MARK: - Résumés

    func summaries() -> [GhostDaySummary] {
        guard let data = try? Data(contentsOf: summariesURL),
              let file = try? JSONDecoder().decode(SummaryFile.self, from: data) else { return [] }
        return file.days
    }

    /// Les jours archivés de plus de 30 jours (avant `today` − 30) deviennent des résumés ; les résumés de plus de
    /// 400 jours sont retirés. Un jour n'est supprimé qu'une fois son résumé écrit.
    func compact(today: String, timeZone: TimeZone, dayStart: (String) -> (Date, Date)?) {
        guard !readOnly else { return }
        let detailLimit = Self.shift(today, days: -Self.detailDays, timeZone: timeZone)
        let summaryLimit = Self.shift(today, days: -Self.summaryDays, timeZone: timeZone)
        let days = archivedDays()
        let old = days.filter { $0 < detailLimit }
        // Fichier des résumés illisible : on ne compacte rien (rien n'est supprimé), nouvel essai demain.
        var file = SummaryFile(days: [])
        if FileManager.default.fileExists(atPath: summariesURL.path) {
            guard let data = try? Data(contentsOf: summariesURL) else { return }
            if let decoded = try? JSONDecoder().decode(SummaryFile.self, from: data) {
                file = decoded
            } else {
                let aside = directory.appendingPathComponent("ghost-summaries.corrupt-\(UUID().uuidString).json")
                guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return }
            }
        }
        let pruneOnly = old.isEmpty && file.days.contains { $0.day < summaryLimit }
        guard !old.isEmpty || pruneOnly else { return }
        var removable: [String] = []
        for day in old {
            guard case .loaded(let ofDayRaw) = readDay(day), let (start, end) = dayStart(day) else { continue }
            let next = Self.shift(day, days: 1, timeZone: timeZone)
            var neighbours = ofDayRaw
            if case .loaded(let following) = readDay(next) { neighbours += following }
            neighbours.sort { ($0.date, $0.sequence) < ($1.date, $1.sequence) }
            let ofDay = ofDayRaw.filter { $0.date >= start && $0.date < end }
                .sorted { ($0.date, $0.sequence) < ($1.date, $1.sequence) }
            let summary = GhostDaySummary.make(day: day, ofDay: ofDay, neighbours: neighbours, start: start, end: end)
            file.days.removeAll { $0.day == day }
            file.days.append(summary)
            removable.append(day)
        }
        file.days.removeAll { $0.day < summaryLimit }
        file.days.sort { $0.day < $1.day }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(file).write(to: summariesURL, options: .atomic)
        } catch {
            return
        }
        for day in removable {
            try? FileManager.default.removeItem(at: dayURL(day))
            cache[day] = nil
        }
    }

    /// Jour « AAAA-MM-JJ » décalé de `days` jours (calendrier grégorien du fuseau).
    static func shift(_ day: String, days: Int, timeZone: TimeZone) -> String {
        guard let date = date(of: day, timeZone: timeZone) else { return day }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let shifted = cal.date(byAdding: .day, value: days, to: date) else { return day }
        return GhostInputStore.dayName(shifted, timeZone: timeZone)
    }

    /// Début du jour « AAAA-MM-JJ » dans le fuseau, nil si le texte est invalide.
    static func date(of day: String, timeZone: TimeZone) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        guard let parsed = f.date(from: day) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.startOfDay(for: parsed)
    }
}
