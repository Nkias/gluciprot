import Foundation

// Basale temporaire proposée par Loop (tâche 7) : jamais envoyée d'elle-même. Elle devient une notification
// « Appliquer » / « Refuser » ; seule l'app Loop envoie, et seulement après « Appliquer ».
// Ici : la logique pure (faut-il proposer, peut-on encore appliquer) et le journal des propositions.

/// Une proposition de basale temporaire, telle que notifiée.
public struct TempBasalProposal: Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    /// U/h proposés (0 = coupure).
    public var rate: Double
    /// Basale programmée de référence (U/h) : au-dessus, c'est une hausse.
    public var scheduled: Double
    /// Durée de la basale temporaire, en secondes.
    public var duration: TimeInterval
    /// Glycémie au moment de la proposition (mg/dL), nil si inconnue ou trop ancienne.
    public var glucose: Double?
    /// « en baisse », « stable »… nil si inconnue.
    public var trend: String?
    /// Débit délivré au moment de la proposition (U/h) ; nil si inconnu (la programmée sert alors de référence).
    /// Facultatif : absent des anciennes entrées du journal.
    public var current: Double?
    /// Verrous réels actifs au moment de la notification (pour savoir si un verrou « apparaît » ensuite).
    /// Facultatif : absent des anciennes entrées du journal (compté comme aucun verrou).
    public var locks: [SafetyLock]?
    /// Pompe simulée dans Loop (le PDM pilote la vraie pompe) : « Appliquer » note seulement qu'André l'a fait sur
    /// le PDM, rien n'est envoyé. Facultatif : absent des anciennes entrées (vraie pompe).
    public var pumpSimulated: Bool?

    public init(id: UUID = UUID(), date: Date, rate: Double, scheduled: Double,
                duration: TimeInterval = ProposalPolicy.duration, glucose: Double?, trend: String?,
                current: Double? = nil, locks: [SafetyLock]? = nil, pumpSimulated: Bool? = nil) {
        self.id = id
        self.date = date
        self.rate = rate
        self.scheduled = scheduled
        self.duration = duration
        self.glucose = glucose
        self.trend = trend
        self.current = current
        self.locks = locks
        self.pumpSimulated = pumpSimulated
    }

    /// Pompe simulée : la proposition est une déclaration (« à faire sur le PDM »), jamais un envoi.
    public var isDeclaration: Bool { pumpSimulated == true }

    /// Hausse au-dessus de la programmée (règles de nuit, verrous, minuit). Valeurs incohérentes : comptées
    /// comme une hausse (le plus prudent).
    public var isRaise: Bool {
        !(rate.isFinite && scheduled.isFinite) || rate > scheduled
    }

    /// Plus d'insuline que ce qui est délivré maintenant (hausse, ou reprise de la basale après une coupure) :
    /// sans son, déverrouillage exigé. Référence : débit en cours, à défaut la programmée.
    public var increasesDelivery: Bool {
        let reference = current.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? scheduled
        guard rate.isFinite, reference.isFinite else { return true }
        return isRaise || rate > reference + 1e-9
    }

    /// Titre de la notification, d'après le changement réel par rapport au débit en cours.
    public var title: String {
        if rate.isFinite, rate <= 0 { return "Couper la basale ?" }
        if isRaise { return "Augmenter la basale ?" }
        if increasesDelivery {
            // Retour à la programmée (après une coupure ou une baisse) : c'est la basale de la pompe.
            return abs(rate - scheduled) < ProposalPolicy.minimumDifference ? "Reprendre la basale ?" : "Augmenter la basale ?"
        }
        return "Baisser la basale ?"
    }

    public var message: String {
        let text = ProposalPolicy.message(rate: rate, duration: duration, glucose: glucose, trend: trend)
        return isDeclaration ? ProposalPolicy.simulatedPumpPrefix + text : text
    }
}

public enum ProposalPolicy {
    /// Durée de vie d'une proposition : au-delà, « Appliquer » n'envoie plus rien.
    public static let lifetime: TimeInterval = 600
    /// Durée de la basale temporaire appliquée.
    public static let duration: TimeInterval = 30 * 60
    /// Écart minimal avec la basale en cours pour proposer.
    public static let minimumDifference = 0.1
    /// Une hausse validée s'arrête au plus tard à minuit ; s'il reste moins de 10 min, elle est refusée.
    public static let minimumRaiseBeforeMidnight: TimeInterval = 10 * 60
    /// Même proposition : pas de répétition avant 15 min.
    static let repeatInterval: TimeInterval = 15 * 60
    /// Fatigue des alertes (revue finale, I1) : au plus une notification de proposition par 30 min, sauf si le
    /// sens change (plus ↔ moins d'insuline) ou si un verrou réel apparaît.
    public static let notificationInterval: TimeInterval = 30 * 60
    /// Une nouvelle baisse n'est notifiée que si elle diffère d'au moins 0,3 U/h de la dernière baisse notifiée.
    public static let lowerRenotifyDifference = 0.3
    /// Une baisse ou une coupure sonne la nuit (0 h – 6 h) ou si la glycémie prévue passe sous 80 mg/dL ;
    /// sinon elle est silencieuse.
    public static let soundPredictionLimit = 80.0
    /// Tolérance d'arrondi des débits.
    private static let epsilon = 1e-9
    /// Début du texte d'une proposition quand la pompe de Loop est simulée.
    public static let simulatedPumpPrefix = "Pompe simulée : à faire sur le PDM. "

    /// Pompe simulée (le PDM pilote la vraie pompe) : seules les BAISSES et COUPURES sont proposées. Une hausse
    /// faite sur le PDM ne serait ni comptée dans l'insuline active ni arrêtée quand un verrou apparaît : jamais
    /// proposée, ni la reprise de la basale après une coupure. Référence : débit en cours, à défaut la programmée.
    public static func simulatedPumpAllows(rate: Double, scheduled: Double, current: Double?) -> Bool {
        guard rate.isFinite, rate >= 0, scheduled.isFinite, scheduled >= 0 else { return false }
        let reference = current.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? scheduled
        return rate <= scheduled + epsilon && rate < reference - epsilon
    }

    /// Pompe simulée, « Appliquer » touché et vérifications passées : notification de confirmation.
    public static func declarationConfirmation(_ proposal: TempBasalProposal, duration: TimeInterval) -> (title: String, body: String) {
        let minutes = SafeNumbers.text(duration / 60)
        return ("Noté : à faire sur le PDM",
                "\(formatRate(proposal.rate)) U/h pendant \(minutes) min, à régler sur le PDM. Loop n'envoie rien (pompe simulée).")
    }

    /// Faut-il notifier cette basale recommandée par Loop ?
    /// - `current` : débit en cours (basale temporaire, ou programmée) ; nil si inconnu → la programmée.
    /// - `lastProposal` : dernière proposition notifiée.
    public static func shouldPropose(current: Double?, recommended: Double, scheduled: Double,
                                     lastProposal: (date: Date, rate: Double)?, now: Date) -> Bool {
        guard recommended.isFinite, recommended >= 0, scheduled.isFinite, scheduled >= 0 else { return false }
        let reference: Double
        if let current, current.isFinite, current >= 0 {
            reference = current
        } else {
            reference = scheduled
        }
        // Écart trop faible avec ce qui tourne déjà : rien à proposer.
        guard abs(recommended - reference) >= minimumDifference - epsilon else { return false }
        // La même proposition depuis moins de 15 min : pas de répétition.
        if let last = lastProposal,
           now.timeIntervalSince(last.date) < repeatInterval,
           abs(last.rate - recommended) < minimumDifference - epsilon {
            return false
        }
        return true
    }

    /// Faut-il NOTIFIER cette proposition (déjà jugée utile par `shouldPropose`), vu la dernière notifiée ?
    /// - toujours si rien n'a été notifié, si le sens change (plus ↔ moins d'insuline que le débit en cours), ou
    ///   si un verrou réel actif maintenant ne l'était pas à la dernière notification ;
    /// - sinon jamais moins de 30 min après la précédente (horloge revenue en arrière : délai compté écoulé) ;
    /// - et une baisse seulement si elle diffère d'au moins 0,3 U/h de la dernière notifiée.
    /// Une proposition non notifiée n'est pas notée : « Appliquer » ne peut viser que la dernière notifiée.
    public static func shouldNotify(_ proposal: TempBasalProposal, lastNotified last: TempBasalProposal?,
                                    now: Date) -> Bool {
        guard let last else { return true }
        if proposal.increasesDelivery != last.increasesDelivery { return true }
        let previousLocks = Set(last.locks ?? [])
        if !Set(proposal.locks ?? []).isSubset(of: previousLocks) { return true }
        let age = now.timeIntervalSince(last.date)
        if age >= 0 && age < notificationInterval { return false }
        if !proposal.increasesDelivery {
            guard proposal.rate.isFinite, last.rate.isFinite else { return true }
            return abs(proposal.rate - last.rate) >= lowerRenotifyDifference - epsilon
        }
        return true
    }

    /// Son de la notification : jamais pour plus d'insuline (hausse, reprise) ; pour une baisse ou une coupure,
    /// seulement la nuit (0 h – 6 h) ou si la plus basse glycémie prévue par Loop est sous 80 mg/dL (prévision
    /// inconnue : son, dans le doute). Sans son, la notification reste au niveau normal (`.active`).
    public static func notificationHasSound(_ proposal: TempBasalProposal, predictedMinimum: Double?, now: Date,
                                            timeZone: TimeZone) -> Bool {
        if proposal.increasesDelivery { return false }
        if NightWindow.contains(now, timeZone: timeZone) { return true }
        guard let minimum = predictedMinimum, minimum.isFinite else { return true }
        return minimum < soundPredictionLimit
    }

    /// Plus basse glycémie de la prévision de Loop (valeurs finies), nil si aucune.
    public static func predictedMinimum(_ predicted: [GlucosePoint]) -> Double? {
        predicted.map(\.mgdl).filter(\.isFinite).min()
    }

    /// La nuit (0 h – 6 h), seules la baisse et la coupure sont proposées.
    public static func allowedAtNight(rate: Double, scheduled: Double) -> Bool {
        rate.isFinite && scheduled.isFinite && rate <= scheduled + epsilon
    }

    /// Proposition permise : une baisse ou une coupure l'est toujours ; une hausse jamais la nuit, ni avec un
    /// verrou actif (V1 à V10).
    public static func isAllowed(rate: Double, scheduled: Double, date: Date, timeZone: TimeZone,
                                 locks: LiveLocks) -> Bool {
        if allowedAtNight(rate: rate, scheduled: scheduled) { return true }
        guard rate.isFinite, scheduled.isFinite else { return false }
        return !NightWindow.contains(date, timeZone: timeZone) && locks.isEmpty
    }

    /// Expirée au bout de `lifetime` ; date future (horloge revenue en arrière) : expirée, dans le doute.
    public static func isExpired(createdAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return !(age >= 0 && age < lifetime)
    }

    /// Verdict au moment d'« Appliquer ».
    public enum ApplyVerdict: Equatable {
        case allowed
        /// Expirée, remplacée, déjà traitée, incohérente, ou hausse la nuit.
        case expired
        /// Plus d'insuline et verrou réel actif, ou données réelles indisponibles : texte du verrou.
        case locked(String)
    }

    /// Données réelles absentes ou trop anciennes au moment d'« Appliquer » : refus, dans le doute.
    public static let unavailableLocksText = "données de Loop indisponibles ou de plus de 10 min"

    /// Plus d'insuline qu'à l'instant d'« Appliquer » ? `deliveringNow` : débit que la pompe délivre maintenant
    /// (basale temporaire active, sinon programmée ; suspendue = 0), relu au moment du tap, jamais celui de la
    /// proposition. Illisible : tout débit > 0 compte comme une hausse. Une coupure (exactement 0) n'en est jamais une.
    public static func increasesDeliveryNow(_ proposal: TempBasalProposal, deliveringNow: Double?) -> Bool {
        guard proposal.rate.isFinite else { return true }
        if proposal.rate == 0 { return false }
        if proposal.isRaise { return true }
        guard let deliveringNow, deliveringNow.isFinite, deliveringNow >= 0 else { return true }
        return proposal.rate > deliveringNow + epsilon
    }

    /// Vérification au moment d'« Appliquer » : la dernière proposition, pas encore traitée, pas expirée ; pour
    /// une hausse, pas la nuit ; et pour plus d'insuline que le débit délivré maintenant (`deliveringNow`, voir
    /// `increasesDeliveryNow`), aucun verrou réel revérifié à l'instant (`locks`, nil si l'entrée réelle est
    /// indisponible : refus). Une coupure n'est jamais bloquée par un verrou.
    public static func applyVerdict(_ proposal: TempBasalProposal, latest: TempBasalProposal?, answered: Bool,
                                    now: Date, timeZone: TimeZone, deliveringNow: Double?,
                                    locks: LiveLocks?) -> ApplyVerdict {
        guard let latest, latest.id == proposal.id, !answered else { return .expired }
        guard !isExpired(createdAt: proposal.date, now: now) else { return .expired }
        guard proposal.rate.isFinite, proposal.rate >= 0, proposal.duration > 0 else { return .expired }
        if proposal.isRaise && NightWindow.contains(now, timeZone: timeZone) { return .expired }
        if increasesDeliveryNow(proposal, deliveringNow: deliveringNow) {
            guard let locks else { return .locked(unavailableLocksText) }
            if !locks.isEmpty { return .locked(describe(locks)) }
        }
        return .allowed
    }

    public static func canApply(_ proposal: TempBasalProposal, latest: TempBasalProposal?, answered: Bool,
                                now: Date, timeZone: TimeZone, deliveringNow: Double?, locks: LiveLocks?) -> Bool {
        applyVerdict(proposal, latest: latest, answered: answered, now: now, timeZone: timeZone,
                     deliveringNow: deliveringNow, locks: locks) == .allowed
    }

    /// Durée réellement envoyée au moment d'« Appliquer » : une hausse (au-dessus de la programmée) se termine
    /// au plus tard à 0 h (début de la nuit), en minutes entières ; nil s'il reste moins de 10 min avant minuit,
    /// ou si c'est déjà la nuit. Une baisse, une coupure ou une reprise de la programmée gardent leur durée.
    public static func applyDuration(for proposal: TempBasalProposal, now: Date, timeZone: TimeZone) -> TimeInterval? {
        guard proposal.duration.isFinite, proposal.duration > 0 else { return nil }
        guard proposal.isRaise else { return proposal.duration }
        guard !NightWindow.contains(now, timeZone: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
        let remaining = (midnight.timeIntervalSince(now) / 60).rounded(.down) * 60
        guard remaining >= minimumRaiseBeforeMidnight else { return nil }
        return min(proposal.duration, remaining)
    }

    /// Verrous en clair, pour la notification d'arrêt d'une hausse.
    public static func describe(_ locks: LiveLocks) -> String {
        locks.locks.map { lock -> String in
            switch lock {
            case .lowGlucose: return "glycémie sous 120"
            case .lowPrediction: return "glycémie prévue sous 90"
            case .falling: return "glycémie en baisse rapide"
            case .highIOB: return "insuline active élevée"
            case .staleGlucose: return "mesure trop ancienne"
            case .unreliableSensor: return "capteur peu fiable"
            case .pumpUncertain: return "pompe incertaine"
            case .activity: return "activité physique"
            case .night: return "nuit"
            case .alcohol: return "alcool"
            }
        }.joined(separator: ", ")
    }

    /// Retirer une proposition sans réponse : expirée ; ou, pour une hausse, plus d'actualité (Loop ne la
    /// recommande plus, verrou actif, nuit). Une baisse reste valable jusqu'à son expiration.
    public static func shouldWithdraw(_ proposal: TempBasalProposal, recommended: Double?, locks: LiveLocks,
                                      now: Date, timeZone: TimeZone) -> Bool {
        if isExpired(createdAt: proposal.date, now: now) { return true }
        guard proposal.isRaise else { return false }
        guard let recommended, recommended.isFinite else { return true }
        if abs(recommended - proposal.rate) >= minimumDifference - epsilon { return true }
        return !isAllowed(rate: proposal.rate, scheduled: proposal.scheduled, date: now, timeZone: timeZone,
                          locks: locks)
    }

    /// Hausse validée en cours : arrêtée dès qu'un verrou réel est actif (la nuit est le verrou V9).
    public static func shouldCancelRunningRaise(locks: LiveLocks) -> Bool {
        !locks.isEmpty
    }

    /// Tendance lue sur la pente (mg/dL par minute).
    public static func trend(slope: Double?) -> String? {
        guard let slope, slope.isFinite else { return nil }
        switch slope {
        case ..<(-2): return "en baisse rapide"
        case ..<(-0.5): return "en baisse"
        case ...0.5: return "stable"
        case ...2: return "en hausse"
        default: return "en hausse rapide"
        }
    }

    /// « Basale temporaire proposée : 0,4 U/h pendant 30 min (glycémie 85, en baisse) ».
    public static func message(rate: Double, duration: TimeInterval, glucose: Double?, trend: String?) -> String {
        var context = "glycémie " + (glucose.flatMap { SafeNumbers.rounded($0).map(String.init) } ?? "inconnue")
        if let trend { context += ", " + trend }
        let minutes = SafeNumbers.text(duration / 60)
        return "Basale temporaire proposée : \(formatRate(rate)) U/h pendant \(minutes) min (\(context))"
    }

    /// Débit en français, au centième, sans zéros inutiles : 0,4 ; 1,25 ; 0.
    public static func formatRate(_ rate: Double) -> String {
        guard rate.isFinite else { return "?" }
        var text = String(format: "%.2f", rate)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text.replacingOccurrences(of: ".", with: ",")
    }
}

// MARK: - Journal des propositions

/// Événement du journal : proposition, validation, envoi, échec, refus, expiration.
public struct ProposalEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Notifiée.
        case proposed
        /// « Appliquer » touché, vérifications passées : envoi en cours.
        case accepted
        /// Basale temporaire envoyée.
        case applied
        /// Envoi refusé par la pompe ou par Loop (débit maximal…).
        case failed
        /// « Refuser » touché.
        case refused
        /// Sans réponse à temps, remplacée, plus d'actualité, ou « Appliquer » trop tard.
        case expired
        /// Hausse appliquée, arrêtée automatiquement (verrou ou nuit) ; ou plus en cours, rien à arrêter.
        case cancelled
        /// Pompe simulée : « Appliquer » touché, noté comme fait sur le PDM par André. Rien n'est envoyé ni
        /// enregistré comme insuline délivrée.
        case declared
    }

    public var date: Date
    public var kind: Kind
    public var proposal: TempBasalProposal
    public var detail: String?

    public init(date: Date, kind: Kind, proposal: TempBasalProposal, detail: String? = nil) {
        self.date = date
        self.kind = kind
        self.proposal = proposal
        self.detail = detail
    }
}

/// `<App Group>/Library/Application Support/LoopV4/temp-basal-proposals.json`, lisible par l'onglet Fantôme.
/// Un fichier illisible est mis de côté avant d'être réécrit ; tant qu'il est illisible, aucune proposition
/// n'est connue, donc « Appliquer » n'envoie rien.
/// Borné en taille (revue finale, I2) : 30 jours et 2 000 événements au plus (environ 700 Ko), les plus anciens
/// partent d'abord. Le fichier entier est réécrit à chaque événement, sur la file des propositions.
public final class ProposalLog: @unchecked Sendable {
    static let retentionDays = 30.0
    static let maxEvents = 2_000

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("temp-basal-proposals.json")
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var content: [ProposalEvent] = []
    private var corruptData: Data?
    private var saveError: Error?

    public init(fileURL: URL = ProposalLog.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL) {
            if let events = try? Self.decoder.decode([ProposalEvent].self, from: data) {
                // Ancien fichier plus long que la limite : seuls les derniers événements sont gardés.
                content = Array(events.suffix(Self.maxEvents))
            } else {
                corruptData = data
            }
        }
    }

    public var events: [ProposalEvent] { lock.withLock { content } }
    public var lastSaveError: Error? { lock.withLock { saveError } }

    /// Dernière proposition notifiée.
    public var latestProposal: TempBasalProposal? {
        lock.withLock { content.last(where: { $0.kind == .proposed })?.proposal }
    }

    public func proposal(id: UUID) -> TempBasalProposal? {
        lock.withLock { content.last(where: { $0.kind == .proposed && $0.proposal.id == id })?.proposal }
    }

    /// Hausse appliquée encore en cours (d'après la durée réellement envoyée), pas encore arrêtée.
    public func runningRaise(now: Date) -> TempBasalProposal? {
        lock.withLock {
            guard let applied = content.last(where: { $0.kind == .applied }),
                  applied.proposal.isRaise,
                  applied.date.addingTimeInterval(applied.proposal.duration) > now,
                  !content.contains(where: { $0.kind == .cancelled && $0.proposal.id == applied.proposal.id })
            else { return nil }
            return applied.proposal
        }
    }

    /// Validée, refusée ou expirée : on ne peut plus l'appliquer.
    public func isAnswered(_ id: UUID) -> Bool {
        lock.withLock { content.contains { $0.proposal.id == id && $0.kind != .proposed } }
    }

    public func append(_ event: ProposalEvent) {
        lock.withLock {
            content.append(event)
            let limit = event.date.addingTimeInterval(-Self.retentionDays * 86_400)
            content.removeAll { $0.date < limit }
            if content.count > Self.maxEvents { content.removeFirst(content.count - Self.maxEvents) }
            save(now: event.date)
        }
    }

    private func save(now: Date) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if let corruptData {
                // Ne jamais écraser un fichier qu'on n'a pas su lire : on le garde à côté.
                let aside = fileURL.deletingPathExtension()
                    .appendingPathExtension("illisible-\(SafeNumbers.int(now.timeIntervalSince1970).map(String.init) ?? UUID().uuidString).json")
                try corruptData.write(to: aside, options: .withoutOverwriting)
                self.corruptData = nil
            }
            try Self.encoder.encode(content).write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// Dates à l'encodage par défaut (secondes depuis 2001), sans perte de précision.
    private static let decoder = JSONDecoder()
}
