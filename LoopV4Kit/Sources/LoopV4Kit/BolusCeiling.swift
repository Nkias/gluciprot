import Foundation

// Plafond de bolus (demande de Caroline du 15/11/2026) : pas plus de 25 U de bolus au total sur 3 h sans une
// validation manuelle. Logique pure. Garde-fou commun à tous les algorithmes.
// - bolus automatique qui ferait dépasser : non envoyé, alerte « à valider toi-même » ;
// - bolus manuel qui ferait dépasser : deuxième confirmation à l'écran avant l'envoi ;
// - total inconnu (doses illisibles) : traité comme un dépassement (dans le doute, on demande).
public enum BolusCeiling {
    public static let limit = 25.0
    public static let window: TimeInterval = 3 * 3600
    /// Délai minimal entre deux alertes de bolus automatique retenu.
    public static let alertInterval: TimeInterval = 15 * 60

    public static func exceeds(recent: Double?, units: Double) -> Bool {
        guard let recent, recent.isFinite, units.isFinite else { return true }
        return recent + units > limit + 0.0001
    }

    private static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded).replacingOccurrences(of: ".", with: ",")
    }

    private static func recentText(_ recent: Double?) -> String {
        recent.map { "Déjà \(number($0)) U de bolus sur les 3 dernières heures." } ?? "Le total des 3 dernières heures n'a pas pu être lu."
    }

    public static let title = "Bolus à valider : plafond de 25 U sur 3 h"

    /// Alerte d'un bolus automatique retenu.
    public static func blockedBody(units: Double, recent: Double?) -> String {
        "L'algorithme veut envoyer \(number(units)) U, retenu par la règle de sécurité. \(recentText(recent)) "
            + "Pour l'envoyer, valide-le toi-même : Loop › Bolus."
    }

    /// Deuxième confirmation d'un bolus manuel.
    public static func confirmBody(units: Double, recent: Double?) -> String {
        "\(recentText(recent)) Avec ce bolus de \(number(units)) U, le plafond de sécurité de 25 U sur 3 h est dépassé. Tu confirmes l'envoi ?"
    }
}
