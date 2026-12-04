import Foundation

/// Prévision « sur mesure » : modèle physiologique simple, ajusté aux données d'André (23/10 → 04/11/2026,
/// paramètres « i10 », portage de scratchpad surmesure2/reference.py ; méthode et résultats :
/// docs/algorithmes/prevision-et-garde-fous.md).
///
///     G(t0 + h) = g0 + M(t0 + h) − M(t0)                                      h = 0, 5, …, 240 min
///     M(t) = Σ repas CSF·C·A(t − date) − Σ doses ISF·U·(1 − R(t − date)) + dérive·t
///     A(x) = 1 − (1 + x/τ)·e^(−x/τ)   (glucides absorbés, gamma d'ordre 2)
///     R    = insuline restante : la courbe de Loop EN VIGUEUR À LA DATE DE LA DOSE (réglage daté)
///
/// Doses : bolus des repas, bolus seuls, bolus automatiques, et basale temporaire NETTE par rapport au programme
/// (tranches de 5 min, négatives sous le programme). La basale programmée n'est pas une dose : elle est dans la
/// dérive. Pas de recalage sur l'écart observé (l'étude du 04/11 ne l'a pas trouvé utile) : une garde signale
/// les moments où la réalité s'écarte durablement du modèle (« prévision incertaine »).
///
/// Paramètres ajustés avec une seule courbe d'insuline (`fittedCurve`) : si une dose de la fenêtre a une autre
/// courbe (nouvelle durée, nouvelle insuline), la prévision est « en apprentissage » (`Result.fitted == false`)
/// et ne doit plus servir aux doses automatiques ; de même dès que la courbe en vigueur change, avant toute dose. Au-delà de 2 h, elle ne fait pas mieux qu'une ligne plate.
/// Tout est calculé en mg/dL, dates en secondes depuis le 01/01/2001.
public enum CustomForecast {
    /// Amplitude efficace de l'insuline, mg/dL par unité. PAS une sensibilité de réglage : ne jamais doser avec.
    static let isf = 10.0
    /// mg/dL par gramme : repas hors dîner (≈ 4,7 g/U) et dîner (≈ 5,1 g/U).
    static let csfDay = 2.13
    static let csfDinner = 1.97
    /// Pic de la vitesse d'absorption des glucides, en minutes (50 % à 49 min, 90 % à 1 h 53).
    static let carbTau = 29.2
    /// Dérive de fond, mg/dL par minute (≈ +1 mg/dL/h), basale programmée comprise.
    static let drift = 0.0165
    /// Courbe d'insuline avec laquelle les paramètres ont été ajustés : Loop « rapide adulte », 4 h, pic 75 min,
    /// délai 10 min. Un paramètre de l'ajustement, pas un réglage : la courbe utilisée est celle de chaque dose.
    static let fittedCurve = LoopForecast.InsulinCurve(actionDuration: 240 * 60, peak: 75 * 60, delay: 600)
    /// Horizon : 49 points de 0 à 240 min ; alertes jugées sur 3 h.
    public static let horizonMinutes = 240
    static let step: TimeInterval = 300
    static let alertMinutes = 180
    static let hypoThreshold = 70.0, hyperThreshold = 250.0
    static let floor = 39.0, ceiling = 400.0
    /// Repas et doses pris en compte : moins de 12 h avant la dernière mesure.
    static let window: TimeInterval = 12 * 3600
    /// Garde : écart d'au moins 20 mg/dL sur 30 min, de même signe à −20, −10 et 0 min.
    static let guardThreshold = 20.0
    static let guardWindow: TimeInterval = 30 * 60
    static let guardChecks: [TimeInterval] = [-20 * 60, -10 * 60, 0]
    /// Une mesure doit exister à moins de 10 min d'un instant contrôlé.
    static let maxReadingGap: TimeInterval = 600

    public struct MealEntry: Equatable {
        public let date: TimeInterval
        public let carbs: Double
        public let dinner: Bool

        public init(date: TimeInterval, carbs: Double, dinner: Bool) {
            self.date = date
            self.carbs = carbs
            self.dinner = dinner
        }
    }

    public struct Dose: Equatable {
        public let date: TimeInterval
        public let units: Double
        /// Date qui choisit la courbe d'insuline : le début de la dose, comme dans Loop (une tranche de basale garde
        /// la courbe du début de sa basale temporaire, même à cheval sur un changement de durée).
        public let curveDate: TimeInterval

        public init(date: TimeInterval, units: Double, curveDate: TimeInterval? = nil) {
            self.date = date
            self.units = units
            self.curveDate = curveDate ?? date
        }
    }

    public enum Guard: String {
        /// La glycémie monte plus que prévu (resucrage ou repas non saisi, sensibilité plus faible).
        case high
        /// La glycémie descend plus que prévu, ou monte moins.
        case low
    }

    public struct Result {
        /// mg/dL, 49 points de 0 à 240 min (pas de 5 min), bornés à [39 ; 400].
        public let points: [Double]
        public let hypo: Bool
        public let hyper: Bool
        public let guardState: Guard?
        /// Écart persistant sur 30 min (mg/dL) ; nil sans mesures suffisantes.
        public let gap30: Double?
        /// false : une dose de la fenêtre a une courbe d'insuline autre que celle de l'ajustement.
        public let fitted: Bool
    }

    /// Part des glucides absorbée `minutes` après le repas.
    static func absorbed(_ minutes: Double) -> Double {
        guard minutes > 0 else { return 0 }
        let x = minutes / carbTau
        return 1 - (1 + x) * exp(-x)
    }

    /// Basale temporaire nette en doses de 5 min, datées au milieu de chaque tranche : (réel − programme) × durée.
    public static func netBasalSlices(start: TimeInterval, end: TimeInterval, actualRate: Double,
                                      scheduledRate: Double) -> [Dose] {
        var slices: [Dose] = []
        var t = start
        while t < end - 1e-9 {
            let f = min(t + step, end)
            slices.append(Dose(date: (t + f) / 2, units: (actualRate - scheduledRate) * (f - t) / 3600, curveDate: start))
            t = f
        }
        return slices
    }

    /// Effet cumulé M(t) sans la dérive (mg/dL, origine arbitraire).
    static func effect(meals: [MealEntry], doses: [Dose], at t: TimeInterval,
                       curve: (TimeInterval) -> LoopForecast.InsulinCurve) -> Double {
        var total = 0.0
        for meal in meals where meal.carbs > 0 {
            let age = (t - meal.date) / 60
            if age > 0 { total += (meal.dinner ? csfDinner : csfDay) * meal.carbs * absorbed(age) }
        }
        for dose in doses where dose.units != 0 {
            let age = t - dose.date
            if age > 0 { total -= isf * dose.units * (1 - curve(dose.curveDate).remaining(age)) }
        }
        return total
    }

    /// Glycémie interpolée à `t`, ou nil sans mesure à moins de 10 min (historique trié).
    static func reading(_ history: [(date: TimeInterval, mgdl: Double)], at t: TimeInterval) -> Double? {
        guard let first = history.first, let last = history.last else { return nil }
        if t <= first.date { return first.date - t <= maxReadingGap ? first.mgdl : nil }
        if t >= last.date { return t - last.date <= maxReadingGap ? last.mgdl : nil }
        for (a, b) in zip(history, history.dropFirst()) where a.date <= t && t <= b.date {
            if min(t - a.date, b.date - t) > maxReadingGap { return nil }
            return b.date == a.date ? a.mgdl : a.mgdl + (b.mgdl - a.mgdl) * (t - a.date) / (b.date - a.date)
        }
        return nil
    }

    /// Écart persistant entre la réalité et le modèle sur les 30 dernières minutes :
    /// e(s) = [G(t0+s) − G(t0−30)] − [M(t0+s) − M(t0−30)], dérive comprise, doses passées seulement.
    static func guardState(start: TimeInterval, glucose g0: Double, meals: [MealEntry], doses: [Dose],
                           history: [(date: TimeInterval, mgdl: Double)],
                           curve: (TimeInterval) -> LoopForecast.InsulinCurve) -> (Guard?, Double?) {
        let t30 = start - guardWindow
        guard let g30 = reading(history, at: t30) else { return (nil, nil) }
        let m30 = effect(meals: meals, doses: doses, at: t30, curve: curve) - drift * guardWindow / 60
        var gaps: [Double] = []
        for s in guardChecks {
            let t = start + s
            guard let g = s == 0 ? g0 : reading(history, at: t) else { return (nil, nil) }
            gaps.append((g - g30) - (effect(meals: meals, doses: doses, at: t, curve: curve) + drift * s / 60 - m30))
        }
        let e = gaps[gaps.count - 1]
        if gaps.allSatisfy({ $0 > 0 }) && e >= guardThreshold { return (.high, e) }
        if gaps.allSatisfy({ $0 < 0 }) && e <= -guardThreshold { return (.low, e) }
        return (nil, e)
    }

    /// Prévision depuis la dernière mesure `glucose` à `start`. Repas et doses datés après `start` acceptés
    /// (scénario : dose envisagée, repas prévu). `history` : mesures du capteur, au moins les 40 dernières minutes
    /// (sert seulement à la garde). `curve` : courbe d'insuline en vigueur à la date d'une dose.
    public static func predict(start: TimeInterval, glucose g0: Double, meals: [MealEntry], doses: [Dose],
                               history: [(date: TimeInterval, mgdl: Double)] = [],
                               curve: (TimeInterval) -> LoopForecast.InsulinCurve,
                               horizon: Int = horizonMinutes) -> Result {
        let meals = meals.filter { start - $0.date < window }
        let doses = doses.filter { start - $0.date < window }
        let sorted = history.filter { $0.date <= start }.sorted { $0.date < $1.date }
        let e0 = effect(meals: meals, doses: doses, at: start, curve: curve)
        // `horizon` : 240 min d'ordinaire, 360 min pour l'écran Prévision quand cet algorithme pilote Loop.
        let points = (0...(max(horizon, alertMinutes) / 5)).map { k -> Double in
            let t = start + Double(k) * step
            let value = g0 + effect(meals: meals, doses: doses, at: t, curve: curve) - e0 + drift * Double(k) * 5
            return min(max(value, floor), ceiling)
        }
        let n3 = alertMinutes / 5 + 1
        let hypo = g0 >= hypoThreshold && (points[1..<n3].min() ?? g0) < hypoThreshold
        let hyper = (points[0..<n3].max() ?? g0) > hyperThreshold
        let (state, gap) = guardState(start: start, glucose: g0, meals: meals, doses: doses.filter { $0.date <= start },
                                      history: sorted, curve: curve)
        // Courbe en vigueur maintenant (dose envisagée) et courbe de chaque dose de la fenêtre.
        let fitted = curve(start) == fittedCurve && doses.allSatisfy { curve($0.curveDate) == fittedCurve }
        return Result(points: points, hypo: hypo, hyper: hyper, guardState: state, gap30: gap, fitted: fitted)
    }

    /// Glucides encore à absorber à `t`, en grammes.
    static func carbsOnBoard(_ meals: [MealEntry], at t: TimeInterval) -> Double {
        meals.reduce(0) { $0 + $1.carbs * (1 - absorbed((t - $1.date) / 60)) }
    }

    /// Repas et bolus de Gluciprote (app seule, ou repas saisis dans Loop) : moins de 12 h avant `start`, et ceux
    /// saisis depuis la dernière mesure jusqu'à `now`.
    static func entries(_ meals: [Meal], start: TimeInterval, now: TimeInterval) -> (meals: [MealEntry], doses: [Dose]) {
        let kept = meals.filter {
            let date = $0.date.timeIntervalSinceReferenceDate
            return date <= max(start + 1, now) && start - date < window
        }
        return (kept.filter { $0.carbs > 0 }.map {
                    MealEntry(date: $0.date.timeIntervalSinceReferenceDate, carbs: $0.carbs, dinner: $0.moment == .dinner)
                },
                // Dose négative (04/12/2026) : basale coupée ou baissée par Loop, de l'insuline en moins, comme dans Loop.
                kept.filter { $0.bolus != 0 }.map { Dose(date: $0.date.timeIntervalSinceReferenceDate, units: $0.bolus) })
    }
}
