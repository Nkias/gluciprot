import Foundation

/// Légende de la courbe du cœur de la journée (calcul pur).
enum HeartCurve {
    /// « Entre 52 et 148 bpm · repos 58 bpm » ; sans « · repos » s'il manque ; nil sans point.
    static func caption(points: [StatBucket], resting: Double?) -> String? {
        guard !points.isEmpty else { return nil }
        let low = points.map { $0.minimum ?? $0.average }.min() ?? 0
        let high = points.map { $0.maximum ?? $0.average }.max() ?? 0
        var text = "Entre \(low.fr(0)) et \(high.fr(0)) bpm"
        if let resting { text += " · repos \(resting.fr(0)) bpm" }
        return text
    }

    /// Découpe la série aux trous de mesure (montre retirée ou en charge) : une nouvelle série dès que deux
    /// points consécutifs sont séparés de plus de `maxGap`, pour ne pas tracer de segment droit sur du vide.
    static func segments(points: [StatBucket], maxGap: TimeInterval = 30 * 60) -> [[StatBucket]] {
        var result: [[StatBucket]] = []
        for point in points.sorted(by: { $0.start < $1.start }) {
            if let last = result.last?.last, point.start.timeIntervalSince(last.end) <= maxGap {
                result[result.count - 1].append(point)
            } else {
                result.append([point])
            }
        }
        return result
    }
}
