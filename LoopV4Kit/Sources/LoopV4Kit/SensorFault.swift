import Foundation

/// « Capteur défaillant », déclaré par l'utilisateur (demandes des 16/11/2026) : le capteur donne des valeurs fausses.
/// Tant que la déclaration tient :
/// - la boucle passe d'elle-même en boucle ouverte (`LoopModeStore.mode` renvoie `.open`) ; le mode choisi reste
///   enregistré et revient dès que la déclaration est levée ;
/// - aucun bolus automatique ne part, et la garde anti-hypo ne lit plus le capteur : la glycémie se saisit à la main
///   (mesure au doigt), valable `manualGlucoseValidity` pour calculer une dose.
/// La déclaration ne tombe jamais seule : seul l'utilisateur dit que le capteur remarche (décision du 16/11/2026 :
/// une fin automatique refermerait la boucle sur un capteur peut-être encore faux).
public final class SensorFaultStore: @unchecked Sendable {
    public static let key = "loopv4.sensorFault.since"
    public static let didChange = Notification.Name("LoopV4SensorFaultDidChange")
    /// Durée pendant laquelle une glycémie saisie à la main sert à calculer une dose.
    public static let manualGlucoseValidity: TimeInterval = 15 * 60

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    /// Début de la déclaration en cours, nil s'il n'y en a pas.
    public func since(now: Date) -> Date? {
        let stored = defaults.double(forKey: Self.key)
        guard stored > 0 else { return nil }
        // Horloge reculée depuis la déclaration : elle tient quand même (rester ouvert est le côté sûr).
        return min(Date(timeIntervalSince1970: stored), now)
    }

    public func isActive(now: Date) -> Bool { since(now: now) != nil }

    public func declare(now: Date) {
        defaults.set(now.timeIntervalSince1970, forKey: Self.key)
        notify()
    }

    public func clear() {
        defaults.removeObject(forKey: Self.key)
        notify()
    }

    /// Le mode en vigueur change avec la déclaration : ceux qui suivent le mode sont prévenus aussi.
    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        NotificationCenter.default.post(name: LoopModeStore.didChange, object: nil)
    }

    /// Une glycémie saisie à la main à `enteredAt` sert-elle encore à calculer une dose ?
    public static func manualGlucoseIsFresh(enteredAt: Date?, now: Date) -> Bool {
        guard let enteredAt else { return false }
        let age = now.timeIntervalSince(enteredAt)
        return age >= -60 && age <= manualGlucoseValidity
    }

    public static let bolusRefusal = "capteur déclaré défaillant : aucun bolus automatique"
}
