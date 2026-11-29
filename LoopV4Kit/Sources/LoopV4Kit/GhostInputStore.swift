import Foundation

// Entrées des boucles gardées pour le rejeu des corrections (§ 11 bis), hors du journal des décisions, dans le
// dossier du journal. Bornées en écriture (revue finale, I2) :
// - `ghost-inputs-AAAA-MM-JJ.jsonl` : une entrée par ligne (sans ses repas), AJOUTÉE en fin de fichier à chaque
//   boucle : environ 7 Ko écrits par boucle, jamais le fichier entier. Les glycémies des 3 h se recouvrent d'une
//   boucle à l'autre : une ligne ne garde que les mesures arrivées depuis la ligne précédente (`delta`), quand le
//   reste est identique ; `load()` reconstitue la fenêtre de 3 h ;
// - `ghost-inputs-AAAA-MM-JJ.meals.json` : la liste des repas (90 jours) vue à la dernière boucle du jour, une
//   seule fois par jour, réécrite seulement quand elle change ;
// - les fichiers de plus de 14 jours sont supprimés au changement de jour ; l'ancien format (un fichier
//   `ghost-inputs-AAAA-MM-JJ.json` réécrit en entier) est encore lu tant qu'il en reste.
// `load()` rend à chaque entrée les repas antérieurs à son heure, en PARTAGEANT le même tableau entre les entrées
// qui voient les mêmes repas (pas une copie de 90 jours de repas par entrée).
// Une entrée contenant une valeur non finie n'est pas gardée (l'encodeur JSON la refuserait). Rien ici ne peut
// bloquer le moteur : une écriture ratée est seulement notée (`lastSaveError`) ; un fichier illisible est ignoré
// par le rejeu, qui le signale ; une ligne coupée (arrêt brutal pendant l'écriture) est sautée.

public final class GhostInputStore {
    static let prefix = "ghost-inputs-"
    static let retentionDays = 14

    /// Ancien format : tout le jour dans un fichier réécrit à chaque boucle.
    private struct DayFile: Codable {
        var format: Int = 1
        var inputs: [GhostInput]
        var meals: [MealRecord]
    }

    private struct MealsFile: Codable {
        var format: Int = 1
        var meals: [MealRecord]
    }

    /// Une ligne : l'entrée, et `delta` si ses glycémies ne sont que celles arrivées depuis la ligne précédente.
    private struct Line: Codable {
        var input: GhostInput
        var delta: Bool?
    }

    /// Fenêtre des glycémies d'une entrée.
    static let glucoseWindow: TimeInterval = 3 * 3600

    public let directory: URL
    private let lock = NSLock()
    /// Jour en cours et derniers repas écrits pour ce jour.
    private var currentDay: String?
    private var writtenMeals: [MealRecord]?
    /// Glycémies de la dernière ligne écrite (fenêtre complète), pour n'écrire que les nouvelles.
    private var lastGlucose: [GlucosePoint]?
    private var saveError: Error?

    public var lastSaveError: Error? { lock.withLock { saveError } }

    public init(directory: URL) {
        self.directory = directory
    }

    static func dayName(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Ancien format (lecture seule).
    func fileURL(day: String) -> URL { directory.appendingPathComponent("\(Self.prefix)\(day).json") }
    func linesURL(day: String) -> URL { directory.appendingPathComponent("\(Self.prefix)\(day).jsonl") }
    func mealsURL(day: String) -> URL { directory.appendingPathComponent("\(Self.prefix)\(day).meals.json") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// Ajoute l'entrée au fichier de son jour local (une ligne), et la liste des repas si elle a changé.
    public func append(_ input: GhostInput) {
        var compact = input
        compact.meals = []
        guard (try? Self.encoder.encode(compact)) != nil else { return }
        let meals = input.meals.filter { $0.carbs.isFinite && $0.date.timeIntervalSinceReferenceDate.isFinite }
        let day = Self.dayName(input.date, timeZone: input.timeZone)
        lock.withLock {
            if day != currentDay {
                currentDay = day
                writtenMeals = nil
                lastGlucose = nil
                deleteOld(before: input.date, timeZone: input.timeZone)
            }
            var stored = Line(input: compact, delta: nil)
            if let previous = lastGlucose, let added = Self.newPoints(input.glucose, previous: previous, at: input.date) {
                stored.input.glucose = added
                stored.delta = true
            }
            guard let line = try? Self.encoder.encode(stored) else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Self.appendLine(line, to: linesURL(day: day))
                lastGlucose = input.glucose
                if writtenMeals != meals {
                    try Self.encoder.encode(MealsFile(meals: meals)).write(to: mealsURL(day: day), options: .atomic)
                    writtenMeals = meals
                }
                saveError = nil
            } catch {
                // Ligne peut-être non écrite : la suivante sera complète.
                lastGlucose = nil
                saveError = error
            }
        }
    }

    /// Mesures de `glucose` postérieures à la dernière de `previous`, si les autres sont exactement celles de
    /// `previous` encore dans la fenêtre de 3 h avant `date` ; sinon nil (ligne complète).
    static func newPoints(_ glucose: [GlucosePoint], previous: [GlucosePoint], at date: Date) -> [GlucosePoint]? {
        guard let lastDate = previous.map(\.date).max() else { return nil }
        let windowStart = date.addingTimeInterval(-glucoseWindow)
        let kept = glucose.filter { $0.date <= lastDate }
        let expected = previous.filter { $0.date >= windowStart && $0.date <= date }
        guard kept == expected, glucose.allSatisfy({ $0.date >= windowStart && $0.date <= date }) else { return nil }
        return glucose.filter { $0.date > lastDate }
    }

    /// Ajoute une ligne en fin de fichier (créé au besoin). Une fin de fichier sans retour à la ligne (ligne
    /// coupée par un arrêt brutal) est d'abord terminée, pour que la nouvelle ligne reste lisible.
    private static func appendLine(_ line: Data, to url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var data = Data()
        if size > 0 {
            try handle.seek(toOffset: size - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { data.append(0x0A) }
            try handle.seekToEnd()
        }
        data.append(line)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    /// Supprime les fichiers de jours antérieurs à J − 14 (copies d'un contenu invalide comprises).
    private func deleteOld(before date: Date, timeZone: TimeZone) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let limitDate = cal.date(byAdding: .day, value: -Self.retentionDays, to: date) else { return }
        let limit = Self.dayName(limitDate, timeZone: timeZone)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(Self.prefix) {
            let day = String(name.dropFirst(Self.prefix.count).prefix(10))
            // Comparaison de « AAAA-MM-JJ » : l'ordre alphabétique est l'ordre des dates.
            if day.count == 10, day < limit {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Toutes les entrées gardées, par ordre chronologique, avec les repas des 90 jours précédant chacune ; et
    /// les jours dont un fichier est illisible (ignorés).
    /// - Parameter only: jours à lire (« AAAA-MM-JJ ») ; nil = tous.
    public func load(days only: Set<String>? = nil) -> (inputs: [GhostInput], unreadableDays: [String]) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(Self.prefix) && !$0.contains(".corrupt-") }
        let days = Set(names.compactMap { name -> String? in
            let day = String(name.dropFirst(Self.prefix.count).prefix(10))
            return day.count == 10 ? day : nil
        }).filter { only?.contains($0) ?? true }.sorted()
        var inputs: [GhostInput] = []
        var unreadable: [String] = []
        let fm = FileManager.default
        for day in days {
            var dayInputs: [GhostInput] = []
            var meals: [MealRecord] = []
            var readable = true
            // Ancien format.
            if fm.fileExists(atPath: fileURL(day: day).path) {
                if let data = try? Data(contentsOf: fileURL(day: day)),
                   let file = try? JSONDecoder().decode(DayFile.self, from: data) {
                    dayInputs += file.inputs
                    meals = file.meals
                } else {
                    readable = false
                }
            }
            if fm.fileExists(atPath: linesURL(day: day).path) {
                if let data = try? Data(contentsOf: linesURL(day: day)) {
                    let decoder = JSONDecoder()
                    var decoded = 0, lines = 0
                    var previous: [GlucosePoint]?
                    for line in data.split(separator: 0x0A) where !line.isEmpty {
                        lines += 1
                        guard let stored = try? decoder.decode(Line.self, from: Data(line)) else {
                            // Ligne illisible : la suivante en différence ne peut plus être reconstituée.
                            previous = nil
                            continue
                        }
                        var input = stored.input
                        if stored.delta == true {
                            guard let previous else { continue }
                            let windowStart = input.date.addingTimeInterval(-Self.glucoseWindow)
                            input.glucose = previous.filter { $0.date >= windowStart && $0.date <= input.date }
                                + stored.input.glucose
                        }
                        previous = input.glucose
                        dayInputs.append(input)
                        decoded += 1
                    }
                    // Une ligne coupée est tolérée ; un fichier entièrement illisible ne l'est pas.
                    if lines > 0 && decoded == 0 { readable = false }
                } else {
                    readable = false
                }
                if fm.fileExists(atPath: mealsURL(day: day).path) {
                    if let data = try? Data(contentsOf: mealsURL(day: day)),
                       let file = try? JSONDecoder().decode(MealsFile.self, from: data) {
                        meals = file.meals
                    } else {
                        readable = false
                    }
                }
            }
            guard readable else {
                unreadable.append(day)
                continue
            }
            inputs += Self.withMeals(dayInputs, meals: meals)
        }
        return (inputs.sorted { $0.date < $1.date }, unreadable)
    }

    /// Rend à chaque entrée les repas de ses 90 derniers jours ; deux entrées qui voient les mêmes repas partagent
    /// le même tableau (copie à l'écriture de Swift : aucune copie réelle).
    static func withMeals(_ inputs: [GhostInput], meals: [MealRecord]) -> [GhostInput] {
        let sortedMeals = meals.sorted { $0.date < $1.date }
        var lastBounds: (Int, Int)?
        var shared: [MealRecord] = []
        return inputs.sorted { $0.date < $1.date }.map { input in
            let from = input.date.addingTimeInterval(-GhostJournal.mealHistoryDays * 86400)
            let lower = sortedMeals.firstIndex { $0.date >= from } ?? sortedMeals.count
            let upper = sortedMeals.lastIndex { $0.date <= input.date }.map { $0 + 1 } ?? 0
            let bounds = (lower, max(lower, upper))
            if lastBounds.map({ $0 != bounds }) ?? true {
                shared = Array(sortedMeals[bounds.0..<bounds.1])
                lastBounds = bounds
            }
            var full = input
            full.meals = shared
            return full
        }
    }
}
