import Foundation

/// Dernière prévision de l'algorithme qui pilote la pompe (sur mesure ou Trio), pour le graphique de l'écran Loop :
/// elle y est tracée en couleur, celle de Loop en gris. Affichage seulement : elle ne sert à aucune dose.
public final class PilotForecastStore: @unchecked Sendable {
    public static let shared = PilotForecastStore()
    /// Prévision sur mesure calculée à chaque boucle avec les doses de Loop, qu'elle pilote ou non (onglet Prévision).
    public static let custom = PilotForecastStore()

    public struct Forecast: Equatable, Sendable {
        /// Nom court de l'algorithme : « Gluciprote », « Trio ».
        public var name: String
        public var points: [GlucosePoint]
        public var date: Date
    }

    /// Au-delà, la prévision est périmée (la boucle ne tourne plus, ou l'algorithme a changé).
    public static let maxAge: TimeInterval = 15 * 60

    private let lock = NSLock()
    private var stored: Forecast?

    public init() {}

    public func set(name: String, points: [GlucosePoint], date: Date) {
        let valid = points.filter { $0.mgdl.isFinite }
        lock.lock(); defer { lock.unlock() }
        stored = valid.count > 1 ? Forecast(name: name, points: valid, date: date) : nil
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        stored = nil
    }

    /// nil s'il n'y en a pas, ou si elle a plus de 15 min.
    public func current(now: Date) -> Forecast? {
        lock.lock(); defer { lock.unlock() }
        guard let stored, abs(now.timeIntervalSince(stored.date)) <= Self.maxAge else { return nil }
        return stored
    }

    /// Courbe ramenée à un point toutes les `step` secondes à partir de son premier point, sur `horizon` (écran
    /// verrouillé : 10 min, 6 h). Une prévision plus courte que l'horizon (Trio : 4 h) est prolongée à plat par sa
    /// dernière valeur. nil avec moins de deux points valides.
    public static func resampled(_ points: [GlucosePoint], step: TimeInterval = 600,
                                 horizon: TimeInterval = 6 * 3600) -> (start: Date, values: [Double])? {
        let sorted = points.filter { $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        guard sorted.count > 1, step > 0, horizon >= step, let first = sorted.first, let last = sorted.last else { return nil }
        var values: [Double] = []
        var index = 0
        for k in 0...Int(horizon / step) {
            let t = first.date.addingTimeInterval(Double(k) * step)
            if t >= last.date { values.append(last.mgdl); continue }
            while index + 1 < sorted.count - 1, sorted[index + 1].date <= t { index += 1 }
            let a = sorted[index], b = sorted[index + 1]
            let span = b.date.timeIntervalSince(a.date)
            values.append(span > 0 ? a.mgdl + (b.mgdl - a.mgdl) * t.timeIntervalSince(a.date) / span : b.mgdl)
        }
        return (first.date, values)
    }

    /// Titre du graphique de glycémie de l'écran Loop.
    public static func chartTitle(_ forecast: Forecast?) -> String {
        forecast.map { "Glycémie · prévision \($0.name) en couleur, Loop en gris" } ?? "Glycémie"
    }
}
