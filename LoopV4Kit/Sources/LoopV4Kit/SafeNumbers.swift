import Foundation

// Conversions sûres d'un Double en Int : `Int(x)` fait planter l'app si x est infini, NaN ou hors des bornes
// d'Int. Une valeur lue dans un fichier (même corrompu mais décodable) ou calculée à partir d'une telle valeur
// passe toujours par ici avant d'être convertie.

public enum SafeNumbers {
    /// Au-delà, la valeur est considérée comme incohérente (bien en deçà de la limite d'Int).
    public static let limit = 1e15

    /// Entier tronqué, ou nil si la valeur n'est pas finie ou dépasse ±1e15.
    public static func int(_ value: Double) -> Int? {
        guard value.isFinite, abs(value) < limit else { return nil }
        return Int(value)
    }

    /// Entier arrondi au plus proche, ou nil (voir `int`).
    public static func rounded(_ value: Double) -> Int? {
        int(value.rounded())
    }

    /// Texte d'un entier arrondi, ou `fallback` si la valeur est incohérente.
    public static func text(_ value: Double, fallback: String = "?") -> String {
        rounded(value).map(String.init) ?? fallback
    }
}
