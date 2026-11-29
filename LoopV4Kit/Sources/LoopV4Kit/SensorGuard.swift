import Foundation

// Garde capteur (demande de Caroline du 15/11/2026) : logique pure. Garde-fou commun à tous les algorithmes : on ne
// dose jamais sur une glycémie qui n'est pas à jour.
// - bolus automatique seulement si la dernière mesure a moins de 5 min (2 min d'abord, élargi par Caroline le
//   15/11/2026) ; au-delà, le bolus est retenu et une alerte part ;
// - plus de 10 min sans mesure alors que la glycémie était haute : bolus bloqués, message pour décider soi-même ;
// - plus de 20 min : toujours bloqués, message avec un bip ;
// - plus d'une heure sans mesure, ou capteur retiré : passage d'office en boucle ouverte (la basale programmée
//   continue, plus aucun bolus automatique) ; le retour en semi-fermée ou fermée est manuel.
public enum SensorGuard {
    public static let bolusFreshness: TimeInterval = 5 * 60
    public static let warnAfter: TimeInterval = 10 * 60
    public static let beepAfter: TimeInterval = 20 * 60
    public static let openLoopAfter: TimeInterval = 60 * 60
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

    /// Faut-il repasser en boucle ouverte ? Capteur retiré, ou plus d'une heure sans mesure.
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
        (hasSensor ? "Aucune glycémie depuis plus d'une heure." : "Le capteur n'est plus actif.")
            + " Gluciprote est repassé en boucle ouverte : la basale programmée continue, plus aucun bolus automatique. "
            + "Quand le capteur est revenu, repasse toi-même en semi-fermée ou en fermée."
    }
}
