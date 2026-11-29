import Foundation

/// Événement de glycémie qui reste actif tant que la sortie de zone n'est pas franchie.
enum GlucoseEvent: String, Codable, Hashable {
    case high
    case low
}

/// Règles de l'îlot dynamique : seuils, couleurs, événements (valeurs en mg/dL).
enum IslandRules {
    static let highEntry = 200.0
    static let highExit = 180.0
    static let lowEntry = 80.0
    static let lowExit = 90.0
    /// Au-delà de ce délai, la mesure est considérée comme périmée.
    static let staleAfter: TimeInterval = 15 * 60

    /// Niveau (donc couleur) d'une mesure à l'instant `now`.
    static func level(mgdl: Double, measuredAt: Date, now: Date) -> IslandLevel {
        if now.timeIntervalSince(measuredAt) > staleAfter { return .stale }
        if mgdl <= lowEntry { return .low }
        if mgdl <= highExit { return .inRange }
        if mgdl <= highEntry { return .aboveRange }
        return .high
    }

    /// Événement en cours, avec hystérésis : on entre au-delà du seuil d'entrée
    /// et on ne sort qu'une fois revenu au-delà du seuil de sortie.
    static func glucoseEvent(previous: GlucoseEvent?, mgdl: Double) -> GlucoseEvent? {
        if mgdl > highEntry { return .high }
        if mgdl <= lowEntry { return .low }
        switch previous {
        case .high where mgdl > highExit: return .high
        case .low where mgdl <= lowExit: return .low
        default: return nil
        }
    }

    /// Sans mesure fraîche depuis plus de ce délai, l'événement précédent est oublié.
    static let forgetAfter: TimeInterval = 60 * 60

    /// Événement en cours d'après la dernière mesure du capteur : mesure fraîche, on la juge ;
    /// entre 15 min et 1 h, l'événement n'est ni ouvert ni fermé ; au-delà (ou sans mesure), il est oublié.
    static func currentEvent(previous: GlucoseEvent?, latest: GlucoseReading?, now: Date) -> GlucoseEvent? {
        guard let latest else { return nil }
        let age = now.timeIntervalSince(latest.date)
        if age <= staleAfter { return glucoseEvent(previous: previous, mgdl: latest.mgdl) }
        return age <= forgetAfter ? previous : nil
    }
}
