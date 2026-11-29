import Foundation
import Observation

/// Connexion au compte myAir (ResMed) pour lire les nuits de l'appareil d'apnée du sommeil.
///
/// Lecture seule, à l'essai : les nuits restent en mémoire, rien n'est écrit dans les données
/// de Gluciprote. L'activation vaut pour ce téléphone seulement ; désactivée, aucune requête
/// ne part et les identifiants sont retirés du trousseau. Ni le mot de passe ni les jetons
/// ne sont jamais écrits dans un journal.
@MainActor
@Observable
final class MyAirService {
    static let shared = MyAirService()

    enum Status: Equatable {
        case notConnected
        case working(String)
        /// myAir a envoyé un code par e-mail : il reste à le saisir.
        case needsCode
        case connected(at: Date)
        case failed(String)
    }

    static let emailKey = "myair.email"
    static let passwordKey = "myair.password"
    /// Cookie « appareil connu » d'Okta : tant qu'il est présenté, myAir ne redemande pas de code.
    static let deviceCookieKey = "myair.deviceCookie"
    private static let enabledKey = "myair.enabled"

    /// Activation sur ce téléphone (pas dans les réglages partagés).
    var isEnabled = UserDefaults.standard.bool(forKey: MyAirService.enabledKey) {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { forget() }
        }
    }

    private(set) var status = Status.notConnected
    private(set) var report: MyAirReport?
    /// Données de l'app où garder les nuits : chaque lecture réussie y est enregistrée, quel que soit l'écran
    /// (connexion, code validé, « Actualiser », relecture automatique). Posé au lancement de chaque app.
    weak var store: Store?
    /// Un code a été envoyé et n'est pas encore accepté : il reste réessayable après une erreur.
    var awaitingCode: Bool { mfa != nil }
    private var isWorking: Bool { if case .working = status { true } else { false } }

    // En mémoire seulement, le temps de la session.
    private var accessToken: String?
    private var country: String?
    private var mfa: (url: URL, stateToken: String)?
    /// Étape en cours, pour dire où une erreur réseau est survenue.
    private var step = MyAirError.Step.login
    private var session = MyAirService.makeSession()

    private init() {}

    // MARK: - Actions de la page

    /// Enregistre les identifiants dans le trousseau, puis se connecte et lit les nuits.
    func connect(email: String, password: String) async {
        let email = email.trimmingCharacters(in: .whitespaces)
        guard isEnabled, !isWorking, !email.isEmpty, !password.isEmpty else { return }
        status = .working("Connexion…")
        Keychain.set(email, for: Self.emailKey)
        Keychain.set(password, for: Self.passwordKey)
        accessToken = nil
        mfa = nil
        await run { try await self.login() }
    }

    /// Redemande un code par e-mail (l'ancien n'est plus valable), avec les identifiants du trousseau.
    func resendCode() async {
        guard isEnabled, !isWorking else { return }
        status = .working("Connexion…")
        accessToken = nil
        mfa = nil
        await run { try await self.login() }
    }

    /// Valide le code reçu par e-mail, puis termine la connexion.
    func verify(code: String) async {
        guard isEnabled, !isWorking, let mfa else { return }
        status = .working("Vérification du code…")
        await run {
            // Le code faux laisse `mfa` en place : la saisie reste ouverte pour réessayer.
            let (httpCode, json) = try await self.post(mfa.url, json: ["passCode": code.trimmingCharacters(in: .whitespaces),
                                                                      "stateToken": mfa.stateToken], step: .verifyCode)
            guard json["status"] as? String == "SUCCESS", let sessionToken = json["sessionToken"] as? String else {
                throw MyAirError(step: .verifyCode, detail: Self.detail(json, httpCode))
            }
            self.mfa = nil
            try await self.finish(sessionToken: sessionToken)
        }
    }

    /// Relit les nuits ; se reconnecte si la session a expiré. `allowCode` faux (relecture automatique) : si myAir
    /// redemande un code, rien n'est envoyé par e-mail, l'erreur invite à passer par Configuration.
    func refresh(allowCode: Bool = true) async {
        guard isEnabled, !isWorking else { return }
        status = .working("Lecture des nuits…")
        await run {
            if self.accessToken == nil {
                try await self.login(allowCode: allowCode)
                return
            }
            do {
                try await self.fetchNights()
            } catch let error as MyAirError where error.step == .sleepRecords && error.isUnauthorized {
                // Jeton expiré (environ une heure) : une nouvelle connexion suffit. Toute autre
                // erreur est montrée telle quelle, sans risquer un nouveau code par e-mail.
                self.accessToken = nil
                try await self.login(allowCode: allowCode)
            }
        }
    }

    /// Délai minimal entre deux relectures automatiques.
    static let autoSyncInterval: TimeInterval = 3 * 3600
    private static let lastAutoSyncKey = "myair.lastAutoSync"

    /// Relecture automatique (ouverture de l'app, Suivi tiré vers le bas), puis nuits gardées dans `store`.
    /// Au plus toutes les 3 h sauf `force` ; jamais pendant une connexion ou l'attente d'un code.
    func sync(into store: Store?, force: Bool = false) async {
        guard isEnabled, !isWorking, !awaitingCode, !(Keychain.get(Self.emailKey) ?? "").isEmpty else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastAutoSyncKey) as? Date ?? .distantPast
        // Première lecture depuis le lancement (session perdue à la fermeture de l'app) : toujours faite.
        if force || report == nil || Date.now.timeIntervalSince(last) >= Self.autoSyncInterval {
            UserDefaults.standard.set(Date.now, forKey: Self.lastAutoSyncKey)
            await refresh(allowCode: false)
        }
        if let nights = report?.nights, !nights.isEmpty { store?.mergeSleepNights(nights) }
    }

    // MARK: - Étapes

    private func run(_ steps: @escaping () async throws -> Void) async {
        guard isEnabled else { return }
        do {
            try await steps()
        } catch _ where !isEnabled {
            // Désactivé pendant la connexion : la requête annulée n'est pas une erreur à montrer.
            return
        } catch let error as MyAirError {
            status = .failed(error.message)
        } catch {
            status = .failed(MyAirError.from(error, step: step).message)
        }
    }

    /// Identifiants, puis code par e-mail si myAir le demande.
    private func login(allowCode: Bool = true) async throws {
        let email = Keychain.get(Self.emailKey) ?? ""
        let password = Keychain.get(Self.passwordKey) ?? ""
        guard !email.isEmpty, !password.isEmpty else {
            status = .notConnected
            return
        }
        status = .working("Connexion…")
        step = .login
        // Première visite : Okta pose ses cookies de session (dont celui de l'appareil s'il manque).
        _ = try await send(URLRequest(url: MyAir.authorizeURL))
        let (code, json) = try await post(MyAir.authnURL, json: ["username": email, "password": password], step: .login)
        switch json["status"] as? String {
        case "SUCCESS":
            guard let sessionToken = json["sessionToken"] as? String else {
                throw MyAirError(step: .login, detail: "réponse sans jeton de session")
            }
            try await finish(sessionToken: sessionToken)
        case "MFA_REQUIRED" where !allowCode:
            throw MyAirError(step: .login, detail: "myAir redemande un code : ouvre Configuration › Apnée du sommeil")
        case "MFA_REQUIRED":
            guard let stateToken = json["stateToken"] as? String else {
                throw MyAirError(step: .login, detail: "réponse sans jeton d'état")
            }
            let factors = (json["_embedded"] as? [String: Any])?["factors"] as? [[String: Any]]
            let link = (((factors?.first?["_links"] as? [String: Any])?["verify"]) as? [String: Any])?["href"] as? String
            let base = link ?? MyAir.okta.appendingPathComponent("api/v1/authn/factors/\(MyAir.emailFactor)/verify").absoluteString
            guard let url = URL(string: base + "?rememberDevice=true") else {
                throw MyAirError(step: .sendCode, detail: "lien de vérification illisible")
            }
            // Un code vide demande à myAir d'envoyer le code par e-mail.
            status = .working("Envoi du code…")
            let (sent, answer) = try await post(url, json: ["passCode": "", "stateToken": stateToken], step: .sendCode)
            if sent >= 400 { throw MyAirError(step: .sendCode, detail: Self.detail(answer, sent)) }
            mfa = (url, stateToken)
            status = .needsCode
        default:
            throw MyAirError(step: .login, detail: Self.detail(json, code))
        }
    }

    /// Jeton de session → code d'autorisation (PKCE) → jeton d'accès → nuits.
    private func finish(sessionToken: String) async throws {
        saveDeviceCookie()
        status = .working("Autorisation…")
        step = .authorize
        let pkce = MyAir.PKCE.random()
        var components = URLComponents(url: MyAir.authorizeURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = MyAir.formEncode([
            ("client_id", MyAir.clientID), ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"),
            ("prompt", "none"), ("redirect_uri", MyAir.redirect), ("response_mode", "fragment"),
            ("response_type", "code"), ("sessionToken", sessionToken), ("scope", "openid profile email"),
            ("state", "abcdef"),
        ])
        let (_, response) = try await send(URLRequest(url: components.url!))
        let authorization = try MyAir.authorizationCode(fromLocation: response.value(forHTTPHeaderField: "Location")).get()

        var request = URLRequest(url: MyAir.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(MyAir.formEncode([
            ("client_id", MyAir.clientID), ("redirect_uri", MyAir.redirect), ("grant_type", "authorization_code"),
            ("code_verifier", pkce.verifier), ("code", authorization),
        ]).utf8)
        step = .token
        let (data, tokenResponse) = try await send(request)
        let json = Self.json(data)
        guard let access = json["access_token"] as? String else {
            throw MyAirError(step: .token, detail: Self.detail(json, tokenResponse.statusCode))
        }
        accessToken = access
        country = (json["id_token"] as? String).flatMap(MyAir.countryID)
        try await fetchNights()
    }

    private func fetchNights() async throws {
        guard let accessToken else { throw MyAirError(step: .sleepRecords, detail: "pas de session") }
        status = .working("Lecture des nuits…")
        step = .sleepRecords
        var request = URLRequest(url: MyAir.graphQL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "operationName": "GetPatientSleepRecords", "variables": [String: Any](),
            "query": MyAir.sleepRecordsQuery(today: .now),
        ])
        let headers = [
            "x-api-key": MyAir.apiKey, "Authorization": "Bearer \(accessToken)", "rmdhandsetid": MyAir.handsetID,
            "rmdlanguage": "fr", "rmdhandsetmodel": "Chrome", "rmdhandsetosversion": "127.0", "rmdproduct": "myAir EU",
            "rmdappversion": "1.0.0", "rmdhandsetplatform": "Web", "rmdcountry": country ?? "FR",
        ]
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await send(request)
        do {
            report = try MyAir.decodeReport(data)
            if let nights = report?.nights, !nights.isEmpty { store?.mergeSleepNights(nights) }
        } catch let error as MyAirError {
            throw error
        } catch {
            throw MyAirError(step: .sleepRecords, detail: Self.detail(Self.json(data), response.statusCode))
        }
        status = .connected(at: .now)
    }

    // MARK: - Réseau

    /// Session à part : ses propres cookies (en mémoire) et aucune redirection suivie,
    /// pour lire le code dans l'en-tête `Location`.
    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        if let cookie = Keychain.get(deviceCookieKey).flatMap(deviceCookie) {
            configuration.httpCookieStorage?.setCookie(cookie)
        }
        return URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    private static func deviceCookie(_ value: String) -> HTTPCookie? {
        HTTPCookie(properties: [
            .domain: MyAir.okta.host!, .path: "/", .name: "DT", .value: value, .secure: "TRUE",
            .expires: Date.now.addingTimeInterval(365 * 86_400),
        ])
    }

    /// Garde le cookie « appareil connu » d'Okta, pour ne pas redemander de code aux prochaines connexions.
    private func saveDeviceCookie() {
        guard isEnabled else { return }
        let cookies = session.configuration.httpCookieStorage?.cookies(for: MyAir.okta) ?? []
        if let device = cookies.first(where: { $0.name == "DT" }) {
            Keychain.set(device.value, for: Self.deviceCookieKey)
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // Désactivé : rien ne part, et rien ne reprend après la réponse.
        guard isEnabled else { throw CancellationError() }
        var request = request
        request.setValue(MyAir.userAgent, forHTTPHeaderField: "User-Agent")
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        let (data, response) = try await session.data(for: request)
        guard isEnabled else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private func post(_ url: URL, json body: [String: Any], step: MyAirError.Step) async throws -> (Int, [String: Any]) {
        self.step = step
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await send(request)
        return (response.statusCode, Self.json(data))
    }

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Message de myAir, ou à défaut le code HTTP.
    private static func detail(_ json: [String: Any], _ code: Int) -> String {
        MyAir.errorSummary(json) ?? "réponse inattendue (HTTP \(code))"
    }

    /// Désactivation : identifiants, cookies et nuits effacés.
    private func forget() {
        Keychain.set("", for: Self.emailKey)
        Keychain.set("", for: Self.passwordKey)
        Keychain.set("", for: Self.deviceCookieKey)
        session.invalidateAndCancel()
        session = Self.makeSession()
        accessToken = nil
        country = nil
        mfa = nil
        report = nil
        status = .notConnected
    }
}

/// Refuse toute redirection : la réponse 302 d'Okta est rendue telle quelle.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
