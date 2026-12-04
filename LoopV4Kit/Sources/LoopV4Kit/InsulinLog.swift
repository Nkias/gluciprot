import Foundation

// Journal de l'insuline (onglet Log). Chaque bolus et chaque basale temporaire ou coupure réellement notés dans Loop,
// qu'ils soient envoyés par Loop ou déclarés à la main (PDM, stylo, « J'ai injecté »), recopiés depuis les doses de
// Loop à chaque boucle et gardés sans limite de durée (Loop n'en garde que 7 jours). Avec les actions de la boucle
// (`LoopActionLog` : propositions, validations, simulations), ils forment l'onglet Log, exportable en CSV.
// Rien n'est supprimé sans un export qui le couvre (`purge`).

/// Une dose réelle notée dans Loop.
public struct InsulinLogEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case bolus, tempBasal, suspend
    }

    /// Identifiant de la dose dans Loop (stable d'une lecture à l'autre).
    public var id: String
    public var date: Date
    /// Fin d'une basale temporaire ou d'une coupure ; nil pour un bolus.
    public var end: Date?
    public var kind: Kind
    /// Bolus : unités délivrées (sinon programmées).
    public var units: Double?
    /// Basale temporaire : débit en U/h.
    public var rate: Double?
    /// Saisie à la main (PDM, stylo, « J'ai injecté », coupure déclarée) plutôt qu'envoyée par Loop.
    public var declared: Bool
    /// Envoyée par Loop de lui-même (boucle fermée).
    public var automatic: Bool
    /// Plus dans Loop depuis cette date (dose effacée dans Loop) : gardée au journal, marquée.
    public var removedFromLoop: Date?
    /// Envoyée par Loop au simulateur de pompe : rien n'a été injecté (nil : non).
    public var simulator: Bool?

    public init(id: String, date: Date, end: Date? = nil, kind: Kind, units: Double? = nil, rate: Double? = nil,
                declared: Bool, automatic: Bool = false, removedFromLoop: Date? = nil, simulator: Bool? = nil) {
        self.id = id
        self.date = date
        self.end = end
        self.kind = kind
        self.units = units
        self.rate = rate
        self.declared = declared
        self.automatic = automatic
        self.removedFromLoop = removedFromLoop
        self.simulator = simulator
    }

    /// Vraiment injectée (pas effacée dans Loop, pas envoyée au simulateur).
    public var injected: Bool { removedFromLoop == nil && simulator != true }

    /// « Déclaré » (fait au PDM ou au stylo), « Simulateur (rien d'injecté) », « Loop (auto) » ou « Envoyé par Loop ».
    public var origin: String {
        if declared { return "Déclaré" }
        if simulator == true { return "Simulateur (rien d'injecté)" }
        return automatic ? "Loop (auto)" : "Envoyé par Loop"
    }

    /// « Bolus de 10 U », « Basale temporaire 0,5 U/h pendant 30 min », « Basale coupée pendant 1 h 15 ».
    public var summary: String {
        switch kind {
        case .bolus:
            return "Bolus de \(units.map(LoopActions.number) ?? "?") U"
        case .tempBasal:
            return "Basale temporaire \(rate.map(LoopActions.number) ?? "?") U/h" + lengthText
        case .suspend:
            return "Basale coupée" + lengthText
        }
    }

    private var lengthText: String {
        guard let end, end > date else { return "" }
        return " pendant " + BasalCutPolicy.durationText(end.timeIntervalSince(date))
    }
}

/// Fichier du journal de l'insuline (`<App Group>/Library/Application Support/LoopV4/insulin-log.json`) et état de
/// l'export. Écrit par Loop (file réelle du fantôme) et par l'onglet Log (export, suppression) : accès sous verrou.
public final class InsulinLog: @unchecked Sendable {
    /// Posté (file quelconque) quand le journal change : l'écran principal relit basale et dernier bolus.
    public static let didChange = Notification.Name("InsulinLog.didChange")
    public static let shared = InsulinLog(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("insulin-log.json"), actions: .shared)

    struct FileContent: Codable {
        var entries: [InsulinLogEntry]
        /// Tout ce qui date d'avant (ou de) ce moment a été exporté au moins une fois.
        var exportedThrough: Date?
    }

    public let fileURL: URL?
    private let actions: LoopActionLog
    private let lock = NSLock()
    private var cache: FileContent?
    private var saveError: Error?

    /// Dernière erreur d'écriture (journal de Loop).
    public var lastSaveError: Error? { lock.withLock { saveError } }

    /// `fileURL` nil : en mémoire seulement (tests).
    public init(fileURL: URL?, actions: LoopActionLog) {
        self.fileURL = fileURL
        self.actions = actions
    }

    /// Doses du journal, de la plus ancienne à la plus récente.
    public var entries: [InsulinLogEntry] {
        lock.withLock { load().entries }.sorted { $0.date < $1.date }
    }

    public var exportedThrough: Date? {
        lock.withLock { load().exportedThrough }
    }

    /// Dernier bolus réel (pas effacé de Loop) à `now` ou avant.
    public func lastBolus(before now: Date) -> InsulinLogEntry? {
        entries.last { $0.kind == .bolus && $0.injected && $0.date <= now }
    }

    /// Basale temporaire ou coupure réelle en cours à `now`.
    public func runningBasal(at now: Date) -> InsulinLogEntry? {
        entries.last { $0.kind != .bolus && $0.injected && $0.date <= now && ($0.end ?? .distantFuture) > now }
    }

    /// Doses lues dans Loop sur [`windowStart`, `now`] : ajoutées ou mises à jour (fin d'une basale qui change).
    /// Une dose du journal dans cette fenêtre que Loop n'a plus est marquée « effacée dans Loop », jamais retirée ;
    /// si elle revient, la marque tombe. Renvoie vrai si le journal a changé.
    @discardableResult
    public func merge(_ doses: [InsulinLogEntry], windowStart: Date, now: Date) -> Bool {
        let changed: Bool = lock.withLock {
            var content = load()
            var byID = Dictionary(content.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var changed = false
            let seen = Set(doses.map(\.id))
            for dose in doses {
                var updated = dose
                if let existing = byID[dose.id] {
                    // Dose coupée au début de la fenêtre de lecture : son vrai début est celui déjà noté.
                    updated.date = min(existing.date, dose.date)
                    // Origine figée à la première recopie : elle ne change jamais après coup, sauf la marque
                    // « simulateur », qui ne peut qu'apparaître (rien d'injecté).
                    updated.declared = existing.declared
                    updated.automatic = existing.automatic
                    updated.simulator = existing.simulator == true || dose.simulator == true ? true : nil
                    updated.removedFromLoop = nil
                    if updated == existing { continue }
                }
                byID[dose.id] = updated
                changed = true
                // Dose nouvelle ou changée, datée d'avant le dernier export (bolus noté en retard) : elle n'y est pas,
                // la date couverte recule pour qu'elle ne puisse pas être supprimée sans un nouvel export.
                if let exported = content.exportedThrough, updated.date <= exported {
                    content.exportedThrough = updated.date.addingTimeInterval(-1)
                }
            }
            // Une minute de marge au début de la fenêtre : une dose à cheval peut y être coupée ou absente.
            for (id, entry) in byID where !seen.contains(id) && entry.removedFromLoop == nil
                && entry.date >= windowStart.addingTimeInterval(60) && entry.date <= now {
                byID[id]?.removedFromLoop = now
                changed = true
            }
            guard changed else { return false }
            content.entries = byID.values.sorted { $0.date < $1.date }
            save(content)
            return true
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: self) }
        return changed
    }

    /// Export terminé (fichier partagé ou enregistré) : tout jusqu'à `through` est couvert.
    public func markExported(through: Date) {
        lock.withLock {
            var content = load()
            content.exportedThrough = max(content.exportedThrough ?? .distantPast, through)
            save(content)
        }
    }

    public enum PurgeError: Error, Equatable {
        /// Rien n'a encore été exporté, ou la date choisie dépasse le dernier export.
        case notExported
    }

    /// Supprime doses et actions d'avant `cutoff`, seulement si un export les couvre. Renvoie le nombre de lignes
    /// retirées.
    public func purge(before cutoff: Date) throws -> Int {
        let removed: Int = try lock.withLock {
            var content = load()
            guard let exported = content.exportedThrough, cutoff <= exported else { throw PurgeError.notExported }
            let kept = content.entries.filter { $0.date >= cutoff }
            let count = content.entries.count - kept.count
            if count > 0 {
                content.entries = kept
                save(content)
            }
            return count
        }
        return removed + actions.remove(before: cutoff)
    }

    /// Appelé verrou pris. Fichier présent mais illisible (version plus récente de Loop, fichier abîmé) : mis de côté
    /// sous un autre nom, jamais écrasé, et le journal repart vide.
    private func load() -> FileContent {
        if let cache { return cache }
        var content = FileContent(entries: [], exportedThrough: nil)
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: fileURL) else {
                // Pas lisible pour l'instant (fichier protégé tant que l'iPhone n'a pas été déverrouillé) : ni mis de
                // côté, ni gardé en mémoire, ni écrit ; nouvel essai au prochain accès.
                saveError = UnreadableFile.Failure(path: fileURL.path)
                return content
            }
            if let decoded = try? decoder.decode(FileContent.self, from: data) {
                content = decoded
            } else if !UnreadableFile.setAside(fileURL) {
                saveError = UnreadableFile.Failure(path: fileURL.path)
                return content
            }
        }
        cache = content
        return content
    }

    /// Appelé verrou pris.
    private func save(_ content: FileContent) {
        // Fichier illisible pas encore mis de côté : jamais écrasé.
        guard cache != nil || fileURL == nil else { return }
        cache = content
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(content).write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error
        }
    }
}

/// Fichier de journal illisible : renommé « <nom>.illisible-<date>.json » à côté, pour ne jamais perdre l'historique.
enum UnreadableFile {
    struct Failure: Error, CustomStringConvertible {
        let path: String
        var description: String { "Fichier illisible, pas encore mis de côté : \(path)" }
    }

    static func setAside(_ url: URL, now: Date = Date()) -> Bool {
        let stamp = Int(now.timeIntervalSince1970)
        let target = url.deletingPathExtension().appendingPathExtension("illisible-\(stamp).json")
        return (try? FileManager.default.moveItem(at: url, to: target)) != nil
    }
}

// MARK: - Lignes de l'onglet Log

/// Une ligne de l'onglet Log : dose réelle, ou action de la boucle (proposée, validée, simulée…).
public struct InsulinLogRow: Equatable, Sendable, Identifiable {
    public enum Category: String, Sendable, CaseIterable {
        case bolus, basal
    }

    /// Ce qui est vraiment arrivé (01/12/2026), affiché à droite de la ligne.
    public enum Delivery: String, Sendable {
        /// ✅ Délivrée par la pompe.
        case injected
        /// ✅ Basale (temporaire, coupure, programmée) mise en place par la pompe : rien n'est « injecté » à 0 U/h (04/12/2026).
        case applied
        /// 🖊 Faite au stylo ou au PDM, notée dans Loop.
        case declared
        /// ⚠️ La pompe n'a pas confirmé : peut-être injectée.
        case uncertain
        /// ❌ Rien n'est parti (proposition, refus, expiration, retenue, correction calculée, simulation).
        case notSent
        /// Décision sans dose propre (validation, arrêt de repas) : la dose envoyée a sa propre ligne.
        case none

        public var label: String? {
            switch self {
            case .injected: return "✅ Injecté"
            case .applied: return "✅ Appliqué"
            case .declared: return "🖊 Déclaré"
            case .uncertain: return "⚠️ Peut-être injecté"
            case .notSent: return "❌ Pas envoyé"
            case .none: return nil
            }
        }
    }

    public var id: String
    public var date: Date
    public var category: Category
    /// « Déclaré », « Envoyé par Loop », « Proposé par Loop », « Simulation »…
    public var origin: String
    public var summary: String
    public var units: Double?
    public var rate: Double?
    public var durationMinutes: Int?
    public var glucose: Double?
    public var mode: LoopMode?
    public var simulated: Bool
    public var detail: String
    /// Dose réelle (et pas une action de la boucle).
    public var isRealDose: Bool
    /// Bolus jamais entré dans le corps par la pompe pilotée par Loop : déclaré (stylo, PDM, mode PDM) ou envoyé au
    /// simulateur de pompe, et toujours dans Loop. Identifiant de la dose (`InsulinLogEntry.id`), seule prise pour
    /// une suppression ; nil pour tout le reste, dont les bolus délivrés par la vraie pompe.
    public var removableBolusID: String? = nil
    public var delivery: Delivery = .none

    /// Durée pendant laquelle un bolus noté par erreur peut être supprimé : celle sur laquelle le journal repère une
    /// dose effacée dans Loop (fenêtre de 20 h de `GhostConnector.updateInsulinLog`), pour que la ligne soit marquée.
    public static let bolusDeletionWindow: TimeInterval = 20 * 3600

    /// Identifiant de la dose à supprimer si cette ligne est un bolus supprimable de moins de 20 h ; nil sinon.
    public func deletableBolusID(now: Date) -> String? {
        guard let id = removableBolusID, date <= now, now.timeIntervalSince(date) < Self.bolusDeletionWindow else { return nil }
        return id
    }

    public static func make(entries: [InsulinLogEntry], actions: [LoopAction], timeZone: TimeZone = .current) -> [InsulinLogRow] {
        let doses = entries.map { e in
            InsulinLogRow(id: "dose-" + e.id, date: e.date, category: e.kind == .bolus ? .bolus : .basal,
                          origin: e.origin, summary: e.summary, units: e.units,
                          rate: e.kind == .suspend ? 0 : e.rate,
                          durationMinutes: e.end.map { Int(($0.timeIntervalSince(e.date) / 60).rounded()) },
                          glucose: nil, mode: nil, simulated: e.simulator == true,
                          detail: e.removedFromLoop.map { "Effacée dans Loop le " + LoopActionsDate.dayTime($0, timeZone) } ?? "",
                          isRealDose: true,
                          removableBolusID: e.kind == .bolus && e.removedFromLoop == nil
                              && (e.declared || e.simulator == true) ? e.id : nil,
                          delivery: e.declared ? .declared : (e.injected ? (e.kind == .bolus ? .injected : .applied) : .notSent))
        }
        let loopActions = actions.map { a in
            InsulinLogRow(id: "action-" + a.id.uuidString, date: a.date,
                          category: [.basalProposed, .basalApplied, .basalCancelled].contains(a.kind) ? .basal : .bolus,
                          origin: a.simulated ? "Simulation" : origin(of: a.kind), summary: a.summary, units: a.units,
                          rate: a.rate, durationMinutes: a.duration.map { Int(($0 / 60).rounded()) },
                          glucose: a.glucose, mode: a.mode, simulated: a.simulated, detail: a.reason, isRealDose: false,
                          delivery: a.simulated ? .notSent : delivery(of: a.kind))
        }
        return (doses + loopActions).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }

    /// Une action de la boucle a-t-elle fait partir de l'insuline ? (la dose partie a, elle, sa propre ligne)
    static func delivery(of kind: LoopAction.Kind) -> Delivery {
        switch kind {
        case .bolusRefused, .bolusExpired, .bolusWithdrawn, .bolusFailed, .blocked, .mealProposed, .validationNeeded,
             .basalProposed, .mealReduced:
            return .notSent
        case .correction:
            return AutomaticBolus.allowed ? .none : .notSent
        case .bolusUncertain:
            return .uncertain
        case .bolusValidated, .basalApplied, .basalCancelled, .mealStopped, .mealDose, .preBolus:
            return .none
        }
    }

    /// Qui est à l'origine d'une action de la boucle.
    static func origin(of kind: LoopAction.Kind) -> String {
        switch kind {
        case .mealProposed, .validationNeeded, .basalProposed: return "Proposé par Loop"
        case .bolusValidated: return "Validé"
        case .bolusRefused: return "Refusé"
        case .bolusExpired, .bolusWithdrawn, .basalCancelled, .mealStopped, .blocked, .mealReduced: return "Loop"
        case .bolusFailed, .bolusUncertain: return "Envoi par Loop"
        case .correction, .mealDose, .preBolus, .basalApplied: return "Loop"
        }
    }
}

enum LoopActionsDate {
    static func dayTime(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Export CSV

/// CSV pour Excel ou Numbers en français : séparateur « ; », virgule décimale, UTF-8 avec BOM.
public enum InsulinLogCSV {
    public static let header = ["Date", "Heure", "Type", "Origine", "Événement", "Unités (U)", "Débit (U/h)",
                                "Durée (min)", "Glycémie (mg/dL)", "Mode", "Simulation", "Détail"]

    public static func make(rows: [InsulinLogRow], timeZone: TimeZone = .current) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "fr_FR")
        day.timeZone = timeZone
        day.dateFormat = "dd/MM/yyyy"
        let time = DateFormatter()
        time.locale = Locale(identifier: "fr_FR")
        time.timeZone = timeZone
        time.dateFormat = "HH:mm"
        var lines = [header.map(field).joined(separator: ";")]
        for row in rows {
            let values: [String] = [
                day.string(from: row.date), time.string(from: row.date),
                row.category == .bolus ? "Bolus" : "Basale", row.origin, row.summary,
                row.units.map { decimal($0, 2) } ?? "", row.rate.map { decimal($0, 3) } ?? "",
                row.durationMinutes.map(String.init) ?? "", row.glucose.map { String(Int($0.rounded())) } ?? "",
                row.mode?.title ?? "", row.simulated ? "oui" : "non", row.detail,
            ]
            lines.append(values.map(field).joined(separator: ";"))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Nom du fichier : « Log-insuline-2026-11-05.csv ».
    public static func fileName(now: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "Log-insuline-\(formatter.string(from: now)).csv"
    }

    static func decimal(_ value: Double, _ digits: Int) -> String {
        guard value.isFinite else { return "" }
        return LoopActions.number(value, digits: digits)
    }

    static func field(_ text: String) -> String {
        guard text.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

// MARK: - Écran principal : basale en cours et dernier bolus

public struct InsulinStatus: Equatable, Sendable {
    /// « Basale 0,9 U/h (programmée) », « Basale coupée jusqu'à 14:30 (déclarée) »…
    public var basal: String
    /// « Dernier bolus 10 U à 08:09 », « Dernier bolus 2 U hier à 20:15 », ou « Aucun bolus noté ».
    public var lastBolus: String

    /// - Parameters:
    ///   - scheduledRate: basale programmée à `now` (réglages de Loop) ; nil si inconnue.
    ///   - cut: coupure déclarée ou commandée en cours (bandeau du mode).
    ///   - running: basale temporaire ou coupure réelle en cours (journal).
    public static func make(scheduledRate: Double?, cut: BasalCut?, running: InsulinLogEntry?, lastBolus: InsulinLogEntry?,
                            now: Date, timeZone: TimeZone = .current) -> InsulinStatus {
        let basal: String
        if let cut, cut.isActive(now: now) {
            basal = "Basale coupée" + (cut.plannedEnd.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? " jusqu'à reprise")
        } else if let running, running.kind == .suspend {
            basal = "Basale coupée" + (running.end.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? "")
        } else if let running, let rate = running.rate, rate.isFinite {
            basal = "Basale \(LoopActions.number(rate)) U/h (temporaire" + (running.end.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? "") + ")"
        } else if let scheduledRate, scheduledRate.isFinite {
            basal = "Basale \(LoopActions.number(scheduledRate)) U/h (programmée)"
        } else {
            basal = "Basale inconnue"
        }
        guard let lastBolus, let units = lastBolus.units else {
            return InsulinStatus(basal: basal, lastBolus: "Aucun bolus noté")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day: String
        if calendar.isDate(lastBolus.date, inSameDayAs: now) {
            day = ""
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(lastBolus.date, inSameDayAs: yesterday) {
            day = "hier "
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "fr_FR")
            formatter.timeZone = timeZone
            formatter.dateFormat = "dd/MM"
            day = "le \(formatter.string(from: lastBolus.date)) "
        }
        return InsulinStatus(basal: basal,
                             lastBolus: "Dernier bolus \(LoopActions.number(units)) U \(day)à \(LoopActions.time(lastBolus.date, timeZone))")
    }
}
