import CryptoKit
import Foundation
import Observation
import os

/// Connexion à LibreLinkUp (Abbott) pour lire la glycémie du capteur FreeStyle Libre.
///
/// L'API n'est pas publique : c'est celle de l'app LibreLinkUp. Abbott peut la modifier
/// à tout moment ; si la connexion se met à échouer, augmenter d'abord `appVersion`.
@Observable
final class LibreService {
    /// Une seule session LibreLinkUp par app : Gluciprote et, dans Loop, le CGM « Gluciprote (LibreLinkUp) »
    /// passent par cette instance (même jeton, même limitation des requêtes).
    @MainActor static let shared = LibreService()

    /// Dernière mesure du capteur.
    struct Current {
        var reading: GlucoseReading
        /// 1 = baisse rapide … 3 = stable … 5 = hausse rapide.
        var trend: Int?

        var trendArrow: String {
            switch trend {
            case 1: "↓"
            case 2: "↘"
            case 3: "→"
            case 4: "↗"
            case 5: "↑"
            default: ""
            }
        }
    }

    enum Status: Equatable {
        case notConfigured
        case idle
        case syncing
        case connected(at: Date)
        case failed(String)
    }

    static let emailKey = "libre.email"
    static let passwordKey = "libre.password"
    /// Session gardée entre deux lancements (`LibreSession`), dans le trousseau comme le mot de passe.
    static let sessionKey = "libre.session"
    static let credentialsMessage = "Identifiant ou mot de passe refusé par LibreLinkUp. Plus aucun essai tant que le mot de passe n'est pas ressaisi sur cet iPhone (Configuration › Glycémie › Capteur FreeStyle Libre)."
    /// Version de l'app LibreLinkUp annoncée au serveur, qui refuse les versions trop anciennes.
    private static let appVersion = "4.16.0"
    private static let log = Logger(subsystem: "Gluciprote", category: "LibreLinkUp")

    private(set) var status = Status.idle
    private(set) var current: Current?
    private(set) var patientName: String?

    private var baseURL = URL(string: "https://api-eu.libreview.io")!
    private var token: String?
    private var accountID: String?
    private var patientID: String?
    /// Session en cours : `reset()` en change, et une lecture commencée avant n'écrit plus rien
    /// (ni jeton, ni graphe, ni état). Tout l'état de la session ne change que sur le fil principal.
    private var generation = 0
    private struct SessionReset: Error {}
    /// Dernier graphe reçu, relu par le CGM de Loop sans nouvelle requête.
    private(set) var graph: LibreGraph?
    private(set) var lastSuccess: Date?

    /// Limitation des requêtes, gardée dans l'App Group : Gluciprote seule et Loop la respectent toutes les deux.
    private static let backoffKey = "glucoprot.libre.backoff"
    private static var defaults: UserDefaults { UserDefaults(suiteName: Store.appGroup) ?? .standard }

    private var backoff: LibreBackoff {
        get {
            guard let data = Self.defaults.data(forKey: Self.backoffKey),
                  let value = try? JSONDecoder().decode(LibreBackoff.self, from: data) else { return LibreBackoff() }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { Self.defaults.set(data, forKey: Self.backoffKey) }
        }
    }

    /// Fin du refus ou du verrouillage en cours, nil s'il n'y en a pas.
    var blockedUntil: Date? { backoff.activeBlock(at: .now)?.until }

    /// Identifiants refusés : plus aucun essai avant une nouvelle saisie.
    var needsCredentials: Bool { backoff.needsCredentials }

    var isConfigured: Bool {
        !(Keychain.get(Self.emailKey) ?? "").isEmpty && !(Keychain.get(Self.passwordKey) ?? "").isEmpty
    }

    init() {
        if !isConfigured {
            status = .notConfigured
        } else if backoff.needsCredentials {
            status = .failed(Self.credentialsMessage)
        }
    }

    /// Reprend la session du lancement précédent, si elle est pour le même compte et encore valide.
    @MainActor
    private func restoreSession() {
        guard token == nil, let saved = Keychain.get(Self.sessionKey).flatMap(LibreSession.decode),
              saved.isUsable(for: Keychain.get(Self.emailKey) ?? "", at: .now) else { return }
        token = saved.token
        accountID = saved.accountID
        patientID = saved.patientID
        baseURL = saved.baseURL
        patientName = saved.patientName
    }

    /// Jeton refusé ou identifiants changés : la session gardée ne doit plus servir.
    @MainActor
    private func forgetSession() {
        token = nil
        Keychain.set("", for: Self.sessionKey)
    }

    /// À appeler après un changement d'identifiants : la session suivante repart de zéro.
    @MainActor
    func reset() {
        generation += 1
        forgetSession()
        accountID = nil
        patientID = nil
        current = nil
        graph = nil
        lastSuccess = nil
        patientName = nil
        baseURL = URL(string: "https://api-eu.libreview.io")!
        // Nouveaux identifiants : essai permis tout de suite, sauf si LibreLinkUp a verrouillé le compte.
        var backoff = backoff
        backoff.credentialsChanged(at: .now)
        self.backoff = backoff
        status = isConfigured ? .idle : .notConfigured
    }

    /// Récupère les 12 dernières heures du capteur et les ajoute aux glycémies (`store`, s'il y en a un).
    /// Une lecture par minute au plus, même avec `force` (qui ne sert plus qu'à la compatibilité des appels) ;
    /// après un refus ou un verrouillage, plus aucune requête avant la fin de l'attente (5 min au moins).
    @MainActor
    func sync(into store: Store?, force: Bool = false) async {
        guard isConfigured else {
            status = .notConfigured
            return
        }
        if status == .syncing { return }
        let now = Date.now
        var backoff = backoff
        if backoff.needsCredentials {
            status = .failed(Self.credentialsMessage)
            return
        }
        if let block = backoff.activeBlock(at: now) {
            status = .failed(Self.blockMessage(block.reason, until: block.until))
            return
        }
        guard backoff.canRequest(at: now) else { return }
        backoff.recordAttempt(at: now)
        self.backoff = backoff
        status = .syncing
        let session = generation
        do {
            restoreSession()
            if token == nil { try await login(session) }
            let json: [String: Any]
            do {
                json = try await fetchGraph()
            } catch LibreError.unauthorized {
                try ensureCurrent(session)
                // Session expirée : une seule nouvelle connexion ; un refus ensuite bloque les essais.
                forgetSession()
                try await login(session)
                do {
                    json = try await fetchGraph()
                } catch LibreError.unauthorized {
                    // Connexion acceptée mais mesures refusées : pas un problème d'identifiants.
                    throw LibreError.message("LibreLinkUp ne renvoie pas les mesures du capteur.")
                }
            }
            try ensureCurrent(session)
            let parsed = LibreParsing.parse(json, now: .now)
            if parsed.discardedFutureCount > 0 {
                Self.log.error("\(parsed.discardedFutureCount) mesure(s) LibreLinkUp datée(s) de plus de 5 min dans le futur, écartée(s)")
            }
            store?.mergeSensorReadings(parsed.readings.map { GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .libre) })
            graph = parsed
            current = parsed.current.map { Current(reading: GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .libre), trend: $0.trendArrow) }
            lastSuccess = .now
            var done = self.backoff
            done.recordSuccess()
            self.backoff = done
            status = .connected(at: .now)
        } catch is SessionReset {
            // Identifiants changés pendant la lecture : son résultat est ignoré, `reset()` a déjà remis l'état à zéro.
        } catch let error as LibreError {
            var failed = self.backoff
            guard session == generation else {
                // Lecture d'avant `reset()` : seul un verrouillage du compte, bien réel, est gardé.
                if case .locked(let lockout) = error {
                    failed.recordLock(lockout: lockout, at: .now)
                    self.backoff = failed
                }
                return
            }
            switch error {
            case .unauthorized:
                forgetSession()
                failed.recordRefusal(.unauthorized, at: .now)
            case .locked(let lockout):
                // Trop de requêtes : le jeton reste valable, il est gardé pour ne pas redonner le mot de passe.
                failed.recordLock(lockout: lockout, at: .now)
            case .refused:
                forgetSession()
                failed.recordRefusal(.refused, at: .now)
            case .message:
                break
            }
            self.backoff = failed
            if failed.needsCredentials {
                status = .failed(Self.credentialsMessage)
            } else if let block = failed.activeBlock(at: .now), error.blocks {
                status = .failed("\(error.message) \(Self.blockMessage(block.reason, until: block.until))")
            } else {
                status = .failed(error.message)
            }
        } catch {
            guard session == generation else { return }
            status = .failed("Pas de réponse de LibreLinkUp (pas de connexion ?).")
        }
    }

    private static func blockMessage(_ reason: LibreBackoff.Reason, until: Date) -> String {
        let time = until.formatted(date: .omitted, time: .shortened)
        switch reason {
        case .locked: return "Compte LibreLinkUp verrouillé : pas de nouvel essai avant \(time)."
        case .unauthorized: return "Identifiant ou mot de passe refusé : pas de nouvel essai avant \(time)."
        case .refused: return "Connexion refusée : pas de nouvel essai avant \(time)."
        }
    }

    // MARK: - Requêtes

    private enum LibreError: Error {
        case unauthorized
        /// Trop d'échecs : LibreLinkUp verrouille le compte (durée annoncée en s).
        case locked(TimeInterval?)
        /// Connexion refusée pour une autre raison (conditions, version) : pas de nouvel essai immédiat.
        case refused(String)
        case message(String)

        var message: String {
            switch self {
            case .unauthorized: "Identifiant ou mot de passe refusé."
            case .locked: "Trop d'essais de connexion."
            case .refused(let text), .message(let text): text
            }
        }

        /// Erreur qui suspend les essais (refus de connexion ou verrouillage).
        var blocks: Bool {
            switch self {
            case .message: false
            default: true
            }
        }
    }

    @MainActor
    private func ensureCurrent(_ session: Int) throws {
        guard session == generation else { throw SessionReset() }
    }

    /// Sur le fil principal comme tout l'état de la session ; seul l'appel réseau le quitte.
    @MainActor
    private func request(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.timeoutInterval = 20
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("llu.ios", forHTTPHeaderField: "product")
        request.setValue(Self.appVersion, forHTTPHeaderField: "version")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let accountID { request.setValue(accountID, forHTTPHeaderField: "Account-Id") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if code == 429 || json?["status"] as? Int == 429 { throw LibreError.locked(json.flatMap(LibreParsing.lockout)) }
        if code == 401 { throw LibreError.unauthorized }
        guard let json else {
            throw LibreError.message("Réponse inattendue de LibreLinkUp (code \(code)).")
        }
        return json
    }

    @MainActor
    private func login(_ session: Int) async throws {
        let email = Keychain.get(Self.emailKey) ?? ""
        let password = Keychain.get(Self.passwordKey) ?? ""
        var json = try await request("llu/auth/login", body: ["email": email, "password": password])
        try ensureCurrent(session)
        var data = json["data"] as? [String: Any] ?? [:]

        // Le compte est rattaché à une région (fr, de, eu…) : le serveur indique laquelle.
        if data["redirect"] as? Bool == true, let region = data["region"] as? String,
           let regional = URL(string: "https://api-\(region).libreview.io") {
            baseURL = regional
            json = try await request("llu/auth/login", body: ["email": email, "password": password])
            try ensureCurrent(session)
            data = json["data"] as? [String: Any] ?? [:]
        }

        switch json["status"] as? Int {
        case 0: break
        case 2: throw LibreError.unauthorized
        case 4: throw LibreError.refused("Ouvre l'app LibreLinkUp et accepte les nouvelles conditions d'utilisation, puis réessaie.")
        case 920: throw LibreError.refused("LibreLinkUp demande une version plus récente : l'app Gluciprote doit être mise à jour.")
        default:
            let text = (json["error"] as? [String: Any])?["message"] as? String
            throw LibreError.refused(text ?? "Connexion refusée par LibreLinkUp.")
        }

        guard let ticket = data["authTicket"] as? [String: Any], let token = ticket["token"] as? String,
              let user = data["user"] as? [String: Any], let userID = user["id"] as? String else {
            throw LibreError.message("Connexion LibreLinkUp incomplète.")
        }
        self.token = token
        // Depuis la version 4.12, chaque requête doit porter l'empreinte SHA-256 de l'identifiant du compte.
        accountID = SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()

        let connections = try await request("llu/connections")
        try ensureCurrent(session)
        guard let first = (connections["data"] as? [[String: Any]])?.first,
              let patientID = first["patientId"] as? String else {
            throw LibreError.message("Aucun capteur partagé avec ce compte. Dans l'app FreeStyle Libre, invite ce compte LibreLinkUp à suivre tes glycémies.")
        }
        self.patientID = patientID
        patientName = [first["firstName"] as? String, first["lastName"] as? String]
            .compactMap { $0 }.joined(separator: " ")
        // Session gardée pour les prochains lancements : le mot de passe n'est redonné que si le serveur la refuse.
        let expires = (ticket["expires"] as? Double).map { Date(timeIntervalSince1970: $0) }
        if let accountID {
            Keychain.set(LibreSession(email: email, token: token, accountID: accountID, patientID: patientID,
                                      baseURL: baseURL, patientName: patientName, expires: expires).encoded(),
                         for: Self.sessionKey)
        }
    }

    @MainActor
    private func fetchGraph() async throws -> [String: Any] {
        guard let patientID else { throw LibreError.unauthorized }
        let json = try await request("llu/connections/\(patientID)/graph")
        guard let data = json["data"] as? [String: Any] else { throw LibreError.unauthorized }
        return data
    }
}
