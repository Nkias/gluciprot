import Foundation

// Garde capteur (demande de Caroline du 15/11/2026) : logique pure. Garde-fou commun à tous les algorithmes : on ne
// dose jamais sur une glycémie qui n'est pas à jour.
// - bolus automatique seulement si la dernière mesure a moins de 5 min (2 min d'abord, élargi par Caroline le
//   15/11/2026) ; au-delà, le bolus est retenu et une alerte part ;
// - plus de 10 min sans mesure alors que la glycémie était haute : bolus bloqués, message pour décider soi-même ;
// - plus de 20 min : toujours bloqués, message avec un bip ;
// - plus de 20 min sans mesure (30/11/2026, avant : une heure), ou capteur retiré : passage d'office en boucle
//   ouverte (la basale programmée seule, plus rien d'automatique). Retour AUTOMATIQUE au mode d'avant (fermée ou
//   semi-fermée) après 15 min de mesures régulières : 3 mesures au moins, sans saut de plus de 50 mg/dL
//   (décision du 30/11/2026, changement de capteur). Un changement de mode fait à la main entre-temps l'emporte.
public enum SensorGuard {
    public static let bolusFreshness: TimeInterval = 5 * 60
    public static let warnAfter: TimeInterval = 10 * 60
    public static let beepAfter: TimeInterval = 20 * 60
    public static let openLoopAfter: TimeInterval = 20 * 60
    /// Retour au mode d'avant : mesures régulières depuis au moins ce délai.
    public static let resumeAfter: TimeInterval = 15 * 60
    public static let resumeMinimumReadings = 3
    /// Saut entre deux mesures qui fait douter d'un capteur neuf.
    public static let resumeMaximumJump = 50.0
    /// « Toujours trop haut » : dernière glycémie connue au-dessus de ce seuil, en mg/dL.
    public static let highGlucose = 180.0
    /// Délai minimal entre deux messages « capteur sans mise à jour ».
    public static let warningInterval: TimeInterval = 10 * 60

    /// Un bolus automatique peut-il partir ? `glucoseAge` : âge de la dernière mesure, nil si aucune.
    public static func allowsAutomaticBolus(glucoseAge: TimeInterval?) -> Bool {
        guard let glucoseAge, glucoseAge.isFinite else { return false }
        return glucoseAge >= -60 && glucoseAge < bolusFreshness
    }

    public enum Warning: Equatable, Sendable { case message, messageWithBeep }

    /// Message à donner quand le capteur ne se met plus à jour alors que la glycémie était haute.
    public static func warning(glucoseAge: TimeInterval?, lastGlucose: Double?) -> Warning? {
        guard let glucoseAge, let lastGlucose, lastGlucose > highGlucose, glucoseAge > warnAfter else { return nil }
        return glucoseAge > beepAfter ? .messageWithBeep : .message
    }

    /// Le capteur est-il revenu ? Mesures des 15 dernières minutes : au moins 3, la plus ancienne il y a 10 min ou plus,
    /// la dernière de moins de 5 min, valeurs plausibles (40 à 400) et sans saut de plus de 50 mg/dL entre deux.
    public static func canResume(glucose: [GlucosePoint], now: Date) -> Bool {
        let recent = glucose.filter { $0.date <= now.addingTimeInterval(60) && now.timeIntervalSince($0.date) <= resumeAfter }
            .sorted { $0.date < $1.date }
        guard recent.count >= resumeMinimumReadings, let first = recent.first, let last = recent.last,
              last.date.timeIntervalSince(first.date) >= resumeAfter - 5 * 60,
              now.timeIntervalSince(last.date) < bolusFreshness else { return false }
        guard recent.allSatisfy({ $0.mgdl.isFinite && (40...400).contains($0.mgdl) }) else { return false }
        return zip(recent, recent.dropFirst()).allSatisfy { abs($1.mgdl - $0.mgdl) <= resumeMaximumJump }
    }

    /// Faut-il repasser en boucle ouverte ? Capteur retiré, ou plus de 20 min sans mesure.
    public static func mustOpenLoop(hasSensor: Bool, glucoseAge: TimeInterval?) -> Bool {
        guard hasSensor else { return true }
        guard let glucoseAge else { return false }   // âge inconnu (lancement) : jugé à la prochaine vérification
        return glucoseAge > openLoopAfter
    }

    private static func minutes(_ age: TimeInterval) -> String { "\(Int((age / 60).rounded(.down))) min" }

    public static let heldTitle = "Bolus retenu : glycémie pas à jour"

    /// Alerte d'un bolus automatique retenu parce que la dernière mesure a plus de 5 min.
    public static func heldBody(glucoseAge: TimeInterval?) -> String {
        (glucoseAge.map { "La dernière glycémie date de \(minutes($0))." } ?? "Aucune glycémie récente.")
            + " L'algorithme voulait envoyer un bolus : il ne part pas tant que le capteur n'est pas à jour (moins de 5 min). "
            + "Si tu veux l'envoyer quand même, fais-le toi-même : Loop › Bolus."
    }

    public static let warningTitle = "Capteur sans mise à jour : bolus bloqués"

    public static func warningBody(glucoseAge: TimeInterval, lastGlucose: Double) -> String {
        "Dernière glycémie : \(Int(lastGlucose.rounded())) mg/dL il y a \(minutes(glucoseAge)). Aucun bolus automatique tant que le capteur n'est pas à jour. "
            + "Vérifie ta glycémie, puis décide toi-même d'un bolus : Loop › Bolus."
    }

    public static let openLoopTitle = "Passage en boucle ouverte"

    public static func openLoopBody(hasSensor: Bool) -> String {
        (hasSensor ? "Aucune glycémie depuis plus de 20 min." : "Le capteur n'est plus actif.")
            + " Gluciprote est repassé en boucle ouverte : seule la basale programmée continue, plus rien d'automatique. "
            + "Quand le capteur donnera 15 min de mesures régulières, Loop reviendra seul au mode d'avant."
    }
}

/// Mode à rétablir après un passage en boucle ouverte pour capteur muet (30/11/2026).
public final class SensorRecoveryStore: @unchecked Sendable {
    static let modeKey = "loopv4.sensorRecovery.mode"
    static let dateKey = "loopv4.sensorRecovery.openedAt"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    /// Mode d'avant et heure du passage en ouverte ; nil s'il n'y a rien à rétablir.
    public var pending: (mode: LoopMode, openedAt: Date)? {
        guard let raw = defaults.string(forKey: Self.modeKey), let mode = LoopMode(rawValue: raw), mode != .open,
              let date = defaults.object(forKey: Self.dateKey) as? Date else { return nil }
        return (mode, date)
    }

    public func save(_ mode: LoopMode, openedAt: Date) {
        guard mode != .open else { return clear() }
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(openedAt, forKey: Self.dateKey)
    }

    public func clear() {
        defaults.removeObject(forKey: Self.modeKey)
        defaults.removeObject(forKey: Self.dateKey)
    }

    /// Le mode a-t-il été changé à la main depuis le passage en ouverte ? (alors on ne rétablit rien)
    public static func changedByHand(modeChangedAt: Date?, openedAt: Date) -> Bool {
        guard let modeChangedAt else { return false }
        return modeChangedAt.timeIntervalSince(openedAt) > 5
    }

    public static let resumeTitle = "Capteur revenu : boucle rétablie"

    public static func resumeBody(_ mode: LoopMode) -> String {
        "15 min de mesures régulières : Loop est revenu en \(mode == .closed ? "boucle fermée" : "boucle semi-fermée"), comme avant la coupure du capteur."
    }
}
