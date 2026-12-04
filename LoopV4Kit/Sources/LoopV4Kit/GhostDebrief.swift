import Foundation
import Security
#if canImport(UserNotifications)
import UserNotifications
#endif

// Débrief du soir et réglages de l'algorithme côté app (tâche 8, spec § 11 bis) :
// - réglages enregistrés, numérotés, avec l'historique des propositions et leur verdict de rejeu ; retour arrière
//   qui repasse par `AlgorithmSettings.applying` (bornes, sécurités refusées) ;
// - débriefs du soir enregistrés (texte de Claude, corrections et verdicts) ;
// - notification sans son à 22 h (statistiques locales) ;
// - envoi du rapport à Claude avec la clé que Gluciprote range dans le trousseau (prénom seulement).
// Une correction acceptée ne s'applique qu'au fantôme : ni semi-fermé ni fermé n'existent encore. Rien ici ne
// peut envoyer d'insuline.

// MARK: - Réglages enregistrés

/// Une proposition de correction (ou un retour arrière) et son verdict.
public struct SettingsVersionRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Origin: String, Codable, Sendable {
        /// Correction proposée par Claude au débrief du soir.
        case claude
        /// Retour à une version précédente.
        case rollback
    }

    public var id: UUID
    public var date: Date
    public var origin: Origin
    /// Version en vigueur au moment de la proposition.
    public var fromVersion: Int
    public var changes: [SettingChange]
    /// Refusées avant le rejeu (paramètre inconnu, sécurité, hors bornes, ancienne valeur fausse).
    public var rejected: [SettingChange]
    public var accepted: Bool
    /// Raison du verdict, en français.
    public var verdict: String
    /// Réglages obtenus (adoptés si `accepted`, sinon seulement proposés).
    public var settings: AlgorithmSettings
    /// Retour arrière : version dont les valeurs sont reprises.
    public var rollbackTarget: Int?
    /// Toujours vrai pour l'instant : la correction ne vaut que pour le fantôme.
    public var appliedToGhostOnly: Bool
    public var currentTimeInRange: Double?
    public var candidateTimeInRange: Double?
    public var minimumSimulated: Double?
    /// Boucles rejouées dont la dose du fantôme a changé (`ReplayVerdict.changedLoops`) ; nil : non mesuré
    /// (correction enregistrée avant cette mesure, ou retour arrière).
    public var changedLoops: Int?
    /// Insuline du fantôme en plus (négatif : en moins) au rejeu, en U ; nil : non mesuré.
    public var extraGhostUnits: Double?

    public init(id: UUID = UUID(), date: Date, origin: Origin, fromVersion: Int, changes: [SettingChange],
                rejected: [SettingChange], accepted: Bool, verdict: String, settings: AlgorithmSettings,
                rollbackTarget: Int? = nil, appliedToGhostOnly: Bool = true, currentTimeInRange: Double? = nil,
                candidateTimeInRange: Double? = nil, minimumSimulated: Double? = nil, changedLoops: Int? = nil,
                extraGhostUnits: Double? = nil) {
        self.id = id
        self.date = date
        self.origin = origin
        self.fromVersion = fromVersion
        self.changes = changes
        self.rejected = rejected
        self.accepted = accepted
        self.verdict = verdict
        self.settings = settings
        self.rollbackTarget = rollbackTarget
        self.appliedToGhostOnly = appliedToGhostOnly
        self.currentTimeInRange = currentTimeInRange
        self.candidateTimeInRange = candidateTimeInRange
        self.minimumSimulated = minimumSimulated
        self.changedLoops = changedLoops
        self.extraGhostUnits = extraGhostUnits
    }
}

/// `<dossier du journal>/algorithm-settings.json` : réglages en vigueur du fantôme et historique.
/// Fichier absent ou illisible : réglages d'origine (version 1), toujours dans les bornes. Un fichier illisible
/// est mis de côté avant d'être réécrit, jamais écrasé sans copie.
public final class AlgorithmSettingsStore: @unchecked Sendable {
    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("algorithm-settings.json")
    }

    struct FileContent: Codable {
        var format = 1
        var current: AlgorithmSettings
        var history: [SettingsVersionRecord]
    }

    /// Corrections gardées dans l'historique.
    static let maxHistory = 365

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = AlgorithmSettingsStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Réglages en vigueur pour le fantôme (lecture seule ; d'origine si le fichier manque ou est illisible).
    public var current: AlgorithmSettings { lock.withLock { read().content.current } }
    /// Propositions et retours arrière, du plus ancien au plus récent.
    public var history: [SettingsVersionRecord] { lock.withLock { read().content.history } }

    /// Versions adoptées, de la plus ancienne à la plus récente (la version 1 d'origine comprise).
    public var versions: [AlgorithmSettings] {
        lock.withLock { Self.versions(read().content) }
    }

    static func versions(_ content: FileContent) -> [AlgorithmSettings] {
        var byVersion: [Int: AlgorithmSettings] = [AlgorithmSettings.default.version: .default]
        for r in content.history where r.accepted { byVersion[r.settings.version] = r.settings }
        byVersion[content.current.version] = content.current
        return byVersion.keys.sorted().compactMap { byVersion[$0] }
    }

    /// Corrections proposées (par Claude) : chacune passe par `applying` (bornes, sécurités refusées) puis par le
    /// rejeu sur 14 jours avec les réglages du moment ; adoptée par le fantôme seulement si le rejeu l'accepte.
    /// Les corrections sont essayées une à une, chacune à partir du résultat de la précédente.
    @discardableResult
    public func propose(_ changes: [SettingChange], inputs: [GhostInput], skippedDays: [String] = [],
                        now: Date = Date()) -> [SettingsVersionRecord] {
        lock.withLock {
            let (loaded, raw) = read()
            var content = loaded
            var records: [SettingsVersionRecord] = []
            for change in changes {
                let before = content.current
                let verdict = DailyDebrief.replay(changes: [change], settings: before, journalInputs: inputs,
                                                  skippedDays: skippedDays)
                let record = SettingsVersionRecord(
                    date: now, origin: .claude, fromVersion: before.version, changes: [change],
                    rejected: verdict.rejected, accepted: verdict.accepted,
                    verdict: verdict.rejected.isEmpty ? verdict.reason
                        : "refusée : paramètre gelé, inconnu, hors bornes ou ancienne valeur différente",
                    settings: verdict.settings, currentTimeInRange: verdict.currentTimeInRange,
                    candidateTimeInRange: verdict.candidateTimeInRange, minimumSimulated: verdict.minimumSimulated,
                    changedLoops: verdict.changedLoops,
                    extraGhostUnits: verdict.changedLoops != nil ? verdict.extraGhostUnits : nil)
                if verdict.accepted { content.current = verdict.settings }
                content.history.append(record)
                records.append(record)
            }
            if !records.isEmpty { write(content, replacing: raw) }
            return records
        }
    }

    /// Retour aux valeurs d'une version précédente : nouvelle version (numéro suivant), obtenue par
    /// `applying` à partir des réglages en vigueur. `nil` si la version est inconnue ou identique.
    @discardableResult
    public func rollback(to version: Int, now: Date = Date()) -> SettingsVersionRecord? {
        lock.withLock {
            let (content0, raw) = read()
            var content = content0
            guard version != content.current.version,
                  let target = Self.versions(content).first(where: { $0.version == version }) else { return nil }
            let changes = Self.rollbackChanges(from: content.current, to: target)
            guard !changes.isEmpty else { return nil }
            let (result, rejected) = AlgorithmSettings.applying(changes, to: content.current)
            let accepted = result.version != content.current.version
            let record = SettingsVersionRecord(
                date: now, origin: .rollback, fromVersion: content.current.version, changes: changes,
                rejected: rejected, accepted: accepted,
                verdict: accepted ? "retour aux valeurs de la version \(version)" + (rejected.isEmpty ? "" : " (en partie)")
                    : "retour refusé : valeurs hors bornes",
                settings: result, rollbackTarget: version)
            if accepted { content.current = result }
            content.history.append(record)
            write(content, replacing: raw)
            return record
        }
    }

    /// Corrections qui ramènent `current` aux valeurs de `target` (paramètres qui diffèrent seulement).
    static func rollbackChanges(from current: AlgorithmSettings, to target: AlgorithmSettings) -> [SettingChange] {
        AlgorithmSettings.parameterNames.compactMap { name in
            guard let from = current.value(of: name), let to = target.value(of: name), abs(from - to) > 1e-9 else {
                return nil
            }
            return SettingChange(parameter: name, from: from, to: to,
                                 reason: "retour à la version \(target.version)")
        }
    }

    // MARK: Disque (sous verrou)

    /// Contenu lu, et données brutes si le fichier existait sans pouvoir être décodé (à mettre de côté).
    private func read() -> (content: FileContent, raw: Data?) {
        let empty = FileContent(current: .default, history: [])
        guard let data = try? Data(contentsOf: fileURL) else { return (empty, nil) }
        guard let content = try? JSONDecoder().decode(FileContent.self, from: data) else { return (empty, data) }
        return (content, nil)
    }

    private func write(_ original: FileContent, replacing raw: Data?) {
        // Historique borné (revue finale, I2) : les 365 dernières corrections ; une version plus ancienne n'est
        // alors plus proposée au retour en arrière (la version d'origine l'est toujours).
        var content = original
        if content.history.count > Self.maxHistory { content.history.removeFirst(content.history.count - Self.maxHistory) }
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let raw {
            let aside = fileURL.deletingPathExtension()
                .appendingPathExtension("illisible-\(SafeNumbers.int(Date().timeIntervalSince1970).map(String.init) ?? UUID().uuidString).json")
            guard (try? raw.write(to: aside, options: .withoutOverwriting)) != nil else { return }
        }
        try? JSONEncoder().encode(content).write(to: fileURL, options: .atomic)
    }
}

// MARK: - Vacances

/// `<dossier du journal>/vacations.json` : périodes de vacances (petit-déjeuner manuel), toutes gardées. Une
/// période terminée (fin avant aujourd'hui) n'est plus modifiable : elle reste dans l'historique.
public final class VacationStore: @unchecked Sendable {
    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("vacations.json")
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = VacationStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Périodes, de la plus ancienne à la plus récente (fichier absent ou illisible : aucune).
    public var periods: [VacationPeriod] {
        lock.withLock { read() }
    }

    /// Ajoute ou remplace (même identifiant) une période. Refusée : début après la fin, jour mal formé, ou
    /// période déjà terminée (remplacement d'une période passée, ou nouvelle période entièrement passée).
    @discardableResult
    public func save(_ period: VacationPeriod, today: String) -> Bool {
        lock.withLock {
            guard Self.valid(period.start), Self.valid(period.end), period.start <= period.end,
                  period.end >= today else { return false }
            var all = read()
            if let i = all.firstIndex(where: { $0.id == period.id }) {
                guard all[i].end >= today else { return false }
                all[i] = period
            } else {
                all.append(period)
            }
            return write(all.sorted { $0.start < $1.start })
        }
    }

    /// Supprime une période pas encore terminée.
    @discardableResult
    public func remove(id: UUID, today: String) -> Bool {
        lock.withLock {
            var all = read()
            guard let i = all.firstIndex(where: { $0.id == id }), all[i].end >= today else { return false }
            all.remove(at: i)
            return write(all)
        }
    }

    static func valid(_ day: String) -> Bool {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return day.count == 10 && f.date(from: day) != nil
    }

    private func read() -> [VacationPeriod] {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([VacationPeriod].self, from: $0) } ?? []
    }

    private func write(_ all: [VacationPeriod]) -> Bool {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? JSONEncoder().encode(all).write(to: fileURL, options: .atomic)) != nil
    }
}

// MARK: - Débriefs enregistrés

/// Un débrief du soir : texte de Claude, corrections et verdicts ; ou l'erreur de l'envoi.
public struct DebriefRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable {
        /// Envoyé tout seul après 22 h.
        case automatic
        /// Bouton « Analyser avec Claude ».
        case manual
        /// Réponse collée à la main.
        case pasted
    }

    public var id: UUID
    /// Jour analysé, « AAAA-MM-JJ » local.
    public var day: String
    public var createdAt: Date
    public var source: Source
    public var text: String
    public var proposals: [SettingsVersionRecord]
    /// Envoi raté : message en français (pas de texte ni de correction).
    public var error: String?

    public init(id: UUID = UUID(), day: String, createdAt: Date, source: Source, text: String,
                proposals: [SettingsVersionRecord], error: String? = nil) {
        self.id = id
        self.day = day
        self.createdAt = createdAt
        self.source = source
        self.text = text
        self.proposals = proposals
        self.error = error
    }
}

/// `<dossier du journal>/debriefs.json`, 120 jours gardés.
public final class DebriefStore: @unchecked Sendable {
    static let retentionDays = 120.0
    /// Au plus 400 débriefs (erreurs d'envoi comprises), les plus anciens partent d'abord.
    static let maxRecords = 400

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("debriefs.json")
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = DebriefStore.defaultURL) {
        self.fileURL = fileURL
    }

    public var records: [DebriefRecord] {
        lock.withLock { (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([DebriefRecord].self, from: $0) } ?? [] }
    }

    /// Dernier débrief réussi du jour.
    public func latest(day: String) -> DebriefRecord? {
        records.last { $0.day == day && $0.error == nil }
    }

    public func append(_ record: DebriefRecord) {
        lock.withLock {
            var all: [DebriefRecord] = []
            if let data = try? Data(contentsOf: fileURL) {
                guard let decoded = try? JSONDecoder().decode([DebriefRecord].self, from: data) else {
                    // Illisible : mis de côté, jamais écrasé sans copie.
                    let aside = fileURL.deletingPathExtension()
                        .appendingPathExtension("illisible-\(SafeNumbers.int(record.createdAt.timeIntervalSince1970).map(String.init) ?? UUID().uuidString).json")
                    guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return }
                    return save([record])
                }
                all = decoded
            }
            all.append(record)
            let limit = record.createdAt.addingTimeInterval(-Self.retentionDays * 86400)
            save(Array(all.filter { $0.createdAt >= limit }.suffix(Self.maxRecords)))
        }
    }

    private func save(_ all: [DebriefRecord]) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: fileURL, options: .atomic)
    }
}

// MARK: - Notification de 22 h et envoi automatique

public enum DebriefSchedule {
    public static let notificationIdentifier = "loopv4.debrief"
    public static let hour = 22
    /// Contenu de la notification recalculé au plus toutes les 30 min.
    static let refreshMinutes = 30.0
    /// Nouvel essai d'envoi à Claude au plus toutes les heures, 3 essais par jour au plus.
    static let retryMinutes = 60.0
    static let maxAttemptsPerDay = 3

    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    /// Prochaine échéance de 22 h locale, strictement après `now`.
    public static func nextFireDate(after now: Date, timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        let today = cal.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        if today > now { return today }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: tomorrow) ?? today.addingTimeInterval(86400)
    }

    /// Jour « AAAA-MM-JJ » local.
    public static func dayName(_ date: Date, timeZone: TimeZone) -> String {
        GhostInputStore.dayName(date, timeZone: timeZone)
    }

    /// Le contenu de la notification doit être recalculé.
    public static func shouldRefresh(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh, lastRefresh <= now else { return true }
        return now.timeIntervalSince(lastRefresh) >= refreshMinutes * 60
    }

    /// Envoi automatique à Claude : après 22 h, pas encore réussi ce jour-là, dernier essai il y a plus d'1 h,
    /// moins de 3 essais ratés.
    public static func shouldSendToClaude(now: Date, timeZone: TimeZone, records: [DebriefRecord]) -> Bool {
        let cal = calendar(timeZone)
        guard cal.component(.hour, from: now) >= hour else { return false }
        let day = dayName(now, timeZone: timeZone)
        let ofDay = records.filter { $0.day == day }
        guard !ofDay.contains(where: { $0.error == nil }) else { return false }
        let failures = ofDay.filter { $0.error != nil }
        guard failures.count < maxAttemptsPerDay else { return false }
        if let last = failures.map(\.createdAt).max(), last <= now,
           now.timeIntervalSince(last) < retryMinutes * 60 { return false }
        return true
    }

    /// Titre : « Débrief du soir » ; corps : statistiques locales du jour, en une phrase.
    public static func body(_ stats: DebriefStats) -> String {
        let t = stats.today
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = stats.timeZone
        f.dateFormat = "EEEE d MMMM"
        var parts: [String] = []
        if let tir = t.timeInRange { parts.append("\(MealReview.number(tir * 100)) % dans la cible") }
        if let peak = t.peak { parts.append("pic \(MealReview.number(peak))") }
        parts.append(t.lows == 0 ? "aucune glycémie sous 70" : "\(t.lows) glycémie\(t.lows > 1 ? "s" : "") sous 70")
        parts.append("repas : \(t.mealsDetected) repéré\(t.mealsDetected > 1 ? "s" : "") sur \(t.mealsEntered) saisi\(t.mealsEntered > 1 ? "s" : "")")
        parts.append("insuline réelle \(MealReview.number(t.realUnits)) U, fantôme \(MealReview.number(t.ghostUnits)) U")
        let day = f.string(from: stats.day)
        return day.prefix(1).uppercased() + day.dropFirst() + " : " + parts.joined(separator: " ; ") + "."
    }

    #if canImport(UserNotifications)
    /// (Re)programme la notification de 22 h, sans son, répétée chaque jour ; son contenu est remplacé à chaque
    /// appel (statistiques du jour de la prochaine échéance).
    public static func schedule(body: String) {
        let content = UNMutableNotificationContent()
        content.title = "Bilan du jour"
        content.body = body
        content.sound = nil
        // Visible à l'écran (30/11/2026), sans son.
        content.interruptionLevel = .active
        content.userInfo = ["loopv4": "debrief"]
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: 0), repeats: true)
        let request = UNNotificationRequest(identifier: notificationIdentifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }
    #endif
}

// MARK: - IA (Claude ou OpenAI)

/// Envoi du rapport à une IA, comme Gluciprote (clé du trousseau). La clé n'est jamais dans le code
/// ni dans un fichier : elle est lue dans le trousseau à chaque envoi. Ce module ne voit pas les réglages de
/// Gluciprote : le fournisseur se reconnaît au début de la clé (`sk-ant-` : Claude, `sk-` : OpenAI).
/// Le nom `ClaudeDebriefClient` est gardé pour ne pas casser les appels existants.
public enum ClaudeDebriefClient {
    enum Provider: Equatable {
        case claude, openAI

        var name: String { self == .claude ? "Claude" : "OpenAI" }
        /// Niveau précis : mêmes modèles que l'analyse d'assiette de Gluciprote (`PlateModel.sonnet`).
        var model: String { self == .claude ? "claude-sonnet-5-5" : "gpt-6.2-sol" }
    }

    /// Même entrée du trousseau que Gluciprote (`Keychain`, `AIProvider.keychainKey`) : elle est partagée parce que
    /// les écrans Gluciprote tournent dans Loop. Une clé saisie dans l'app Gluciprote seule n'est pas visible ici.
    static let keychainService = "fr.webup.glucoprot"
    static let keychainAccount = "ai.apiKey"

    /// Clé d'API Claude ou OpenAI enregistrée dans Configuration › IA, si c'en est une.
    public static func storedKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8) else { return nil }
        return provider(for: key) == nil ? nil : key
    }

    /// Fournisseur d'une clé d'API, ou nil (jeton de connexion Claude, clé inconnue).
    static func provider(for key: String) -> Provider? {
        if isClaudeKey(key) { return .claude }
        if isOpenAIKey(key) { return .openAI }
        return nil
    }

    /// Clé d'API Anthropic (pas un jeton de connexion, pas une clé d'un autre fournisseur).
    static func isClaudeKey(_ key: String) -> Bool {
        key.hasPrefix("sk-ant-") && !key.hasPrefix("sk-ant-oat")
    }

    /// Clé d'API OpenAI : « sk- » sans être une clé Anthropic. OpenRouter (« sk-or- ») n'est plus pris en charge.
    static func isOpenAIKey(_ key: String) -> Bool {
        key.hasPrefix("sk-") && !key.hasPrefix("sk-ant-") && !key.hasPrefix("sk-or-")
    }

    /// Texte de la réponse, ou message d'erreur en français.
    public static func send(system: String, user: String, key: String) async -> Result<String, DebriefError> {
        guard let provider = provider(for: key) else {
            return .failure(DebriefError("La clé enregistrée n'est ni une clé Claude (sk-ant-api…) ni une clé OpenAI (sk-…)."))
        }
        var request: URLRequest
        let body: [String: Any]
        switch provider {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            // Si Sonnet refuse, l'API relance la demande sur un autre modèle dans le même appel (comme Gluciprote).
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body = [
                "model": provider.model,
                "max_tokens": 8000,
                "fallbacks": "default",
                "system": system,
                "messages": [["role": "user", "content": user]],
            ]
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = [
                "model": provider.model,
                "instructions": system,
                "input": [["role": "user", "content": [["type": "input_text", "text": user]]]],
                "max_output_tokens": 8000,
                "reasoning": ["effort": "medium"],
                // Données de santé : rien n'est conservé chez OpenAI.
                "store": false,
            ]
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 300
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return .failure(DebriefError("\(provider.name) a refusé la demande (code \(code)).")) }
            return parse(data, provider: provider)
        } catch {
            return .failure(DebriefError("Pas de réponse de \(provider.name) (pas de connexion ?)."))
        }
    }

    /// Lecture de la réponse, séparée de l'envoi pour être testée sans réseau.
    static func parse(_ data: Data, provider: Provider) -> Result<String, DebriefError> {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(DebriefError("Réponse de \(provider.name) illisible."))
        }
        var text = ""
        var truncated = false
        switch provider {
        case .claude:
            guard let blocks = json["content"] as? [[String: Any]] else {
                return .failure(DebriefError("Réponse de Claude illisible."))
            }
            let stop = json["stop_reason"] as? String
            if stop == "refusal" { return .failure(DebriefError("Claude a refusé d'analyser la journée.")) }
            truncated = stop == "max_tokens"
            text = blocks.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        case .openAI:
            guard let output = json["output"] as? [[String: Any]] else {
                return .failure(DebriefError("Réponse de OpenAI illisible."))
            }
            let incomplete = json["incomplete_details"] as? [String: Any]
            truncated = (json["status"] as? String) == "incomplete" && (incomplete?["reason"] as? String) == "max_output_tokens"
            var pieces: [String] = []
            for item in output where (item["type"] as? String) == "message" {
                for part in (item["content"] as? [[String: Any]]) ?? [] {
                    switch part["type"] as? String {
                    case "output_text": pieces.append(part["text"] as? String ?? "")
                    case "refusal": return .failure(DebriefError("OpenAI a refusé d'analyser la journée."))
                    default: break
                    }
                }
            }
            text = pieces.joined(separator: "\n")
        }
        if truncated { return .failure(DebriefError("Réponse de \(provider.name) incomplète.")) }
        return text.isEmpty ? .failure(DebriefError("Réponse de \(provider.name) vide.")) : .success(text)
    }
}

public struct DebriefError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

// MARK: - Service

/// Assemble le débrief à partir des fichiers du fantôme (lecture seule du journal) et enregistre le résultat.
public final class GhostDebriefService: @unchecked Sendable {
    public static let shared = GhostDebriefService()

    public let journalURL: URL
    public let settings: AlgorithmSettingsStore
    public let debriefs: DebriefStore
    public let proposalsURL: URL
    public let vacations: VacationStore
    /// Journal des actions de la boucle (semi-fermée et fermée).
    public let actions: LoopActionLog
    private let lock = NSLock()
    private var lastRefresh: Date?
    private var sending = false

    public init(directory: URL? = nil) {
        let dir = directory ?? GhostJournal.journalURL.deletingLastPathComponent()
        journalURL = dir.appendingPathComponent("ghost-journal.json")
        settings = AlgorithmSettingsStore(fileURL: dir.appendingPathComponent("algorithm-settings.json"))
        debriefs = DebriefStore(fileURL: dir.appendingPathComponent("debriefs.json"))
        proposalsURL = dir.appendingPathComponent("temp-basal-proposals.json")
        vacations = VacationStore(fileURL: dir.appendingPathComponent("vacations.json"))
        // Même instance que celle où écrit Loop : sa mémoire reste à jour.
        actions = directory == nil ? .shared : LoopActionLog(fileURL: dir.appendingPathComponent("actions.json"))
    }

    /// Journal lu sans écrire.
    public func journal() -> GhostJournal { GhostJournal.readOnly(fileURL: journalURL).journal }

    /// Statistiques locales et analyses des repas des 7 jours qui finissent le jour de `day`.
    public func stats(day: Date, timeZone: TimeZone, journal: GhostJournal? = nil) -> (DebriefStats, [MealReviewResult]) {
        Self.stats(day: day, timeZone: timeZone, journal: journal ?? self.journal(), actions: actions.all)
    }

    /// Même calcul, sur un journal déjà lu (débrief de 22 h et export pour un chat : une seule source).
    static func stats(day: Date, timeZone: TimeZone, journal j: GhostJournal,
                      actions: [LoopAction] = []) -> (DebriefStats, [MealReviewResult]) {
        let cal = DebriefSchedule.calendar(timeZone)
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let weekStart = cal.date(byAdding: .day, value: -(DailyDebrief.weekDays - 1), to: start) ?? start
        let reviews = GhostDayReport.reviews(journal: j, from: weekStart, to: end)
        return (DailyDebrief.local(day: day, journal: j, reviews: reviews, timeZone: timeZone, actions: actions), reviews)
    }

    /// Consigne et rapport complet pour Claude (prénom seulement).
    public func request(day: Date, timeZone: TimeZone, journal: GhostJournal? = nil,
                        now: Date = Date()) -> (system: String, user: String) {
        let j = journal ?? self.journal()
        let (stats, reviews) = self.stats(day: day, timeZone: timeZone, journal: j)
        let diagnostics = DebriefDiagnostics.compute(day: day, timeZone: timeZone, journal: j,
                                                     inputs: inputs(around: day, timeZone: timeZone),
                                                     settings: settings.current, versions: settings.versions,
                                                     history: settings.history, now: now)
        return DailyDebrief.claudeRequest(stats: stats, reviews: reviews, settings: settings.current,
                                          history: settings.versions, diagnostics: diagnostics)
    }

    /// Entrées des boucles de la veille au lendemain du jour (repas compris), pour le diagnostic du débrief.
    func inputs(around day: Date, timeZone: TimeZone) -> [GhostInput] {
        let cal = DebriefSchedule.calendar(timeZone)
        let days = Set((-1...1).compactMap { cal.date(byAdding: .day, value: $0, to: day) }
            .map { GhostInputStore.dayName($0, timeZone: timeZone) })
        return GhostInputStore(directory: journalURL.deletingLastPathComponent()).load(days: days).inputs
    }

    /// Lit la réponse de Claude, fait passer chaque correction par les bornes puis le rejeu sur 14 jours,
    /// applique au fantôme celles qui passent, et enregistre le débrief.
    @discardableResult
    public func record(response: String, day: Date, timeZone: TimeZone, source: DebriefRecord.Source,
                       now: Date = Date()) -> DebriefRecord {
        let (text, changes) = DailyDebrief.parse(response)
        var proposals: [SettingsVersionRecord] = []
        if !changes.isEmpty {
            let store = GhostInputStore(directory: journalURL.deletingLastPathComponent())
            let (inputs, unreadable) = store.load()
            proposals = settings.propose(changes, inputs: inputs, skippedDays: unreadable, now: now)
        }
        let record = DebriefRecord(day: DebriefSchedule.dayName(day, timeZone: timeZone), createdAt: now,
                                   source: source, text: text, proposals: proposals)
        debriefs.append(record)
        return record
    }

    /// Envoie le rapport du jour à Claude et enregistre le résultat (ou l'erreur).
    public func sendToClaude(day: Date, timeZone: TimeZone, source: DebriefRecord.Source) async -> DebriefRecord {
        let dayName = DebriefSchedule.dayName(day, timeZone: timeZone)
        guard let key = ClaudeDebriefClient.storedKey() else {
            let r = DebriefRecord(day: dayName, createdAt: Date(), source: source, text: "", proposals: [],
                                  error: "Aucune clé d'IA (Claude ou OpenAI) dans Loop (Configuration › IA).")
            debriefs.append(r)
            return r
        }
        let (system, user) = request(day: day, timeZone: timeZone)
        switch await ClaudeDebriefClient.send(system: system, user: user, key: key) {
        case .success(let response):
            return record(response: response, day: day, timeZone: timeZone, source: source)
        case .failure(let error):
            let r = DebriefRecord(day: dayName, createdAt: Date(), source: source, text: "", proposals: [],
                                  error: error.message)
            debriefs.append(r)
            return r
        }
    }

    /// Export du jour pour un chat (`DebriefExport`) : prompt du débrief de 22 h, données et consigne de réponse.
    /// Ne lit jamais le trousseau : aucune clé dans le fichier, marche sans clé ni débrief réussi.
    public func exportMarkdown(day: Date, timeZone: TimeZone, journal: GhostJournal? = nil,
                               proposals: [ProposalEvent]? = nil, now: Date = Date()) -> String {
        DebriefExport.markdown(DebriefExport.Input(
            day: day, timeZone: timeZone, journal: journal ?? self.journal(),
            proposals: proposals ?? ProposalLog(fileURL: proposalsURL).events,
            settings: settings.current, versions: settings.versions, history: settings.history,
            debriefs: debriefs.records, actions: actions.all, inputs: inputs(around: day, timeZone: timeZone), now: now))
    }

    /// À appeler après chaque boucle : recalcule la notification de 22 h (toutes les 30 min) et, après 22 h,
    /// envoie le débrief à Claude une fois par jour si une clé est enregistrée.
    /// - Parameter journal: journal déjà ouvert par la boucle (évite de relire le fichier).
    public func afterLoop(now: Date = Date(), timeZone: TimeZone = .current, journal: GhostJournal? = nil) {
        let refresh: Bool = lock.withLock {
            guard DebriefSchedule.shouldRefresh(lastRefresh: lastRefresh, now: now) else { return false }
            lastRefresh = now
            return true
        }
        guard refresh else { return }
        let journal = journal ?? self.journal()
        let fireDay = DebriefSchedule.nextFireDate(after: now, timeZone: timeZone)
        #if canImport(UserNotifications)
        // Bilan du jour (30/11/2026) : basale, bolus d'André et de Loop, en tête de la notification.
        let dayLine = DayReportStore.shared.latest.map { $0.headline + " " } ?? ""
        DebriefSchedule.schedule(body: dayLine + DebriefSchedule.body(stats(day: fireDay, timeZone: timeZone, journal: journal).0))
        #endif
        guard DebriefSchedule.shouldSendToClaude(now: now, timeZone: timeZone, records: debriefs.records),
              ClaudeDebriefClient.storedKey() != nil else { return }
        let start: Bool = lock.withLock {
            guard !sending else { return false }
            sending = true
            return true
        }
        guard start else { return }
        Task.detached { [self] in
            _ = await self.sendToClaude(day: now, timeZone: timeZone, source: .automatic)
            self.lock.withLock { self.sending = false }
        }
    }
}
