import Foundation

// Moteur v4-2 : la prévision « sur mesure » (ajustée sur les données d'André, calculée par Gluciprote) décide, la
// prévision officielle de Loop sert de garde-fou. À chaque décision, on prend la plus prudente des deux :
// - correction complète : la plus petite des deux ;
// - seuil de correction : les deux prévisions au-dessus de 180 à 1 h ;
// - verrou V2 (hypo prévue) : l'une OU l'autre sous 90 sur 3 h ;
// - garantie sans repas : la dose qui garde LES DEUX scénarios « insuline seule » au-dessus de 100 sur 4 h.
// Prévision sur mesure absente de l'entrée (`nil` : entrée d'avant la v4-2, reconstitution) : Loop seule, comme en
// v4-1. Présente mais vide ou incomplète (calcul impossible) : aucune dose automatique.

public enum ForecastGuard {
    static let horizonHours = 4.0
    /// La correction vise les points à partir d'1 h : avant, l'insuline n'a presque pas agi.
    static let correctionStartMinutes = 60.0
    static let horizonTolerance = 10.0        // min
    static let maxGap = 15.0                  // min

    /// Points de la prévision dans ]now ; now + 4 h], triés ; nil si incomplète (dernier point avant 4 h − 10 min,
    /// trou de plus de 15 min) ou incohérente (valeur non finie).
    static func window(_ predicted: [GlucosePoint], now: Date) -> [GlucosePoint]? {
        let horizon = now.addingTimeInterval(horizonHours * 3600)
        let points = predicted.filter { $0.date > now && $0.date <= horizon }.sorted { $0.date < $1.date }
        guard let last = points.last, points.allSatisfy({ $0.mgdl.isFinite }),
              last.date >= horizon.addingTimeInterval(-horizonTolerance * 60) else { return nil }
        let dates = [now] + points.map(\.date)
        if zip(dates, dates.dropFirst()).contains(where: { $1.timeIntervalSince($0) > maxGap * 60 }) { return nil }
        return points
    }

    /// Correction complète d'après la prévision sur mesure, en U : pour chaque point entre 1 h et 4 h, l'insuline qui
    /// ramènerait ce point à la cible, sachant qu'à cette heure une dose n'a produit qu'une part de son effet
    /// (courbe d'insuline de Loop) ; on garde la plus petite. Sensibilité des RÉGLAGES, jamais celle de l'ajustement
    /// (« efficace », plus faible : elle donnerait des doses plus fortes). Un point sous le seuil de suspension : 0.
    /// Prévision incomplète ou réglages incohérents : 0.
    /// `curve` : courbe de l'insuline en vigueur maintenant (celle d'une dose donnée maintenant).
    public static func fullCorrection(_ predicted: [GlucosePoint], therapy: TherapyValues, curve: InsulinCurve,
                                      now: Date) -> Double {
        let isf = therapy.sensitivity, target = therapy.target, suspend = therapy.suspendThreshold
        guard isf.isFinite, isf > 0, target.isFinite, suspend.isFinite,
              let points = window(predicted, now: now) else { return 0 }
        if points.contains(where: { $0.mgdl < suspend }) { return 0 }
        let needs = points.compactMap { point -> Double? in
            let minutes = point.date.timeIntervalSince(now) / 60
            guard minutes >= correctionStartMinutes - 0.5 else { return nil }
            let effect = curve.cumulativeEffect(minutes: minutes)
            guard effect > 0 else { return nil }
            return (point.mgdl - target) / (isf * effect)
        }
        guard let smallest = needs.min(), smallest.isFinite else { return 0 }
        return max(0, smallest)
    }

    /// Plus petit point de la prévision dans ]now ; now + `hours`] ; nil sans point.
    static func minimum(_ predicted: [GlucosePoint], now: Date, hours: Double) -> Double? {
        let horizon = now.addingTimeInterval(hours * 3600)
        return predicted.filter { $0.date > now && $0.date <= horizon }.map(\.mgdl).min()
    }

    /// Point le plus proche de now + 1 h, à 10 min près ; nil sinon.
    static func atOneHour(_ predicted: [GlucosePoint], now: Date) -> Double? {
        let target = now.addingTimeInterval(3600)
        guard let point = predicted.filter({ $0.mgdl.isFinite })
            .min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
            abs(point.date.timeIntervalSince(target)) <= 10 * 60 else { return nil }
        return point.mgdl
    }
}
