import CryptoKit
import Foundation

/// Lecture du compte myAir (ResMed) : constantes de la région Europe et calculs sans réseau.
///
/// L'API n'est pas publique et ResMed peut la changer à tout moment : les valeurs de l'app web myAir
/// (documentées par des projets communautaires comme l'intégration Home Assistant) sont saisies par l'utilisateur.
/// La connexion elle-même est dans `MyAirService`.
enum MyAir {
    static let okta = URL(string: "https://id.resmed.eu")!
    // Valeurs propres à l'app web myAir : elles ne sont pas écrites dans ce dépôt. Chaque utilisateur les saisit
    // lui-même (Configuration › Apnée du sommeil (myAir) › Réglages techniques) ; elles restent dans le Trousseau.
    static let authServerKey = "myair.cfg.authServer"
    static let clientIDKey = "myair.cfg.clientID"
    static let emailFactorKey = "myair.cfg.emailFactor"
    static let apiKeyKey = "myair.cfg.apiKey"
    private static let handsetKey = "myair.cfg.handsetID"

    static var authServer: String { Keychain.get(authServerKey) ?? "" }
    static var clientID: String { Keychain.get(clientIDKey) ?? "" }
    /// Facteur « code par e-mail », si myAir n'indique pas son propre lien de vérification (facultatif).
    static var emailFactor: String { Keychain.get(emailFactorKey) ?? "" }
    static var apiKey: String { Keychain.get(apiKeyKey) ?? "" }
    static let graphQL = URL(string: "https://graphql.hyperdrive.resmed.eu/graphql")!
    static let redirect = "https://myair.resmed.eu"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/127.0 Safari/537.36"
    /// Identifiant d'appareil propre à cette installation, tiré au sort la première fois.
    static var handsetID: String {
        if let saved = Keychain.get(handsetKey), !saved.isEmpty { return saved }
        let fresh = UUID().uuidString.lowercased()
        Keychain.set(fresh, for: handsetKey)
        return fresh
    }

    /// Les réglages indispensables à la connexion sont saisis.
    static var isConfigured: Bool { !authServer.isEmpty && !clientID.isEmpty && !apiKey.isEmpty }

    static var authorizeURL: URL { okta.appendingPathComponent("oauth2/\(authServer)/v1/authorize") }
    static var tokenURL: URL { okta.appendingPathComponent("oauth2/\(authServer)/v1/token") }
    static var authnURL: URL { okta.appendingPathComponent("api/v1/authn") }

    // MARK: - PKCE

    /// Couple vérificateur / défi de la connexion OAuth (S256).
    struct PKCE: Equatable {
        let verifier: String
        let challenge: String

        /// Vérificateur tiré de 40 octets aléatoires, réduit aux lettres et chiffres.
        static func random() -> PKCE {
            var bytes = [UInt8](repeating: 0, count: 40)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            let verifier = String(base64URL(Data(bytes)).filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
            return PKCE(verifier: verifier)
        }

        init(verifier: String) {
            self.verifier = verifier
            challenge = MyAir.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        }
    }

    /// Base64 « URL » sans les `=` de fin.
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Encodage et réponses d'Okta

    /// Paramètres encodés pour une URL ou un formulaire. Seuls lettres, chiffres et `-._~`
    /// restent tels quels : un `+` laissé en clair serait lu comme une espace.
    static func formEncode(_ parameters: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return parameters.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    /// Code d'autorisation porté par le fragment de l'en-tête `Location`
    /// (`https://myair.resmed.eu#code=…&state=…`), ou l'erreur annoncée à sa place.
    static func authorizationCode(fromLocation location: String?) -> Result<String, MyAirError> {
        var fragment = ""
        if let location, let hash = location.firstIndex(of: "#") {
            fragment = String(location[location.index(after: hash)...])
        }
        var values: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let name = parts.first else { continue }
            let value = parts.count > 1 ? parts[1] : ""
            values[name] = (value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding) ?? value
        }
        if let code = values["code"], !code.isEmpty { return .success(code) }
        return .failure(MyAirError(step: .authorize, detail: values["error"] ?? "pas de code"))
    }

    /// Pays du compte (`myAirCountryId`), lu dans la partie centrale du jeton d'identité.
    static func countryID(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["myAirCountryId"] as? String
    }

    /// Message d'erreur d'une réponse : celui d'Okta, de GraphQL ou du serveur de jetons.
    static func errorSummary(_ json: [String: Any]) -> String? {
        if let summary = json["errorSummary"] as? String { return summary }
        if let errors = json["errors"] as? [[String: Any]] {
            let messages = errors.compactMap { $0["message"] as? String }
            if !messages.isEmpty { return messages.joined(separator: " ; ") }
        }
        if let description = json["error_description"] as? String { return description }
        return json["status"] as? String
    }

    // MARK: - Nuits

    /// Requête GraphQL des nuits du 30e jour passé à aujourd'hui, et de l'appareil.
    static func sleepRecordsQuery(today: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let start = calendar.date(byAdding: .day, value: -30, to: today) ?? today
        return """
        query GetPatientSleepRecords { getPatientWrapper {
            fgDevices { localizedName lastSleepDataReportTime }
            sleepRecords(startMonth: "\(formatter.string(from: start))", endMonth: "\(formatter.string(from: today))") { items {
                startDate totalUsage sleepScore usageScore ahiScore maskScore leakScore ahi maskPairCount leakPercentile } } } }
        """
    }

    /// Appareil et nuits lus dans la réponse GraphQL, les nuits de la plus récente à la plus ancienne.
    static func decodeReport(_ data: Data) throws -> MyAirReport {
        let response = try JSONDecoder().decode(GraphQLResponse.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            throw MyAirError(step: .sleepRecords, detail: errors.compactMap(\.message).joined(separator: " ; "))
        }
        guard let wrapper = response.data?.getPatientWrapper else {
            throw MyAirError(step: .sleepRecords, detail: "réponse sans données")
        }
        return MyAirReport(devices: wrapper.fgDevices ?? [],
                           nights: (wrapper.sleepRecords?.items ?? []).sorted { $0.startDate > $1.startDate })
    }

    private struct GraphQLResponse: Decodable {
        struct Message: Decodable { let message: String? }
        struct Payload: Decodable { let getPatientWrapper: Wrapper? }
        struct Wrapper: Decodable {
            let fgDevices: [MyAirDevice]?
            let sleepRecords: Records?
        }
        struct Records: Decodable { let items: [MyAirNight]? }
        let data: Payload?
        let errors: [Message]?
    }

    /// Durée d'utilisation du masque : 432 minutes → « 7 h 12 ».
    static func usageText(minutes: Double?) -> String {
        let total = Int((minutes ?? 0).rounded())
        return "\(total / 60) h \(String(format: "%02d", total % 60))"
    }

    /// Heure du dernier relevé de l'appareil (ISO 8601, avec ou sans millisecondes).
    static func reportDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// Appareil de pression positive déclaré sur le compte.
struct MyAirDevice: Decodable, Equatable {
    let localizedName: String?
    let lastSleepDataReportTime: String?
}

/// Une nuit telle que myAir la résume. Les valeurs absentes restent `nil`.
struct MyAirNight: Codable, Equatable, Identifiable {
    /// Jour du début de la nuit, `aaaa-mm-jj`.
    let startDate: String
    /// Minutes de masque.
    let totalUsage: Double?
    let sleepScore: Double?
    let usageScore: Double?
    let ahiScore: Double?
    let maskScore: Double?
    let leakScore: Double?
    /// Index d'apnées-hypopnées (événements par heure).
    let ahi: Double?
    /// Nombre de poses du masque.
    let maskPairCount: Double?
    /// Fuites, en pourcentage.
    let leakPercentile: Double?

    var id: String { startDate }

    /// Jour de la nuit à midi, heure locale (évite un décalage d'un jour à l'affichage).
    var date: Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: startDate).flatMap { Calendar.current.date(byAdding: .hour, value: 12, to: $0) }
    }
}

struct MyAirReport: Equatable {
    var devices: [MyAirDevice]
    var nights: [MyAirNight]
}

/// Échec d'une étape de la connexion, avec le message de myAir.
struct MyAirError: Error, Equatable {
    enum Step: String {
        case login = "connexion"
        case sendCode = "envoi du code"
        case verifyCode = "vérification du code"
        case authorize = "autorisation"
        case token = "jeton"
        case sleepRecords = "lecture des nuits"
    }

    let step: Step
    /// Message renvoyé par myAir, tel quel.
    let detail: String

    /// « Échec à l'étape « connexion » : e-mail ou mot de passe refusé (Authentication failed). »
    var message: String {
        let known: [String: String] = [
            "Authentication failed": "e-mail ou mot de passe refusé",
            "Invalid Passcode/Answer": "code incorrect",
            "Your passcode doesn't match our records. Please try again.": "code incorrect",
            "login_required": "session refusée, reconnecte-toi",
            "Unauthorized": "accès refusé",
            // Statuts Okta renvoyés tels quels quand la connexion ne peut pas aboutir.
            "LOCKED_OUT": "compte verrouillé par ResMed, réessaie plus tard ou réinitialise le mot de passe",
            "PASSWORD_EXPIRED": "mot de passe expiré, change-le sur le site myAir",
            "PASSWORD_WARN": "mot de passe bientôt expiré, change-le sur le site myAir",
            "PASSWORD_RESET": "mot de passe à réinitialiser sur le site myAir",
            "RECOVERY": "réinitialisation du mot de passe en cours, termine-la sur le site myAir",
            "SUSPENDED": "compte suspendu, contacte ResMed",
            "MFA_ENROLL": "double authentification à configurer sur le site myAir",
            "MFA_ENROLL_ACTIVATE": "double authentification à configurer sur le site myAir",
            "Invalid token provided": "code expiré, demande un nouveau code",
        ]
        let text = known[detail].map { "\($0) (\(detail))" } ?? detail
        return "Échec à l'étape « \(step.rawValue) » : \(text)."
    }

    /// Session ou jeton refusé : seul cas où se reconnecter peut aider.
    var isUnauthorized: Bool {
        detail.localizedCaseInsensitiveContains("unauthorized") || detail.contains("HTTP 401")
            || detail.localizedCaseInsensitiveContains("expired")
    }

    /// Toute erreur rattachée à l'étape en cours ; celles de myAir gardent leur propre étape.
    static func from(_ error: Error, step: Step) -> MyAirError {
        if let known = error as? MyAirError { return known }
        guard let url = error as? URLError else { return MyAirError(step: step, detail: error.localizedDescription) }
        switch url.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return MyAirError(step: step, detail: "pas de réseau")
        case .timedOut:
            return MyAirError(step: step, detail: "délai dépassé")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .secureConnectionFailed:
            return MyAirError(step: step, detail: "certificat du serveur refusé")
        case .badServerResponse:
            return MyAirError(step: step, detail: "réponse illisible")
        default:
            return MyAirError(step: step, detail: url.localizedDescription)
        }
    }
}
