import Foundation

// Logique pure de la lecture LibreLinkUp, partagée par Gluciprote et par le CGM « Gluciprote (LibreLinkUp) »
// de Loop : lecture des réponses, choix des mesures à transmettre, limitation des requêtes.
// Aucune valeur n'est calculée ni interpolée : seules les mesures du capteur sont transmises, à leur heure.

/// Mesure du capteur telle que LibreLinkUp la donne, en mg/dL, à l'heure du capteur (UTC).
public struct LibreCGMReading: Equatable, Sendable {
    /// `FactoryTimestamp` (UTC). `Timestamp` est l'heure locale du téléphone du capteur : jamais utilisée.
    public let date: Date
    public let mgdl: Double
    /// Flèche LibreLinkUp : 1 = baisse rapide … 3 = stable … 5 = hausse rapide. Seule la mesure actuelle en a une.
    public let trendArrow: Int?
    /// Au-dessus ou au-dessous de la plage de mesure du capteur (« HI » / « LO »), jamais pour une valeur mesurable.
    public let isHigh: Bool
    public let isLow: Bool

    public init(date: Date, mgdl: Double, trendArrow: Int? = nil, isHigh: Bool = false, isLow: Bool = false) {
        self.date = date
        self.mgdl = mgdl
        self.trendArrow = trendArrow
        self.isHigh = isHigh
        self.isLow = isLow
    }

    /// Identifiant stable d'une mesure (sa seconde UTC) : la même mesure relue plusieurs fois n'est gardée qu'une fois.
    public var syncIdentifier: String { "gluciprote-libre-\(Int(date.timeIntervalSince1970))" }

    /// Valeur brute de `LoopKit.GlucoseTrend` (1 = upUpUp … 7 = downDownDown), nil sans flèche connue.
    public var loopTrendRawValue: Int? {
        switch trendArrow {
        case 1: 6 // baisse rapide → downDown
        case 2: 5 // baisse → down
        case 3: 4 // stable → flat
        case 4: 3 // hausse → up
        case 5: 2 // hausse rapide → upUp
        default: nil
        }
    }
}

/// Contenu utile d'une réponse `llu/connections/{id}/graph`.
public struct LibreGraph: Equatable, Sendable {
    /// Toutes les mesures, de la plus ancienne à la plus récente, une seule par seconde.
    public var readings: [LibreCGMReading] = []
    /// Mesure actuelle (`connection.glucoseMeasurement`), avec sa flèche.
    public var current: LibreCGMReading?
    /// Numéro de série du capteur, s'il est donné.
    public var sensorSerial: String?
    /// Mesures écartées car datées de plus de 5 min dans le futur (horloge de l'iPhone ou du téléphone du capteur).
    public var discardedFutureCount = 0
}

enum LibreParsing {
    /// Les horodatages arrivent au format américain ; `FactoryTimestamp` est en UTC.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "M/d/yyyy h:mm:ss a"
        return formatter
    }()

    static func date(_ stamp: String) -> Date? { dateFormatter.date(from: stamp) }

    /// Plage de mesure du FreeStyle Libre, en mg/dL : en dehors, le capteur affiche « HI » ou « LO ».
    static let measurableRange: ClosedRange<Double> = 40...500

    /// Mesure d'un point du graphe ou de la mesure actuelle ; nil si l'heure ou la valeur manque.
    static func reading(from item: [String: Any], withTrend: Bool) -> LibreCGMReading? {
        guard let stamp = item["FactoryTimestamp"] as? String, let date = date(stamp),
              let value = (item["ValueInMgPerDl"] as? NSNumber)?.doubleValue, value > 0 else { return nil }
        // `isHigh` / `isLow` peuvent aussi signaler les seuils d'alerte : ils ne comptent qu'au bord de la plage
        // de mesure (HI / LO). Sinon Loop afficherait « HIGH » ou « LOW » à la place d'une valeur mesurée.
        let isHigh = (item["isHigh"] as? Bool ?? false) && value >= measurableRange.upperBound
        let isLow = (item["isLow"] as? Bool ?? false) && value <= measurableRange.lowerBound
        return LibreCGMReading(date: date, mgdl: value,
                               trendArrow: withTrend ? (item["TrendArrow"] as? NSNumber)?.intValue : nil,
                               isHigh: isHigh, isLow: isLow)
    }

    /// Mesures du graphe et mesure actuelle ; celles datées de plus de 5 min après `now` sont écartées et comptées.
    static func parse(_ graph: [String: Any], now: Date) -> LibreGraph {
        var result = LibreGraph()
        var bySecond: [Int: LibreCGMReading] = [:]
        for item in graph["graphData"] as? [[String: Any]] ?? [] {
            guard let reading = reading(from: item, withTrend: false) else { continue }
            if LibreCGMFeed.isFromTheFuture(reading, now: now) {
                result.discardedFutureCount += 1
            } else {
                bySecond[Int(reading.date.timeIntervalSince1970)] = reading
            }
        }
        let connection = graph["connection"] as? [String: Any]
        if let measurement = connection?["glucoseMeasurement"] as? [String: Any],
           let current = reading(from: measurement, withTrend: true) {
            if LibreCGMFeed.isFromTheFuture(current, now: now) {
                result.discardedFutureCount += 1
            } else {
                // La mesure actuelle, avec sa flèche, remplace un point du graphe à la même seconde.
                bySecond[Int(current.date.timeIntervalSince1970)] = current
                result.current = current
            }
        }
        result.readings = bySecond.values.sorted { $0.date < $1.date }
        if let sensor = connection?["sensor"] as? [String: Any], let serial = sensor["sn"] as? String, !serial.isEmpty {
            result.sensorSerial = serial
        }
        return result
    }

    /// Durée du verrouillage annoncée par LibreLinkUp après trop d'échecs (`data.data.lockout`, en s).
    static func lockout(in json: [String: Any]) -> TimeInterval? {
        let data = json["data"] as? [String: Any]
        let inner = data?["data"] as? [String: Any]
        return ((inner?["lockout"] ?? data?["lockout"]) as? NSNumber)?.doubleValue
    }
}

public enum LibreCGMFeed {
    /// Avance tolérée sur l'horloge de l'iPhone. Au-delà, la mesure est écartée : Loop la refuserait
    /// (`invalidFutureGlucose`), et elle bloquerait toutes les vraies mesures suivantes jusqu'à son heure.
    public static let maxFutureOffset: TimeInterval = 5 * 60

    public static func isFromTheFuture(_ reading: LibreCGMReading, now: Date) -> Bool {
        reading.date > now.addingTimeInterval(maxFutureOffset)
    }

    /// Mesures qui ne sont pas datées du futur, de la plus ancienne à la plus récente.
    public static func validReadings(_ readings: [LibreCGMReading], now: Date) -> [LibreCGMReading] {
        readings.filter { !isFromTheFuture($0, now: now) }.sorted { $0.date < $1.date }
    }

    /// Mesures strictement plus récentes que `after` et pas datées du futur, de la plus ancienne à la plus
    /// récente, sans doublon.
    public static func newReadings(_ readings: [LibreCGMReading], after: Date?, now: Date) -> [LibreCGMReading] {
        var seen = Set<String>()
        return validReadings(readings, now: now)
            .filter { reading in after.map { reading.date > $0 } ?? true }
            .filter { seen.insert($0.syncIdentifier).inserted }
    }
}

/// Limitation des requêtes à LibreLinkUp, qui verrouille le compte 300 s après 3 échecs de connexion.
/// Partagée par toutes les lectures de l'app (et gardée dans l'App Group, pour Gluciprote seule et Loop).
struct LibreBackoff: Codable, Equatable {
    enum Reason: String, Codable {
        /// Identifiant ou mot de passe refusé.
        case unauthorized
        /// Compte verrouillé par LibreLinkUp (429).
        case locked
        /// Autre refus de connexion (conditions à accepter, version trop ancienne…).
        case refused
    }

    /// Une lecture par minute au plus, réussie ou non.
    static let minimumInterval: TimeInterval = 60
    /// Après un refus : 5 min au moins, puis le double à chaque refus suivant, 1 h au plus.
    static let authBackoff: TimeInterval = 5 * 60
    static let maxAuthBackoff: TimeInterval = 60 * 60
    /// Marge ajoutée au verrouillage annoncé par LibreLinkUp.
    static let lockMargin: TimeInterval = 60

    var lastAttempt: Date?
    var blockedUntil: Date?
    var reason: Reason?
    var failures = 0
    /// Identifiant ou mot de passe refusé : plus aucun essai avant une nouvelle saisie.
    /// Optionnel pour relire l'état enregistré par une version d'avant.
    var awaitingCredentials: Bool?

    /// Vrai tant que les identifiants refusés n'ont pas été ressaisis.
    var needsCredentials: Bool { awaitingCredentials == true }

    /// Prochaine requête permise. Un dernier essai daté du futur (horloge de l'iPhone reculée) est ignoré,
    /// sinon plus aucune lecture jusqu'à cette date.
    func nextAllowed(at now: Date) -> Date? {
        let afterAttempt = lastAttempt.flatMap { $0 <= now ? $0.addingTimeInterval(Self.minimumInterval) : nil }
        return [afterAttempt, blockedUntil].compactMap { $0 }.max()
    }

    func canRequest(at now: Date) -> Bool {
        if needsCredentials { return false }
        guard let next = nextAllowed(at: now) else { return true }
        return now >= next
    }

    /// Le refus en cours, s'il dure encore.
    func activeBlock(at now: Date) -> (until: Date, reason: Reason)? {
        guard let blockedUntil, let reason, blockedUntil > now else { return nil }
        return (blockedUntil, reason)
    }

    mutating func recordAttempt(at now: Date) {
        lastAttempt = now
    }

    mutating func recordSuccess() {
        failures = 0
        blockedUntil = nil
        reason = nil
        awaitingCredentials = nil
    }

    /// Connexion refusée. Identifiants refusés : arrêt des essais jusqu'à une nouvelle saisie (un mauvais mot de
    /// passe ne se corrige pas tout seul, et LibreLinkUp verrouille le compte après 3 échecs).
    /// Autre refus (conditions, version…) : attente croissante, jamais moins de 5 min.
    mutating func recordRefusal(_ reason: Reason, at now: Date) {
        failures += 1
        if reason == .unauthorized {
            awaitingCredentials = true
            return
        }
        let delay = min(Self.maxAuthBackoff, Self.authBackoff * pow(2, Double(failures - 1)))
        block(until: now.addingTimeInterval(delay), reason: reason)
    }

    /// Compte verrouillé : la durée annoncée (5 min au moins), plus une marge.
    mutating func recordLock(lockout: TimeInterval?, at now: Date) {
        failures += 1
        let delay = max(lockout ?? 0, Self.authBackoff) + Self.lockMargin
        block(until: now.addingTimeInterval(delay), reason: .locked)
    }

    /// Nouveaux identifiants : un nouvel essai est permis tout de suite, sauf pendant un verrouillage.
    mutating func credentialsChanged(at now: Date) {
        lastAttempt = nil
        failures = 0
        awaitingCredentials = nil
        if activeBlock(at: now)?.reason != .locked {
            blockedUntil = nil
            reason = nil
        }
    }

    private mutating func block(until date: Date, reason: Reason) {
        // Un blocage plus long déjà en cours n'est jamais raccourci.
        if let blockedUntil, blockedUntil > date { return }
        blockedUntil = date
        self.reason = reason
    }
}

/// Session LibreLinkUp gardée dans le trousseau entre deux lancements : l'app ne redonne le mot de passe
/// que lorsque le serveur ne reconnaît plus le jeton, et non à chaque relance.
struct LibreSession: Codable, Equatable {
    /// Compte pour lequel la session a été ouverte : jamais réutilisée pour un autre.
    var email: String
    var token: String
    var accountID: String
    var patientID: String
    var baseURL: URL
    var patientName: String?
    /// Fin de validité annoncée par le serveur, nil si elle ne l'est pas.
    var expires: Date?

    /// Marge avant l'expiration : une session presque finie n'est plus utilisée.
    static let expiryMargin: TimeInterval = 5 * 60

    func isUsable(for email: String, at now: Date) -> Bool {
        let wanted = Self.normalized(email)
        guard !wanted.isEmpty, wanted == Self.normalized(self.email), !token.isEmpty, !patientID.isEmpty else { return false }
        if let expires, expires.timeIntervalSince(now) < Self.expiryMargin { return false }
        return true
    }

    func encoded() -> String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func decode(_ text: String) -> LibreSession? {
        try? JSONDecoder().decode(LibreSession.self, from: Data(text.utf8))
    }

    private static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Mot de passe tel qu'il est enregistré : sans les espaces ni retours à la ligne ajoutés par le clavier
    /// ou un copier-coller au début et à la fin.
    static func cleaned(password: String) -> String {
        password.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// État de la lecture LibreLinkUp de Gluciprote, pour le CGM « Gluciprote (LibreLinkUp) » de Loop.
public struct LibreCGMSnapshot: Sendable {
    /// Identifiants LibreLinkUp enregistrés dans Gluciprote › Configuration › Glycémie › Capteur FreeStyle Libre.
    public var isConfigured: Bool
    /// Mesures du dernier graphe reçu (12 h au plus), de la plus ancienne à la plus récente.
    public var readings: [LibreCGMReading]
    public var sensorSerial: String?
    /// Dernière lecture réussie.
    public var lastSuccess: Date?
    /// Message d'erreur de la dernière lecture, nil si elle a réussi.
    public var problem: String?
    /// Fin du refus ou du verrouillage en cours : aucune requête avant.
    public var blockedUntil: Date?
    /// Identifiant ou mot de passe refusé : plus aucun essai tant qu'ils ne sont pas ressaisis dans Gluciprote.
    public var needsCredentials = false

    /// Session de capteur valide pour Loop : identifiants présents et au moins une lecture réussie.
    public var hasValidSensorSession: Bool { isConfigured && lastSuccess != nil }
}

/// Accès de Loop à la lecture LibreLinkUp de Gluciprote : la même session (`LibreService.shared`), la même
/// limitation (une lecture par minute, attente de 5 min au moins après un refus), jamais une seconde connexion.
@MainActor
public enum GlucoprotLibreCGM {
    public static var isConfigured: Bool { LibreService.shared.isConfigured }

    /// État actuel, sans requête.
    public static var snapshot: LibreCGMSnapshot {
        let libre = LibreService.shared
        let problem: String?
        switch libre.status {
        case .notConfigured: problem = "Identifiants LibreLinkUp absents : à saisir dans Gluciprote › Configuration › Glycémie › Capteur FreeStyle Libre."
        case .failed(let message): problem = message
        case .idle, .syncing, .connected:
            let future = libre.graph?.discardedFutureCount ?? 0
            problem = future > 0 ? "\(future) mesure(s) datée(s) du futur écartée(s) : vérifie l'heure de l'iPhone et celle du téléphone du capteur." : nil
        }
        return LibreCGMSnapshot(isConfigured: libre.isConfigured, readings: libre.graph?.readings ?? [],
                                sensorSerial: libre.graph?.sensorSerial, lastSuccess: libre.lastSuccess,
                                problem: problem, blockedUntil: libre.blockedUntil,
                                needsCredentials: libre.needsCredentials)
    }

    /// Lit LibreLinkUp si la limitation le permet (sinon garde le dernier graphe reçu), ajoute les mesures
    /// aux glycémies de Gluciprote (sans doublon avec celles relues dans Loop), et renvoie l'état.
    public static func refresh() async -> LibreCGMSnapshot {
        await LibreService.shared.sync(into: Glucoprot.shared?.store)
        return snapshot
    }
}
