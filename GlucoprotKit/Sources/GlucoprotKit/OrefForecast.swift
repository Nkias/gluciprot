import Foundation

/// Portage des courbes de prévision d'oref1 (OpenAPS oref0, utilisé par Trio), au plus près du code d'origine :
/// - `glucose-get-last.js` : delta, moyennes sur 15 min et sur 40 min ;
/// - `iob/calculate.js` : courbe exponentielle d'oref (« rapid-acting », pic 75 min ; Fiasp/Lyumjev : 55 min) ;
/// - `determine-basal/cob.js` et `meal/total.js` : glucides absorbés d'après les déviations
///   (au moins `min_5m_carbimpact` = 8 mg/dL par 5 min), COB, pentes des déviations sur 45 min ;
/// - `determine-basal.js` : courbes IOB, COB, UAM et ZT (basale zéro), minGuardBG, minPredBG, eventualBG.
///
/// Réglages par défaut d'oref et de Trio : maxCOB 120 g, remainingCarbsCap 90 g, UAM actif, autosens neutre.
/// Approximations, faute de données dans Gluciprote :
/// - basale programmée supposée délivrée (Gluciprote ne voit ni les basales temporaires ni les bolus
///   automatiques de Loop) : l'insuline active ne compte que les bolus des repas ;
/// - mesures ramenées à une toutes les 5 min (capteur à la minute), trous de 7 à 30 min complétés par
///   interpolation (historique LibreLinkUp au quart d'heure), comme un capteur à 5 min les aurait donnés à Trio.
///
/// Tout est calculé en mg/dL, dates en secondes depuis le 1er janvier 2001. Portage Python de référence :
/// scratchpad prevision/oref2.py (mêmes résultats).
enum OrefForecast {
    static let minCarbImpact = 8.0
    static let maxCOB = 120.0
    static let remainingCarbsCap = 90.0
    /// 48 pas de 5 min : 4 h, comme oref.
    static let ticks = 48

    /// Arrondi de JavaScript (`Math.round`, demi vers le haut), à `digits` décimales.
    static func jsRound(_ x: Double, _ digits: Int = 0) -> Double {
        let f = pow(10, Double(digits))
        return (x * f + 0.5).rounded(.down) / f
    }

    /// Courbe exponentielle d'oref (`iobCalcExponential`), en minutes.
    struct Curve {
        let end: Double, tau: Double, a: Double, s: Double

        init(diaHours: Double, peak: Double) {
            end = max(diaHours, 5) * 60   // oref impose au moins 5 h pour les courbes exponentielles
            tau = peak * (1 - peak / end) / (1 - 2 * peak / end)
            a = 2 * tau / end
            s = 1 / (1 - a + (1 + a) * exp(-end / tau))
        }

        init(diaHours: Double, model: InsulinModel?) {
            let ultraRapid = model == .fiasp || model == .lyumjev
            self.init(diaHours: diaHours, peak: ultraRapid ? 55 : 75)
        }

        /// Activité par unité, par minute.
        func activity(_ m: Double) -> Double {
            guard m >= 0, m < end else { return 0 }
            return s / (tau * tau) * m * (1 - m / end) * exp(-m / tau)
        }

        /// Part de la dose encore active.
        func iob(_ m: Double) -> Double {
            guard m >= 0, m < end else { return 0 }
            return 1 - s * (1 - a) * ((m * m / (tau * end * (1 - a)) - m / tau - 1) * exp(-m / tau) + 1)
        }
    }

    typealias Reading = (date: TimeInterval, mgdl: Double)
    typealias Dose = (date: TimeInterval, units: Double)

    static func activity(_ doses: [Dose], _ curve: Curve, at t: TimeInterval) -> Double {
        doses.reduce(0) { $1.date <= t ? $0 + $1.units * curve.activity((t - $1.date) / 60) : $0 }
    }

    static func insulinOnBoard(_ doses: [Dose], _ curve: Curve, at t: TimeInterval) -> Double {
        doses.reduce(0) { $1.date <= t ? $0 + $1.units * curve.iob((t - $1.date) / 60) : $0 }
    }

    /// Une mesure toutes les 5 min environ, de la plus récente à la plus ancienne (ordre des données d'oref).
    static func thinned(_ sensor: [Reading]) -> [Reading] {
        var out: [Reading] = []
        for r in sensor.reversed() {
            guard let last = out.last else { out.append(r); continue }
            let gap = last.date - r.date
            guard gap >= 270 else { continue }
            if gap > 420 && gap <= 1800 {
                let n = Int((gap / 300).rounded())
                for j in 1..<max(n, 1) {
                    out.append((last.date - Double(j) * gap / Double(n), last.mgdl + (r.mgdl - last.mgdl) * Double(j) / Double(n)))
                }
            }
            out.append(r)
        }
        return out
    }

    struct GlucoseStatus {
        let glucose: Double, delta: Double, shortAvgDelta: Double, longAvgDelta: Double
    }

    /// `glucose-get-last.js`.
    static func glucoseStatus(_ data: [Reading]) -> GlucoseStatus {
        var nowDate = data[0].date, nowGlucose = data[0].mgdl
        var last: [Double] = [], short: [Double] = [], long: [Double] = []
        for r in data.dropFirst() {
            let minutes = jsRound((nowDate - r.date) / 60)
            guard minutes != 0 else { continue }
            let avg = (nowGlucose - r.mgdl) / minutes * 5
            if -2 < minutes && minutes < 2.5 {
                nowGlucose = (nowGlucose + r.mgdl) / 2
                nowDate = (nowDate + r.date) / 2
            } else if 2.5 < minutes && minutes < 17.5 {
                short.append(avg)
                if minutes < 7.5 { last.append(avg) }
            } else if 17.5 < minutes && minutes < 42.5 {
                long.append(avg)
            }
        }
        let mean = { (l: [Double]) in l.isEmpty ? 0 : l.reduce(0, +) / Double(l.count) }
        return GlucoseStatus(glucose: jsRound(nowGlucose, 2), delta: jsRound(mean(last), 2),
                             shortAvgDelta: jsRound(mean(short), 2), longAvgDelta: jsRound(mean(long), 2))
    }

    /// Mesures regroupées par pas de 5 min (`cob.js`).
    static func buckets(_ data: [Reading], mealTime: TimeInterval, ciTime: TimeInterval?) -> [Reading] {
        var b: [Reading] = [data[0]]
        var foundPreMeal = false
        var lastGlucose = data[0].mgdl
        for r in data.dropFirst() {
            guard r.mgdl >= 39 else { continue }
            let hoursAfter = (r.date - mealTime) / 3600
            if hoursAfter > 6 || foundPreMeal { continue }
            if hoursAfter < 0 { foundPreMeal = true }
            if let ciTime {
                let ago = (ciTime - r.date) / 2700
                if ago > 1 || ago < 0 { continue }
            }
            var elapsed = (b[b.count - 1].date - r.date) / 60
            if abs(elapsed) > 8 {
                var g = lastGlucose, t = b[b.count - 1].date
                elapsed = min(240, abs(elapsed))
                while elapsed > 5 {
                    t -= 300
                    let previous = g + 5 / elapsed * (r.mgdl - g)
                    b.append((t, jsRound(previous)))
                    elapsed -= 5
                    g = previous
                }
            } else if abs(elapsed) > 2 {
                b.append(r)
            } else {
                b[b.count - 1].mgdl = (b[b.count - 1].mgdl + r.mgdl) / 2
            }
            lastGlucose = r.mgdl
        }
        return b
    }

    struct Absorption {
        var absorbed = 0.0
        var currentDeviation: Double?
        var slopeFromMax = 0.0, slopeFromMin = 999.0
    }

    /// `detectCarbAbsorption` (`cob.js`).
    static func detect(_ data: [Reading], doses: [Dose], curve: Curve, isf: Double, cr: Double,
                       mealTime: TimeInterval, ciTime: TimeInterval? = nil) -> Absorption {
        let b = buckets(data, mealTime: mealTime, ciTime: ciTime)
        var out = Absorption()
        var maxDeviation = 0.0, minDeviation = 999.0
        guard b.count > 3 else { return out }
        for i in 0..<(b.count - 3) {
            let (t, g) = b[i]
            let avgDelta = jsRound((g - b[i + 3].mgdl) / 3, 2)
            let delta = g - b[i + 1].mgdl
            let bgi = jsRound(-activity(doses, curve, at: t) * isf * 5, 2)
            let deviation = jsRound(delta - bgi, 2)
            if i == 0 {
                out.currentDeviation = jsRound(avgDelta - bgi, 3)
            } else if let ciTime, ciTime > t, let current = out.currentDeviation {
                let avgDeviation = jsRound(avgDelta - bgi, 3)
                let slope = (avgDeviation - current) / (t - ciTime) * 300
                if avgDeviation > maxDeviation { out.slopeFromMax = min(0, slope); maxDeviation = avgDeviation }
                if avgDeviation < minDeviation { out.slopeFromMin = max(0, slope); minDeviation = avgDeviation }
            }
            if t > mealTime, let current = out.currentDeviation {
                out.absorbed += max(deviation, current / 2, minCarbImpact) * cr / isf
            }
        }
        return out
    }

    struct MealData {
        let carbs: Double, mealCOB: Double, lastCarbTime: TimeInterval
        let slopeFromMax: Double, slopeFromMin: Double
    }

    /// `meal/total.js` : glucides des 6 dernières heures, COB et pentes des déviations.
    static func mealData(_ data: [Reading], entries allEntries: [(date: TimeInterval, grams: Double)], doses: [Dose],
                         curve: Curve, isf: Double, cr: Double, now: TimeInterval, clock: TimeInterval) -> MealData {
        let entries = allEntries.filter { $0.grams >= 1 && $0.date > clock - 6 * 3600 && $0.date <= clock }
            .sorted { $0.date > $1.date }
        var carbs = 0.0, cob = 0.0, toRemove = 0.0, last = 0.0
        for e in entries {
            carbs += e.grams
            last = max(last, e.date)
            let mine = max(0, carbs - detect(data, doses: doses, curve: curve, isf: isf, cr: cr, mealTime: e.date).absorbed)
            cob = max(cob, mine)
            toRemove = mine < cob ? toRemove + e.grams : 0
        }
        carbs -= toRemove
        let c = detect(data, doses: doses, curve: curve, isf: isf, cr: cr, mealTime: now - 6 * 3600, ciTime: now)
        cob = min(maxCOB, cob)
        if c.currentDeviation == nil { cob = 0 }
        return MealData(carbs: jsRound(carbs, 3), mealCOB: jsRound(cob), lastCarbTime: last,
                        slopeFromMax: jsRound(c.slopeFromMax, 3), slopeFromMin: jsRound(c.slopeFromMin, 3))
    }

    struct Result {
        /// Les 4 courbes d'oref, 49 points toutes les 5 min (0 = dernière mesure), bornées à 39–401 et arrondies.
        let iob: [Double], cob: [Double], uam: [Double], zt: [Double]
        /// Courbe principale : COB et UAM pondérées par la part de glucides restants (comme avgPredBG).
        let blend: [Double]
        /// Courbes affichées par oref (COB seulement avec des glucides actifs, UAM seulement si une
        /// absorption est vue ou attendue ; IOB et ZT toujours).
        let showsCOB: Bool, showsUAM: Bool
        let minGuardBG: Double, minZTGuardBG: Double, minPredBG: Double, eventualBG: Double
        let mealCOB: Double, carbs: Double
        /// Impact actuel des glucides (déviation), mg/dL par 5 min.
        let carbImpact: Double
    }

    /// Prévision d'oref1 à partir des mesures (mg/dL, triées par date), des repas (glucides, bolus)
    /// et des réglages (en mg/dL).
    static func run(sensor: [Reading], meals: [(date: TimeInterval, carbs: Double, bolus: Double)],
                    isf: Double, carbRatio: Double, basal: Double, diaHours: Double, target: Double,
                    insulinModel: InsulinModel?, clock: TimeInterval? = nil) -> Result? {
        let data = thinned(sensor)
        guard data.count >= 2, isf > 0, carbRatio > 0 else { return nil }
        let now = data[0].date
        // Horloge (systemTime d'oref) : un repas saisi après la dernière mesure compte déjà.
        let clock = max(now, clock ?? now)
        let curve = Curve(diaHours: diaHours, model: insulinModel)
        // Dose négative (04/12/2026) : basale coupée ou baissée par Loop, de l'insuline en moins (comme l'IOB d'oref).
        let doses: [Dose] = meals.filter { $0.bolus != 0 && $0.date <= clock && $0.date >= now - 14 * 3600 }
            .map { ($0.date, $0.bolus) }
        let gs = glucoseStatus(data)
        let bg = gs.glucose
        let minDelta = min(gs.delta, gs.shortAvgDelta)
        let minAvgDelta = min(gs.shortAvgDelta, gs.longAvgDelta)
        let sens = isf
        let bgi = jsRound(-activity(doses, curve, at: now) * sens * 5, 2)
        var deviation = jsRound(30 / 5 * (minDelta - bgi))
        if deviation < 0 {
            deviation = jsRound(30 / 5 * (minAvgDelta - bgi))
            if deviation < 0 { deviation = jsRound(30 / 5 * (gs.longAvgDelta - bgi)) }
        }
        let naiveEventual = jsRound(bg - insulinOnBoard(doses, curve, at: now) * sens)
        var eventual = naiveEventual + deviation
        let md = mealData(data, entries: meals.map { ($0.date, $0.carbs) }, doses: doses, curve: curve,
                          isf: isf, cr: carbRatio, now: now, clock: clock)
        let csf = sens / carbRatio
        var ci = jsRound(minDelta - bgi, 1)
        let uci = ci
        ci = min(ci, jsRound(30 * csf * 5 / 60, 1))
        var remainingCATime = 3.0
        if md.carbs > 0 {
            let minimum = max(3, md.mealCOB / 20)
            let age = jsRound((clock - md.lastCarbTime) / 60)
            remainingCATime = jsRound(minimum + 1.5 * age / 60, 1)
        }
        let totalCA = max(0, ci / 5 * 60 * remainingCATime / 2) / csf
        let remainingCarbs = min(remainingCarbsCap, max(0, md.mealCOB - totalCA))
        let remainingCIpeak = remainingCarbs * csf * 5 / 60 / (remainingCATime / 2)
        let slopeFromDeviations = min(jsRound(md.slopeFromMax, 2), -jsRound(md.slopeFromMin, 2) / 3)
        let cid = ci == 0 ? 0 : min(remainingCATime * 60 / 5 / 2, max(0, md.mealCOB * csf / ci))
        let carbsExpected = cid > 0 || remainingCIpeak > 0

        var iob = [bg], cob = [bg], uam = [bg], zt = [bg]
        var guardCOB = 999.0, guardUAM = 999.0, guardIOB = 999.0, guardZT = 999.0
        var minIOB = 999.0, minCOB = 999.0, minUAM = 999.0
        var maxIOB = bg, maxCOB = bg
        let peak5m = 90.0 / 60 * 12
        let zeroRate = basal / 60
        for k in 0..<ticks {
            let t = now + Double(k) * 300
            let insulinActivity = activity(doses, curve, at: t)
            let predBGI = jsRound(-insulinActivity * sens * 5, 2)
            let predZTBGI = jsRound(-(insulinActivity - zeroTempActivity(curve, minutes: Double(k) * 5, rate: zeroRate)) * sens * 5, 2)
            let predDev = ci * (1 - min(1, Double(iob.count) / 12))
            let iobBG = iob[iob.count - 1] + predBGI + predDev
            let ztBG = zt[zt.count - 1] + predZTBGI
            let n = Double(cob.count)
            let predCI = max(0, max(0, ci) * (1 - n / max(cid * 2, 1)))
            let intervals = min(n, remainingCATime * 12 - n)
            let remainingCI = max(0, intervals / (remainingCATime / 2 * 12) * remainingCIpeak)
            let cobBG = cob[cob.count - 1] + predBGI + min(0, predDev) + predCI + remainingCI
            let u = Double(uam.count)
            let predUCI = min(max(0, uci + u * slopeFromDeviations), max(0, uci * (1 - u / 36)))
            let uamBG = uam[uam.count - 1] + predBGI + min(0, predDev) + predUCI
            iob.append(iobBG); cob.append(cobBG); uam.append(uamBG); zt.append(ztBG)
            guardCOB = min(guardCOB, jsRound(cobBG)); guardUAM = min(guardUAM, jsRound(uamBG))
            guardIOB = min(guardIOB, jsRound(iobBG)); guardZT = min(guardZT, jsRound(ztBG))
            if Double(iob.count - 1) > peak5m && iobBG < minIOB { minIOB = jsRound(iobBG) }
            if iobBG > maxIOB { maxIOB = iobBG }
            if carbsExpected && Double(cob.count - 1) > peak5m && cobBG < minCOB { minCOB = jsRound(cobBG) }
            if carbsExpected && cobBG > maxIOB { maxCOB = cobBG }
            if uam.count - 1 > 12 && uamBG < minUAM { minUAM = jsRound(uamBG) }
        }
        let clamp = { (c: [Double]) in c.map { jsRound(min(401, max(39, $0))) } }
        iob = clamp(iob); cob = clamp(cob); uam = clamp(uam); zt = clamp(zt)
        let showsCOB = md.mealCOB > 0 && (ci > 0 || remainingCIpeak > 0)
        let showsUAM = ci > 0 || remainingCIpeak > 0
        if showsCOB { eventual = max(eventual, cob[cob.count - 1]) }
        if showsUAM { eventual = max(eventual, uam[uam.count - 1]) }
        minIOB = max(39, minIOB); minCOB = max(39, minCOB); minUAM = max(39, minUAM)
        let fcl = md.carbs > 0 ? md.mealCOB / md.carbs : 0

        // avgPredBG, et la même pondération point par point pour la courbe principale.
        let blend: [Double] = iob.indices.map { i in
            if minUAM < 999 && minCOB < 999 { return (1 - fcl) * uam[i] + fcl * cob[i] }
            if minCOB < 999 { return (iob[i] + cob[i]) / 2 }
            if minUAM < 999 { return (iob[i] + uam[i]) / 2 }
            return iob[i]
        }
        var avgPredBG = jsRound(blend[blend.count - 1])
        if guardZT > avgPredBG { avgPredBG = guardZT }

        let minGuard = jsRound(carbsExpected ? fcl * guardCOB + (1 - fcl) * guardUAM : guardUAM)
        let threshold = target - 0.5 * (target - 40)
        var minZTUAM = minUAM
        if guardZT < threshold {
            minZTUAM = (minUAM + guardZT) / 2
        } else if guardZT < target {
            let blendPct = (guardZT - threshold) / (target - threshold)
            minZTUAM = (minUAM + minUAM * blendPct + guardZT * (1 - blendPct)) / 2
        } else if guardZT > minUAM {
            minZTUAM = (minUAM + guardZT) / 2
        }
        minZTUAM = jsRound(minZTUAM)
        var minPred = jsRound(minIOB)
        if md.carbs > 0 {
            if minCOB < 999 {
                minPred = jsRound(max(minIOB, minCOB, fcl * minCOB + (1 - fcl) * minZTUAM))
            } else {
                minPred = minZTUAM
            }
        } else {
            minPred = jsRound(max(minIOB, minZTUAM))
        }
        minPred = min(minPred, avgPredBG)
        if maxCOB > bg { minPred = min(minPred, maxCOB) }
        _ = guardIOB

        return Result(iob: iob, cob: cob, uam: uam, zt: zt, blend: blend, showsCOB: showsCOB, showsUAM: showsUAM,
                      minGuardBG: minGuard, minZTGuardBG: guardZT, minPredBG: minPred, eventualBG: eventual,
                      mealCOB: md.mealCOB, carbs: md.carbs, carbImpact: ci)
    }

    /// Activité (U/min), `minutes` après maintenant, d'une basale manquante de `rate` U/min pendant 4 h
    /// (basale zéro d'oref, découpée en doses d'une minute).
    static func zeroTempActivity(_ curve: Curve, minutes: Double, rate: Double) -> Double {
        guard minutes > 0, rate > 0 else { return 0 }
        var total = 0.0, m = 0.5
        while m < min(240, minutes) {
            total += rate * curve.activity(minutes - m)
            m += 1
        }
        return total
    }
}
