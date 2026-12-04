import Foundation

/// Portage de l'algorithme de prévision de Loop (LoopKit), au plus près du code d'origine :
/// - effet de l'insuline : modèle exponentiel de Loop (`ExponentialInsulinModelPreset`, délai de 10 min) ;
/// - contre-action de l'insuline (ICE, `GlucoseMath.counteractionEffects`) ;
/// - absorption dynamique des glucides (`CarbMath.map(to:)`, `CarbStatus.dynamicAbsorbedCarbs`) : modèle
///   « PiecewiseLinear », durée par défaut 3 h × 1,5 (initiale et maximale), délai de 10 min ;
/// - élan sur 15 min (`linearMomentumEffect`), mélangé comme dans `LoopMath.predictGlucose` ;
/// - correction rétrospective standard sur 30 min, effet sur 1 h (`StandardRetrospectiveCorrection`).
///
/// Approximations, faute de données dans Gluciprote :
/// - la basale est supposée égale à la basale programmée (Gluciprote ne voit pas les basales temporaires
///   de Loop) : seuls les bolus des repas comptent comme insuline ;
/// - toutes les mesures du capteur (LibreLinkUp et Loop) sont traitées comme une seule source ;
/// - un seul ratio et une seule sensibilité (ceux des réglages), pas de plan horaire.
///
/// Tout est calculé en mg/dL ; les dates sont arrondies à 5 min depuis le 1er janvier 2001, comme dans Loop.
public enum LoopForecast {
    /// Pas de calcul de Loop.
    static let delta: TimeInterval = 5 * 60
    /// Durée d'absorption par défaut des repas (Loop : `defaultCarbAbsorptionTimes.medium`).
    static let carbAbsorptionTime: TimeInterval = 3 * 3600
    /// Loop allonge la durée d'absorption de 50 % (`defaultAbsorptionTimeOverrun`), pour la durée initiale
    /// comme pour la durée maximale (modèle non linéaire).
    static let absorptionOverrun = 1.5
    /// Délai avant l'absorption des glucides (`CarbMath.defaultEffectDelay`).
    static let carbDelay: TimeInterval = 10 * 60
    /// Repas pris en compte : jusqu'à 10 h avant le début de la correction rétrospective.
    static let maximumAbsorptionTime: TimeInterval = 10 * 3600
    static let retrospectionInterval: TimeInterval = 30 * 60
    static let retrospectiveEffectDuration: TimeInterval = 3600
    static let momentumInterval: TimeInterval = 15 * 60
    /// L'élan de Loop ne monte jamais plus vite que 4 mg/dL/min.
    static let momentumMaxVelocity = 4.0 / 60

    /// Courbe d'insuline de Loop (`ExponentialInsulinModel`).
    public struct InsulinCurve: Equatable {
        let actionDuration: TimeInterval
        let peak: TimeInterval
        let delay: TimeInterval
        private let tau: Double, a: Double, s: Double

        public init(actionDuration: TimeInterval, peak: TimeInterval, delay: TimeInterval) {
            self.actionDuration = actionDuration
            self.peak = peak
            self.delay = delay
            tau = peak * (1 - peak / actionDuration) / (1 - 2 * peak / actionDuration)
            a = 2 * tau / actionDuration
            s = 1 / (1 - a + (1 + a) * exp(-actionDuration / tau))
        }

        /// Part de la dose encore active `time` secondes après l'injection.
        func remaining(_ time: TimeInterval) -> Double {
            let t = time - delay
            guard t > 0 else { return 1 }
            guard t < actionDuration else { return 0 }
            return 1 - s * (1 - a) * ((t * t / (tau * actionDuration * (1 - a)) - t / tau - 1) * exp(-t / tau) + 1)
        }
    }

    /// Absorption « PiecewiseLinear » de Loop : la vitesse monte jusqu'à 15 % de la durée, reste stable
    /// jusqu'à 50 %, puis redescend à zéro.
    enum Absorption {
        static let endOfRise = 0.15, startOfFall = 0.5
        static let scale = 2 / (1 + startOfFall - endOfRise)

        static func percentAbsorbed(_ t: Double) -> Double {
            if t <= 0 { return 0 }
            if t < endOfRise { return 0.5 * scale * t * t / endOfRise }
            if t < startOfFall { return scale * (t - 0.5 * endOfRise) }
            if t < 1 { return scale * (startOfFall - 0.5 * endOfRise + (t - startOfFall) * (1 - 0.5 * (t - startOfFall) / (1 - startOfFall))) }
            return 1
        }

        static func percentTime(_ a: Double) -> Double {
            if a <= 0 { return 0 }
            if a < 0.5 * scale * endOfRise { return (2 * endOfRise * a / scale).squareRoot() }
            if a < scale * (startOfFall - 0.5 * endOfRise) { return 0.5 * endOfRise + a / scale }
            if a < 1 { return 1 - ((1 - startOfFall) * (1 + startOfFall - endOfRise) * (1 - a)).squareRoot() }
            return 1
        }

        static func percentRate(_ t: Double) -> Double {
            if t > 0 && t < endOfRise { return scale * t / endOfRise }
            if t >= endOfRise && t < startOfFall { return scale }
            if t >= startOfFall && t < 1 { return scale * (1 - t) / (1 - startOfFall) }
            return 0
        }

        static func absorbed(_ total: Double, time: TimeInterval, absorptionTime: TimeInterval) -> Double {
            total * percentAbsorbed(time / absorptionTime)
        }
    }

    /// Valeur d'effet à une date de la grille (secondes depuis 2001, mg/dL cumulés).
    typealias Effect = (date: TimeInterval, value: Double)
    /// Vitesse de contre-action entre deux mesures (mg/dL par seconde).
    typealias Velocity = (start: TimeInterval, end: TimeInterval, perSecond: Double)

    static func floored(_ t: TimeInterval) -> TimeInterval { (t / delta).rounded(.down) * delta }
    static func ceiled(_ t: TimeInterval) -> TimeInterval { (t / delta).rounded(.up) * delta }

    /// Effet cumulé des bolus (négatif), toutes les 5 min.
    /// `curve` : courbe en vigueur à la date de chaque dose.
    static func insulinEffects(doses: [(date: TimeInterval, units: Double)], sensitivity: Double,
                               curve: (TimeInterval) -> InsulinCurve,
                               from start: TimeInterval, to end: TimeInterval) -> [Effect] {
        let doses = doses.map { (date: $0.date, units: $0.units, curve: curve($0.date)) }
        return stride(from: floored(start), through: end, by: delta).map { t in
            (t, doses.reduce(0) { total, dose in
                t >= dose.date ? total - dose.units * sensitivity * (1 - dose.curve.remaining(t - dose.date)) : total
            })
        }
    }

    /// ICE : variation mesurée moins variation due à l'insuline, entre mesures espacées de plus de 4 min.
    static func counteraction(sensor: [(date: TimeInterval, mgdl: Double)], effects: [Effect]) -> [Velocity] {
        guard let firstEffect = effects.first,
              var startIndex = sensor.firstIndex(where: { $0.date >= firstEffect.date }) else { return [] }
        var endIndex = startIndex + 1
        var effectIndex = 0
        var velocities: [Velocity] = []
        while endIndex < sensor.count {
            let start = sensor[startIndex], end = sensor[endIndex]
            let interval = end.date - start.date
            guard interval > 4 * 60 else { endIndex += 1; continue }
            guard effectIndex < effects.count else { break }
            var startEffect: Double?, endEffect: Double?
            var k = effectIndex
            while k < effects.count {
                let effect = effects[k]
                if startEffect == nil && effect.date >= start.date {
                    startEffect = effect.value
                } else if endEffect == nil && effect.date >= end.date {
                    endEffect = effect.value
                    break
                }
                k += 1
            }
            effectIndex = k
            guard let s = startEffect, let e = endEffect else { break }
            velocities.append((start.date, end.date, ((end.mgdl - start.mgdl) - (e - s)) / interval))
            startIndex = endIndex
            endIndex += 1
        }
        return velocities
    }

    /// État d'absorption d'un repas (`CarbStatusBuilder` puis `CarbStatus`).
    final class CarbStatus {
        let start: TimeInterval
        let grams: Double
        /// mg/dL par gramme (sensibilité / ratio).
        let csf: Double
        let initialAbsorptionTime: TimeInterval
        let maxAbsorptionTime: TimeInterval
        let delay: TimeInterval
        let maxEnd: TimeInterval
        let lastEffect: TimeInterval
        private(set) var observedEffect = 0.0
        private(set) var timeline: [(start: TimeInterval, end: TimeInterval, grams: Double)] = []
        private var completion: TimeInterval?

        init(start: TimeInterval, grams: Double, csf: Double, absorptionTime: TimeInterval, overrun: Double,
             delay: TimeInterval, lastEffect: TimeInterval?) {
            self.start = start
            self.grams = grams
            self.csf = csf
            initialAbsorptionTime = absorptionTime * overrun
            maxAbsorptionTime = absorptionTime * overrun
            self.delay = delay
            maxEnd = start + maxAbsorptionTime + delay
            self.lastEffect = min(maxEnd, max(lastEffect ?? start, start))
        }

        var entryEffect: Double { grams * csf }
        /// Glucides au moins absorbés à la dernière observation (vitesse minimale de Loop).
        var minPredictedGrams: Double { Absorption.absorbed(grams, time: lastEffect - start - delay, absorptionTime: maxAbsorptionTime) }
        var observedGrams: Double { observedEffect / csf }
        var clampedGrams: Double { min(grams, max(minPredictedGrams, observedGrams)) }
        var remainingEffect: Double { max(entryEffect - observedEffect, 0) }
        private var observedEnd: TimeInterval { completion ?? lastEffect }

        var timeToAbsorbObserved: TimeInterval {
            let time = lastEffect - start - delay
            guard time > 0 else { return 0 }
            return min(Absorption.percentTime(clampedGrams / grams) * initialAbsorptionTime, maxAbsorptionTime)
        }

        var estimatedTimeRemaining: TimeInterval {
            let time = lastEffect - start - delay
            guard time > 0 else { return initialAbsorptionTime }
            let notToExceed = max(maxAbsorptionTime - time, 0)
            guard notToExceed > 0 else { return 0 }
            return min(initialAbsorptionTime - timeToAbsorbObserved, notToExceed)
        }

        /// Durée totale estimée (observée + restante).
        var estimatedDuration: TimeInterval { (observedEnd - start) + estimatedTimeRemaining }

        func absorptionRate(at t: TimeInterval) -> Double {
            let dynamic = min((observedEnd - start) + estimatedTimeRemaining, maxAbsorptionTime)
            guard dynamic > 0 else { return 0 }
            return grams / dynamic * Absorption.percentRate(t / dynamic)
        }

        func add(_ effect: Double, start s: TimeInterval, end e: TimeInterval) {
            guard s >= start else { return }
            observedEffect += effect
            if completion == nil {
                timeline.append((s, e, effect / csf))
                if observedEffect + Double(Float.ulpOfOne) >= entryEffect { completion = e }
            }
        }

        /// Absorption observée retenue seulement si elle dépasse le minimum de Loop.
        var observedTimeline: [(start: TimeInterval, end: TimeInterval, grams: Double)]? {
            observedGrams >= minPredictedGrams ? timeline : nil
        }

        /// Glucides absorbés à `date` (`dynamicAbsorbedCarbs`).
        func absorbed(at date: TimeInterval) -> Double {
            guard date >= start else { return 0 }
            guard let observed = observedTimeline, let observationEnd = observed.last?.end else {
                return Absorption.absorbed(grams, time: date - start - delay, absorptionTime: estimatedDuration)
            }
            guard date <= observationEnd else {
                let effectiveTime = date - observationEnd + timeToAbsorbObserved
                let effectiveDuration = timeToAbsorbObserved + estimatedTimeRemaining
                guard effectiveDuration > 0 else { return grams }
                return min(Absorption.absorbed(grams, time: effectiveTime, absorptionTime: effectiveDuration), grams)
            }
            var before = observed.filter { $0.start + LoopForecast.delta <= date }
            var sum = 0.0
            if let last = before.popLast(), last.end > last.start {
                sum += max(0, min(date, last.end) - last.start) / (last.end - last.start) * last.grams
            }
            return min(before.reduce(sum) { $0 + $1.grams }, grams)
        }

        /// Glucides restant à absorber à `date`.
        func remaining(at date: TimeInterval) -> Double { grams - min(grams, absorbed(at: date)) }
    }

    /// Répartit l'ICE positive entre les repas en cours, au prorata de leur vitesse d'absorption (`map(to:)`).
    /// `csf` : hausse en mg/dL par gramme, propre à chaque repas (ratio de son heure).
    static func carbStatuses(entries: [(date: TimeInterval, grams: Double, csf: Double)], ice: [Velocity],
                             absorptionTime: TimeInterval = carbAbsorptionTime, overrun: Double = absorptionOverrun) -> [CarbStatus] {
        let builders = entries.map {
            CarbStatus(start: $0.date, grams: $0.grams, csf: $0.csf, absorptionTime: absorptionTime, overrun: overrun,
                       delay: carbDelay, lastEffect: ice.last?.end)
        }
        for velocity in ice {
            let active = builders.filter { velocity.start < $0.maxEnd && velocity.start >= $0.start }
            // Une baisse n'enlève rien : elle vient sans doute d'une insuline plus forte (activité).
            var value = max(0, velocity.perSecond * (velocity.end - velocity.start))
            var totalRate = active.reduce(0) { $0 + $1.absorptionRate(at: velocity.start - $1.start) }
            for builder in active {
                let rate = builder.absorptionRate(at: velocity.start - builder.start)
                var part = 0.0
                if totalRate > 0 {
                    part = min(builder.remainingEffect, rate / totalRate * value)
                    totalRate -= rate
                    value -= part
                }
                builder.add(part, start: velocity.start, end: velocity.end)
                if value > Double(Float.ulpOfOne) && builder === active.last {
                    builder.add(value, start: velocity.start, end: velocity.end)
                }
            }
        }
        return builders
    }

    /// Effet cumulé des glucides, toutes les 5 min (`dynamicGlucoseEffects`).
    static func carbEffects(_ statuses: [CarbStatus], from start: TimeInterval) -> [Effect] {
        guard let end = statuses.map({ $0.start + $0.estimatedDuration + carbDelay }).max() else { return [] }
        return stride(from: floored(start), through: ceiled(end), by: delta).map { t in
            (t, statuses.reduce(0) { $0 + $1.csf * $1.absorbed(at: t) })
        }
    }

    /// Élan : pente des 15 dernières minutes (régression linéaire), prolongée 15 min.
    static func momentum(sensor: [(date: TimeInterval, mgdl: Double)], at now: TimeInterval) -> [Effect] {
        let samples = sensor.filter { $0.date >= now - momentumInterval && $0.date <= now }
        guard samples.count > 2, let first = samples.first, let last = samples.last,
              abs(first.date - last.date) < delta * Double(samples.count) else { return [] }
        let n = Double(samples.count)
        var sx = 0.0, sy = 0.0, sxy = 0.0, sxx = 0.0
        for sample in samples {
            let x = sample.date - first.date
            sx += x; sy += sample.mgdl; sxy += x * sample.mgdl; sxx += x * x
        }
        let den = n * sxx - sx * sx
        guard den != 0 else { return [] }
        let slope = min((n * sxy - sx * sy) / den, momentumMaxVelocity)
        guard slope.isFinite else { return [] }
        return stride(from: floored(last.date), through: ceiled(last.date + momentumInterval), by: delta).map {
            ($0, max(0, $0 - last.date) * slope)
        }
    }

    /// Écarts entre l'ICE et l'effet des glucides, sur des pas de 5 min (`subtracting`).
    static func discrepancies(ice: [Velocity], carbs: [Effect]) -> [(date: TimeInterval, value: Double)] {
        let other = carbs.filter { $0.date >= (ice.first?.end ?? -.infinity) }
        let effects = ice.filter { other.isEmpty || $0.end >= other[0].date }
        var result: [(date: TimeInterval, value: Double)] = []
        var previous = other.first?.value ?? 0
        var index = 0
        for effect in other.dropFirst() {
            guard index < effects.count else { break }
            let change = effect.value - previous
            previous = effect.value
            let velocity = effects[index]
            guard velocity.end <= effect.date else { continue }
            index += 1
            result.append((velocity.end, velocity.perSecond * delta - change))
        }
        for velocity in effects[index...] { result.append((velocity.end, velocity.perSecond * delta)) }
        return result
    }

    /// Somme des écarts des 30 dernières minutes (`combinedSums`), pour le dernier écart seulement.
    static func lastDiscrepancySum(_ values: [(date: TimeInterval, value: Double)], over duration: TimeInterval)
        -> (start: TimeInterval, end: TimeInterval, value: Double)? {
        guard let last = values.last else { return nil }
        var sum = (start: last.date, end: last.date, value: 0.0)
        for item in values.reversed() {
            guard last.date <= item.date + duration else { break }
            sum.start = min(sum.start, item.date)
            sum.value += item.value
        }
        return sum
    }

    /// Effet d'une vitesse qui décroît linéairement jusqu'à zéro (`decayEffect`).
    static func decayEffect(from date: TimeInterval, rate: Double, duration: TimeInterval) -> [Effect] {
        let start = floored(date), end = ceiled(date + duration)
        let slope = -rate / (duration - delta)
        var values: [Effect] = [(start, 0)]
        var t = start + delta, last = 0.0
        while t < end {
            last += (rate + slope * (t - (start + delta))) * delta
            values.append((t, last))
            t += delta
        }
        return values
    }

    /// Somme des effets et mélange de l'élan (`LoopMath.predictGlucose`).
    static func predict(startDate: TimeInterval, startValue: Double, momentum: [Effect], effects: [[Effect]]) -> [Effect] {
        var changes: [TimeInterval: Double] = [:]
        for timeline in effects {
            guard var previous = timeline.first?.value else { continue }
            for effect in timeline {
                changes[effect.date, default: 0] += effect.value - previous
                previous = effect.value
            }
        }
        if momentum.count > 1 {
            var previous = momentum[0].value
            let blendCount = Double(momentum.count - 2)
            let timeDelta = momentum[1].date - momentum[0].date
            let offset = startDate - momentum[0].date
            let blendSlope = 1 / blendCount
            let blendOffset = offset / timeDelta * blendSlope
            for (index, effect) in momentum.enumerated() {
                let change = effect.value - previous
                let split = min(1, max(0, Double(momentum.count - index) / blendCount - blendSlope + blendOffset))
                changes[effect.date] = (1 - split) * (changes[effect.date] ?? 0) + split * change
                previous = effect.value
            }
        }
        var prediction: [Effect] = [(startDate, startValue)]
        for (date, change) in changes.sorted(by: { $0.key < $1.key }) where date > startDate {
            prediction.append((date, prediction[prediction.count - 1].value + change))
        }
        return prediction
    }

    struct Result {
        /// Prévision de Loop sur sa grille de 5 min (mg/dL), à partir de la dernière mesure.
        let prediction: [Effect]
        /// Vitesse de la correction rétrospective : écart des 30 dernières minutes entre le capteur et
        /// les effets de l'insuline et des glucides, en mg/dL par minute.
        let retrospectiveRate: Double
        /// Glucides encore à absorber à la dernière mesure.
        let carbsOnBoard: Double
        let statuses: [CarbStatus]

        /// Valeur prévue à `date` (interpolation linéaire entre deux pas de la grille).
        func value(at date: TimeInterval) -> Double {
            guard let first = prediction.first, date > first.date else { return prediction.first?.value ?? 0 }
            for (a, b) in zip(prediction, prediction.dropFirst()) where a.date <= date && date <= b.date {
                return b.date > a.date ? a.value + (b.value - a.value) * (date - a.date) / (b.date - a.date) : b.value
            }
            return prediction[prediction.count - 1].value
        }
    }

    /// Prévision de Loop à partir des mesures du capteur (mg/dL, triées), des repas et des bolus.
    /// `sensitivity` en mg/dL par unité, `carbRatio` en g par unité à l'heure d'un repas (plages horaires : chaque
    /// repas garde le ratio de son heure, comme dans Loop). `insulin` : courbe en vigueur à la date d'une dose
    /// (réglage daté, `Settings.insulinCurve(at:)`).
    static func run(sensor: [(date: TimeInterval, mgdl: Double)], meals: [Meal], sensitivity: Double, carbRatio: (Date) -> Double,
                    insulin: @escaping (Date) -> InsulinCurve, horizon: TimeInterval = 3 * 3600) -> Result? {
        guard let last = sensor.last, sensitivity > 0 else { return nil }
        let now = last.date
        let curve = { (t: TimeInterval) in insulin(Date(timeIntervalSinceReferenceDate: t)) }
        // Dose négative (04/12/2026) : basale coupée ou baissée par Loop, de l'insuline en moins, comme dans Loop.
        let doses = meals.filter { $0.bolus != 0 }.map { (date: $0.date.timeIntervalSinceReferenceDate, units: $0.bolus) }
        let foodStart = now - retrospectionInterval - maximumAbsorptionTime
        let entries = meals
            .filter { $0.carbs > 0 && $0.date.timeIntervalSinceReferenceDate >= foodStart }
            .map { (date: $0.date.timeIntervalSinceReferenceDate, grams: $0.carbs, ratio: carbRatio($0.date)) }
            .sorted { $0.date < $1.date }
        guard entries.allSatisfy({ $0.ratio > 0 }) else { return nil }
        let first = (entries.map(\.date) + [now - retrospectionInterval]).min()! - 600
        let insulin = insulinEffects(doses: doses, sensitivity: sensitivity, curve: curve, from: first, to: now + horizon + 1200)
        let ice = counteraction(sensor: sensor.filter { $0.date >= first }, effects: insulin)
        let statuses = carbStatuses(entries: entries.map { (date: $0.date, grams: $0.grams, csf: sensitivity / $0.ratio) }, ice: ice)
        let carbs = carbEffects(statuses, from: now - retrospectionInterval)

        // Correction rétrospective standard : écart des 30 dernières minutes, s'il est récent (15 min).
        var retrospective: [Effect] = [], rate = 0.0
        let gaps = carbs.isEmpty ? ice.map { (date: $0.end, value: $0.perSecond * delta) } : discrepancies(ice: ice, carbs: carbs)
        if let sum = lastDiscrepancySum(gaps, over: retrospectionInterval * 1.01), now - sum.end <= 15 * 60 {
            let perSecond = sum.value / max(sum.end - sum.start, retrospectionInterval)
            retrospective = decayEffect(from: now, rate: perSecond, duration: retrospectiveEffectDuration)
            rate = perSecond * 60
        }

        let futureInsulin = insulin.filter { $0.date >= floored(now) - delta }
        let prediction = predict(startDate: now, startValue: last.mgdl, momentum: momentum(sensor: sensor, at: now),
                                 effects: [carbs, futureInsulin, retrospective])
        let cob = statuses.reduce(0) { $0 + $1.remaining(at: now) }
        return Result(prediction: prediction, retrospectiveRate: rate, carbsOnBoard: cob, statuses: statuses)
    }
}
