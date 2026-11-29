import Foundation

// Journal des actions de la boucle (semi-fermée et fermée) : chaque injection, dose proposée, dose réduite ou
// bloquée, repas arrêté, validation demandée et changement de basale, avec l'heure, le mode et la raison. Chaque
// action est aussi annoncée à l'écran par Loop, puis reprise dans le débrief du soir. Simulée ou réelle, elle
// s'écrit de la même façon : seul `simulated` change.

/// Une action de la boucle, telle qu'annoncée et journalisée.
public struct LoopAction: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case correction, mealDose, preBolus, mealProposed, mealReduced, validationNeeded, mealStopped, blocked
        case basalProposed, basalApplied, basalCancelled
        /// Dose proposée à valider (`BolusProposals`) : validée et faite au PDM, refusée, ou expirée sans réponse.
        case bolusValidated, bolusRefused, bolusExpired
        /// Dose proposée retirée par Loop (verrou, mode changé, bolus réel noté, plus nécessaire).
        case bolusWithdrawn
        /// Dose validée que la pompe n'a pas reçue (erreur de Loop ou de la pompe).
        case bolusFailed
        /// Dose validée dont la pompe n'a pas confirmé la réception : peut-être injectée, ne rien refaire.
        case bolusUncertain
    }

    public var id = UUID()
    public var date: Date
    public var kind: Kind
    /// Mode de boucle au moment de l'action ; nil : inconnu.
    public var mode: LoopMode?
    /// Rien n'a été envoyé à la pompe.
    public var simulated: Bool
    /// Unités injectées, proposées, retirées ou bloquées selon le type.
    public var units: Double?
    /// Basale : débit en U/h (0 = coupure) et durée en secondes.
    public var rate: Double?
    public var duration: TimeInterval?
    public var glucose: Double?
    public var insulinOnBoard: Double?
    /// Raison en français, complète.
    public var reason: String
    public var algorithmVersion: String?

    public init(date: Date, kind: Kind, mode: LoopMode?, simulated: Bool, units: Double? = nil, rate: Double? = nil,
                duration: TimeInterval? = nil, glucose: Double? = nil, insulinOnBoard: Double? = nil, reason: String,
                algorithmVersion: String? = nil) {
        self.date = date
        self.kind = kind
        self.mode = mode
        self.simulated = simulated
        self.units = units
        self.rate = rate
        self.duration = duration
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
        self.reason = reason
        self.algorithmVersion = algorithmVersion
    }

    /// « Correction de 0,4 U », « Coupure de basale 30 min »…
    public var summary: String {
        let u = units.map(LoopActions.number) ?? "?"
        switch kind {
        case .correction: return AutomaticBolus.allowed ? "Correction de \(u) U" : "Correction calculée de \(u) U (non envoyée)"
        case .mealDose: return "Dose de repas de \(u) U"
        case .preBolus: return "Pré-bolus de \(u) U"
        case .mealProposed: return "Dose de repas proposée : \(u) U"
        case .mealReduced: return "Dose de repas réduite de \(u) U"
        case .validationNeeded: return "Correction de \(u) U à valider"
        case .mealStopped: return "Repas arrêté"
        case .bolusValidated: return simulated ? "Dose de \(u) U validée (simulation, rien d'injecté)"
                                               : "Dose de \(u) U validée et faite"
        case .bolusRefused: return "Dose de \(u) U refusée"
        case .bolusExpired: return "Dose de \(u) U expirée sans réponse"
        case .bolusWithdrawn: return "Dose de \(u) U retirée"
        case .bolusFailed: return "Dose de \(u) U non envoyée"
        case .bolusUncertain: return "Dose de \(u) U peut-être injectée"
        case .blocked: return units.map { "Correction de \(LoopActions.number($0)) U bloquée" } ?? "Doses automatiques bloquées"
        case .basalProposed, .basalApplied, .basalCancelled:
            let what = rate.map { $0 <= 0.0001 ? "Coupure de basale" : "Basale à \(LoopActions.number($0)) U/h" } ?? "Basale"
            let length = duration.map { " pendant \(Int(($0 / 60).rounded())) min" } ?? ""
            switch kind {
            case .basalProposed: return "\(what)\(length) proposée"
            case .basalApplied: return "\(what)\(length) appliquée"
            default: return "\(what) arrêtée"
            }
        }
    }

    /// Titre de la notification : « Simulation · Correction de 0,4 U ».
    public var title: String { (simulated ? "Simulation · " : "") + summary }

    /// Corps de la notification : heure, glycémie, insuline active, raison.
    public func body(timeZone: TimeZone = .current) -> String {
        var parts = [LoopActions.time(date, timeZone)]
        if let glucose, glucose.isFinite { parts.append("glycémie \(LoopActions.number(glucose, digits: 0)) mg/dL") }
        if let insulinOnBoard, insulinOnBoard.isFinite { parts.append("insuline active \(LoopActions.number(insulinOnBoard)) U") }
        var text = parts.joined(separator: " · ") + ". " + reason
        if simulated && ![.basalProposed, .basalApplied, .basalCancelled].contains(kind) {
            text += ". Rien n'a été envoyé à la pompe."
        }
        return text
    }

    /// Doit sonner : blocages, arrêts, validations ; en réel, tout. Les injections simulées s'affichent sans son.
    public var hasSound: Bool {
        !simulated || [.validationNeeded, .mealStopped, .blocked].contains(kind)
    }
}

public extension SafetyLock {
    /// Le verrou en clair.
    var label: String {
        switch self {
        case .lowGlucose: return "glycémie sous 120"
        case .lowPrediction: return "glycémie prévue sous 90"
        case .falling: return "glycémie en baisse rapide"
        case .highIOB: return "insuline active élevée"
        case .staleGlucose: return "mesure trop ancienne"
        case .unreliableSensor: return "capteur peu fiable"
        case .pumpUncertain: return "pompe incertaine"
        case .activity: return "activité physique"
        case .night: return "nuit (0 h – 6 h)"
        case .alcohol: return "alcool (12 h)"
        }
    }
}

public enum LoopActions {
    /// Un blocage par la même cause n'est annoncé qu'une fois par 30 min.
    public static let blockedRepeat: TimeInterval = 30 * 60

    /// Actions d'une décision du moteur, comparée à la précédente (pour ne noter que ce qui change : nouvelle
    /// validation, nouveau blocage). `recentActions` : actions déjà notées, pour espacer les blocages.
    public static func derive(_ decision: GhostDecision, previous: GhostDecision?, mode: LoopMode, simulated: Bool,
                              recentActions: [LoopAction] = []) -> [LoopAction] {
        guard mode != .open, !decision.reconstructed else { return [] }
        func action(_ kind: LoopAction.Kind, _ units: Double?, _ reason: String) -> LoopAction {
            LoopAction(date: decision.date, kind: kind, mode: mode, simulated: simulated, units: units,
                       glucose: decision.glucose, insulinOnBoard: decision.insulinOnBoard, reason: reason,
                       algorithmVersion: decision.algorithmVersion)
        }
        var actions: [LoopAction] = []
        if decision.correctionUnits > 0 {
            actions.append(action(.correction, decision.correctionUnits, decision.reason))
        }
        if decision.mealUnits > 0 {
            let preBolus = decision.episode.map { $0.anticipated && $0.riseConfirmedAt == nil } ?? false
            actions.append(action(preBolus ? .preBolus : .mealDose, decision.mealUnits, decision.reason))
        }
        if decision.proposedMealUnits > 0 {
            actions.append(action(.mealProposed, decision.proposedMealUnits, decision.reason))
        }
        if let capped = decision.cappedMealUnits, capped > 0 {
            actions.append(action(.mealReduced, capped, "Plafond de 2 U par boucle (correction et repas) ; " + decision.reason))
        }
        if decision.needsValidation && previous?.needsValidation != true {
            actions.append(action(.validationNeeded, nil, decision.reason))
        }
        if let alert = decision.alert {
            actions.append(action(.mealStopped, nil, "Alerte repas : \(alert.label) ; " + decision.reason))
        }
        // Blocage : seulement si les verrous ont empêché une correction, et pas déjà annoncé pour ces verrous
        // depuis 30 min.
        if let blocked = decision.blockedCorrectionUnits, blocked > 0, !decision.locks.isEmpty {
            let causes = decision.locks.map(\.label).joined(separator: ", ")
            let reason = "Verrous : \(causes)"
            let alreadyTold = recentActions.contains {
                $0.kind == .blocked && $0.reason == reason && decision.date.timeIntervalSince($0.date) < blockedRepeat
                    && decision.date >= $0.date
            }
            if !alreadyTold {
                actions.append(action(.blocked, blocked, reason))
            }
        }
        return actions
    }

    static func number(_ value: Double) -> String { number(value, digits: 2) }

    static func number(_ value: Double, digits: Int) -> String {
        let text = String(format: "%.\(digits)f", value)
        guard digits > 0 else { return text }
        return text.replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

public extension MealAlert {
    /// L'alerte en clair.
    var label: String {
        switch self {
        case .falling: return "glycémie en baisse"
        case .riseStalled: return "montée arrêtée"
        case .riseTooStrong: return "montée trop forte"
        case .unusualTime: return "montée hors des heures habituelles"
        case .noRiseAtUsualTime: return "pas de montée à l'heure habituelle"
        }
    }
}

/// Fichier des actions (`<App Group>/Library/Application Support/LoopV4/actions.json`), gardé sans limite de durée :
/// rien n'en sort sans export préalable (onglet Log, `InsulinLog.purge`). Écrit par Loop seulement ; lu par le
/// débrief, l'onglet Fantôme et l'onglet Log. Accès protégé par un verrou : les deux files de Loop
/// (fantôme et propositions de basale) y écrivent.
public final class LoopActionLog: @unchecked Sendable {
    public static let shared = LoopActionLog(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("actions.json"))

    public let fileURL: URL?
    private let lock = NSLock()
    private var cache: [LoopAction]?
    private var saveError: Error?

    /// Dernière erreur d'écriture (journal de Loop).
    public var lastSaveError: Error? { lock.withLock { saveError } }

    /// `fileURL` nil : en mémoire seulement (tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    public var all: [LoopAction] {
        lock.withLock { load() }
    }

    /// Actions du jour local contenant `day`.
    public func actions(onDayOf day: Date, timeZone: TimeZone = .current) -> [LoopAction] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return all.filter { $0.date >= start && $0.date < end }.sorted { $0.date < $1.date }
    }

    public func append(_ actions: [LoopAction], now: Date = Date()) {
        guard !actions.isEmpty else { return }
        lock.withLock {
            save(load() + actions)
        }
    }

    /// Retire les actions d'avant `cutoff` ; renvoie leur nombre. Réservé à `InsulinLog.purge`, qui vérifie l'export.
    @discardableResult
    func remove(before cutoff: Date) -> Int {
        lock.withLock {
            let list = load()
            let kept = list.filter { $0.date >= cutoff }
            guard kept.count != list.count else { return 0 }
            save(kept)
            return list.count - kept.count
        }
    }

    /// Appelé verrou pris.
    private func save(_ list: [LoopAction]) {
        // Fichier illisible pas encore mis de côté : jamais écrasé.
        guard cache != nil || fileURL == nil else { return }
        cache = list
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(list).write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error
        }
    }

    /// Fichier présent mais illisible : mis de côté sous un autre nom, jamais écrasé (voir `InsulinLog`).
    private func load() -> [LoopAction] {
        if let cache { return cache }
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            cache = []
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL) else {
            // Pas lisible pour l'instant (iPhone pas encore déverrouillé) : ni mis de côté, ni écrit.
            saveError = UnreadableFile.Failure(path: fileURL.path)
            return []
        }
        if let list = try? decoder.decode([LoopAction].self, from: data) {
            cache = list
            return list
        }
        guard UnreadableFile.setAside(fileURL) else {
            saveError = UnreadableFile.Failure(path: fileURL.path)
            return []
        }
        cache = []
        return []
    }
}
