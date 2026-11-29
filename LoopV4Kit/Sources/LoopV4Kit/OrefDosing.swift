import Foundation

// Algorithme de Trio : portage de `determine-basal.js` d'oref0 (OpenAPS, licence MIT), prévision et décision.
// Fonction pure : rien n'est envoyé à la pompe ici. Le portage suit le code d'origine ligne à ligne, bizarreries
// comprises, et il est vérifié contre lui sur 800 situations (OrefDosingTests, Fixtures/oref-reference.json).
// Non portés, car non utilisés par Gluciprote : autosens (ratio fixé à 1), cibles temporaires, capteur bruité.
//
// The MIT License (MIT) — Copyright (c) 2015 OpenAPS Contributors. Permission is hereby granted, free of charge,
// to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in
// the Software without restriction. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

public enum OrefDosing {
    public struct GlucoseStatus: Equatable, Sendable {
        public var glucose: Double, delta: Double, shortAvgDelta: Double, longAvgDelta: Double
        public var date: Date
        public init(glucose: Double, delta: Double, shortAvgDelta: Double, longAvgDelta: Double, date: Date) {
            self.glucose = glucose; self.delta = delta; self.shortAvgDelta = shortAvgDelta
            self.longAvgDelta = longAvgDelta; self.date = date
        }
    }

    /// Insuline active, de 5 min en 5 min à partir de maintenant (48 pas, 4 h).
    public struct Insulin: Equatable, Sendable {
        /// U actives maintenant.
        public var iob: Double
        /// Activité (U/min) à chaque pas.
        public var activity: [Double]
        /// Activité à chaque pas si la basale était coupée dès maintenant (`iobWithZeroTemp`).
        public var zeroTempActivity: [Double]
        public var lastBolusTime: Date
        /// Dernière basale temporaire connue de l'historique : début, durée (min), débit. nil : contrôle sauté.
        public var lastTemp: (date: Date, duration: Double, rate: Double)?

        public init(iob: Double, activity: [Double], zeroTempActivity: [Double], lastBolusTime: Date,
                    lastTemp: (date: Date, duration: Double, rate: Double)? = nil) {
            self.iob = iob; self.activity = activity; self.zeroTempActivity = zeroTempActivity
            self.lastBolusTime = lastBolusTime; self.lastTemp = lastTemp
        }

        public static func == (a: Insulin, b: Insulin) -> Bool {
            a.iob == b.iob && a.activity == b.activity && a.zeroTempActivity == b.zeroTempActivity
                && a.lastBolusTime == b.lastBolusTime && a.lastTemp?.date == b.lastTemp?.date
                && a.lastTemp?.duration == b.lastTemp?.duration && a.lastTemp?.rate == b.lastTemp?.rate
        }
    }

    public struct Meal: Equatable, Sendable {
        /// Glucides saisis sur 6 h, et ce qu'il en reste à absorber (g).
        public var carbs: Double, mealCOB: Double
        public var slopeFromMaxDeviation: Double, slopeFromMinDeviation: Double
        public var lastCarbTime: Date
        public init(carbs: Double, mealCOB: Double, slopeFromMaxDeviation: Double, slopeFromMinDeviation: Double,
                    lastCarbTime: Date) {
            self.carbs = carbs; self.mealCOB = mealCOB; self.slopeFromMaxDeviation = slopeFromMaxDeviation
            self.slopeFromMinDeviation = slopeFromMinDeviation; self.lastCarbTime = lastCarbTime
        }
    }

    public struct Profile: Equatable, Sendable {
        /// U/h : basale programmée maintenant, basale maximale, plus forte basale de la journée.
        public var currentBasal: Double, maxBasal: Double, maxDailyBasal: Double
        /// U : insuline active maximale.
        public var maxIOB: Double
        /// mg/dL par U ; g par U.
        public var sens: Double, carbRatio: Double
        /// mg/dL.
        public var minBG: Double, maxBG: Double
        public var enableSMBAlways = true, enableSMBWithCOB = true, enableSMBAfterCarbs = true, enableUAM = true
        public var maxSMBBasalMinutes = 30.0, maxUAMSMBBasalMinutes = 30.0, smbInterval = 3.0
        public var bolusIncrement = 0.05
        public var carbsReqThreshold = 1.0
        public var skipNeutralTemps = false
        public var maxDailySafetyMultiplier = 3.0, currentBasalSafetyMultiplier = 4.0

        public init(currentBasal: Double, maxBasal: Double, maxDailyBasal: Double, maxIOB: Double, sens: Double,
                    carbRatio: Double, minBG: Double, maxBG: Double) {
            self.currentBasal = currentBasal; self.maxBasal = maxBasal; self.maxDailyBasal = maxDailyBasal
            self.maxIOB = maxIOB; self.sens = sens; self.carbRatio = carbRatio; self.minBG = minBG; self.maxBG = maxBG
        }
    }

    /// Basale temporaire en cours : minutes restantes et débit (0 et 0 : aucune).
    public struct CurrentTemp: Equatable, Sendable {
        public var duration: Double, rate: Double
        public init(duration: Double, rate: Double) { self.duration = duration; self.rate = rate }
        public static let none = CurrentTemp(duration: 0, rate: 0)
    }

    public struct Decision: Equatable, Sendable {
        /// Basale temporaire demandée (U/h, minutes). nil : ne rien changer. Durée 0 : annuler la basale en cours.
        public var rate: Double?, duration: Double?
        /// Microbolus demandé (U). nil : aucun.
        public var units: Double?
        public var insulinReq: Double?
        /// Glucides conseillés pour éviter une hypo (g). nil : aucun.
        public var carbsReq: Double?
        public var eventualBG: Double?
        public var minPredBG: Double?, minGuardBG: Double?
        /// Courbes de prévision (mg/dL, de 5 min en 5 min). COB et UAM seulement quand oref les affiche.
        public var iobCurve: [Double] = [], ztCurve: [Double] = [], cobCurve: [Double]? = nil, uamCurve: [Double]? = nil
        public var reason = ""
        public var error: String?
    }

    // MARK: - Arrondis d'origine

    /// `Math.round` de JavaScript (demi vers le haut), à `digits` décimales.
    static func round(_ x: Double, _ digits: Int = 0) -> Double {
        let s = pow(10, Double(digits))
        return (x * s + 0.5).rounded(.down) / s
    }

    /// `round-basal.js`, pompe quelconque : pas de 0,05 U/h sous 10 U/h, 0,1 au-delà.
    static func roundBasal(_ basal: Double) -> Double {
        basal < 10 ? round(basal * 20) / 20 : round(basal * 10) / 10
    }

    static func maxSafeBasal(_ p: Profile) -> Double {
        min(p.maxBasal, p.maxDailySafetyMultiplier * p.maxDailyBasal, p.currentBasalSafetyMultiplier * p.currentBasal)
    }

    /// `basal-set-temp.js`.
    static func setTempBasal(_ wanted: Double, _ duration: Double, _ p: Profile, _ rT: inout Decision,
                             _ ct: CurrentTemp) {
        let safe = maxSafeBasal(p)
        var rate = wanted
        if rate < 0 { rate = 0 } else if rate > safe { rate = safe }
        let suggested = roundBasal(rate)
        if ct.duration > duration - 10 && ct.duration <= 120 && suggested <= ct.rate * 1.2
            && suggested >= ct.rate * 0.8 && duration > 0 {
            rT.reason += " \(fmt(ct.duration))m restantes et \(fmt(ct.rate)) ~ \(fmt(suggested)) U/h : rien à changer"
            return
        }
        if suggested == p.currentBasal {
            if p.skipNeutralTemps {
                if ct.duration > 0 {
                    rT.reason += ". Débit égal à la basale programmée : annulation de la basale temporaire"
                    rT.duration = 0
                    rT.rate = 0
                } else {
                    rT.reason += ". Débit égal à la basale programmée : rien à faire"
                }
            } else {
                rT.reason += ". Basale temporaire neutre de \(fmt(p.currentBasal)) U/h"
                rT.duration = duration
                rT.rate = suggested
            }
        } else {
            rT.duration = duration
            rT.rate = suggested
        }
    }

    static func fmt(_ x: Double) -> String {
        let text = String(format: "%.2f", x)
        return text.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    /// `enable_smb`, sans cible temporaire ni assistant bolus.
    static func enableSMB(_ p: Profile, _ microBolusAllowed: Bool, _ meal: Meal) -> Bool {
        guard microBolusAllowed else { return false }
        if p.enableSMBAlways { return true }
        if p.enableSMBWithCOB && meal.mealCOB != 0 { return true }
        if p.enableSMBAfterCarbs && meal.carbs != 0 { return true }
        return false
    }

    // MARK: - determine-basal

    public static func determine(glucose gs: GlucoseStatus, currentTemp ct: CurrentTemp, insulin: Insulin,
                                 profile: Profile, meal: Meal, microBolusAllowed: Bool, now: Date) -> Decision {
        var rT = Decision()
        let ticks = min(insulin.activity.count, insulin.zeroTempActivity.count)
        let inputs = [gs.glucose, gs.delta, gs.shortAvgDelta, gs.longAvgDelta, insulin.iob, profile.currentBasal,
                      profile.maxBasal, profile.maxDailyBasal, profile.maxIOB, profile.sens, profile.carbRatio,
                      profile.minBG, profile.maxBG, meal.carbs, meal.mealCOB, meal.slopeFromMaxDeviation,
                      meal.slopeFromMinDeviation, ct.duration, ct.rate]
            + insulin.activity + insulin.zeroTempActivity
        guard ticks > 0, inputs.allSatisfy(\.isFinite), profile.currentBasal > 0, profile.sens > 0,
              profile.carbRatio > 0, profile.bolusIncrement > 0, meal.carbs >= 0, meal.mealCOB >= 0 else {
            rT.error = "Données incomplètes ou incohérentes : aucune décision"
            return rT
        }
        var meal = meal
        if meal.carbs == 0 { meal.mealCOB = 0 }   // jamais de glucides restants sans glucides saisis

        let profileCurrentBasal = roundBasal(profile.currentBasal)
        var basal = profileCurrentBasal
        let nowMs = (now.timeIntervalSince1970 * 1000).rounded()
        let minAgo = round((nowMs - (gs.date.timeIntervalSince1970 * 1000).rounded()) / 60 / 1000, 1)
        let bg = gs.glucose
        let minDelta = min(gs.delta, gs.shortAvgDelta)
        let minAvgDelta = min(gs.shortAvgDelta, gs.longAvgDelta)
        let maxDelta = max(gs.delta, gs.shortAvgDelta, gs.longAvgDelta)

        let tooFlat = bg > 60 && gs.delta == 0 && gs.shortAvgDelta > -1 && gs.shortAvgDelta < 1
            && gs.longAvgDelta > -1 && gs.longAvgDelta < 1
        if bg <= 10 || bg == 38 || minAgo > 12 || minAgo < -5 || tooFlat {
            rT.reason = tooFlat ? "Glycémie inchangée depuis trop longtemps" : "Glycémie trop ancienne ou capteur indisponible"
            if ct.rate > basal {
                rT.reason += ". Basale haute remplacée par une basale neutre de \(fmt(basal)) U/h"
                rT.duration = 30
                rT.rate = basal
            } else if ct.rate == 0 && ct.duration > 30 {
                rT.reason += ". Basale zéro ramenée à 30 min"
                rT.duration = 30
                rT.rate = 0
            } else {
                rT.reason += ". Rien à faire"
            }
            return rT
        }

        let maxIOB = profile.maxIOB
        let minBG = profile.minBG, maxBG = profile.maxBG
        let targetBG = (profile.minBG + profile.maxBG) / 2
        // Autosens neutre (ratio 1) : la basale et la sensibilité sont seulement arrondies.
        basal = roundBasal(profile.currentBasal * 1)
        let threshold = minBG - 0.5 * (minBG - 40)
        let sens = round(profile.sens / 1, 1)

        var lastTempAge = 0.0
        if let lastTemp = insulin.lastTemp {
            lastTempAge = round((nowMs - (lastTemp.date.timeIntervalSince1970 * 1000).rounded()) / 60000)
            if microBolusAllowed && ct.rate != lastTemp.rate && lastTempAge > 10 && ct.duration != 0 {
                rT.reason = "Basale temporaire en cours différente de celle de l'historique : annulation"
                setTempBasal(0, 0, profile, &rT, ct)
                return rT
            }
            if ct.duration > 0 {
                let lastTempEnded = lastTempAge - lastTemp.duration
                if lastTempEnded > 5 && lastTempAge > 10 {
                    rT.reason = "Basale temporaire en cours alors que celle de l'historique est finie : annulation"
                    setTempBasal(0, 0, profile, &rT, ct)
                    return rT
                }
            }
        }

        let bgi = round(-insulin.activity[0] * sens * 5, 2)
        var deviation = round(30 / 5 * (minDelta - bgi))
        if deviation < 0 {
            deviation = round(30 / 5 * (minAvgDelta - bgi))
            if deviation < 0 { deviation = round(30 / 5 * (gs.longAvgDelta - bgi)) }
        }
        let naiveEventualBG = insulin.iob > 0 ? round(bg - insulin.iob * sens)
                                              : round(bg - insulin.iob * min(sens, profile.sens))
        var eventualBG = naiveEventualBG + deviation
        let expectedDelta = round(bgi + (targetBG - eventualBG) / 24, 1)
        rT.eventualBG = eventualBG
        rT.insulinReq = 0

        var cobPred = [bg], iobPred = [bg], uamPred = [bg], ztPred = [bg]
        var smb = enableSMB(profile, microBolusAllowed, meal)
        let enableUAM = profile.enableUAM

        var ci = round(minDelta - bgi, 1)
        let uci = round(minDelta - bgi, 1)
        let csf = sens / profile.carbRatio
        let maxCI = round(30 * csf * 5 / 60, 1)
        if ci > maxCI { ci = maxCI }
        var remainingCATimeMin = 3.0
        var remainingCATime = remainingCATimeMin
        if meal.carbs != 0 {
            remainingCATimeMin = max(remainingCATimeMin, meal.mealCOB / 20)
            let lastCarbAge = round((nowMs - (meal.lastCarbTime.timeIntervalSince1970 * 1000).rounded()) / 60000)
            remainingCATime = round(remainingCATimeMin + 1.5 * lastCarbAge / 60, 1)
        }
        let totalCI = max(0, ci / 5 * 60 * remainingCATime / 2)
        let totalCA = totalCI / csf
        let remainingCarbs = min(90, max(0, meal.mealCOB - totalCA))
        let remainingCIpeak = remainingCarbs * csf * 5 / 60 / (remainingCATime / 2)
        let slopeFromDeviations = min(round(meal.slopeFromMaxDeviation, 2), -round(meal.slopeFromMinDeviation, 2) / 3)
        let cid = ci == 0 ? 0 : min(remainingCATime * 60 / 5 / 2, max(0, meal.mealCOB * csf / ci))
        let carbsExpected = cid != 0 || remainingCIpeak > 0

        var minIOBPredBG = 999.0, minCOBPredBG = 999.0, minUAMPredBG = 999.0
        var minGuardBG = bg
        var minCOBGuardBG = 999.0, minUAMGuardBG = 999.0, minIOBGuardBG = 999.0, minZTGuardBG = 999.0
        var iobPredBG = eventualBG, cobPredBG = bg, uamPredBG = bg
        var maxIOBPredBG = bg, maxCOBPredBG = bg
        for k in 0..<ticks {
            let predBGI = round(-insulin.activity[k] * sens * 5, 2)
            let predZTBGI = round(-insulin.zeroTempActivity[k] * sens * 5, 2)
            let predDev = ci * (1 - min(1, Double(iobPred.count) / 12))
            iobPredBG = iobPred[iobPred.count - 1] + predBGI + predDev
            let ztPredBG = ztPred[ztPred.count - 1] + predZTBGI
            let n = Double(cobPred.count)
            let predCI = max(0, max(0, ci) * (1 - n / max(cid * 2, 1)))
            let intervals = min(n, remainingCATime * 12 - n)
            let remainingCI = max(0, intervals / (remainingCATime / 2 * 12) * remainingCIpeak)
            cobPredBG = cobPred[cobPred.count - 1] + predBGI + min(0, predDev) + predCI + remainingCI
            let u = Double(uamPred.count)
            let predUCI = min(max(0, uci + u * slopeFromDeviations), max(0, uci * (1 - u / 36)))
            uamPredBG = uamPred[uamPred.count - 1] + predBGI + min(0, predDev) + predUCI
            if iobPred.count < 48 { iobPred.append(iobPredBG) }
            if cobPred.count < 48 { cobPred.append(cobPredBG) }
            if uamPred.count < 48 { uamPred.append(uamPredBG) }
            if ztPred.count < 48 { ztPred.append(ztPredBG) }
            if cobPredBG < minCOBGuardBG { minCOBGuardBG = round(cobPredBG) }
            if uamPredBG < minUAMGuardBG { minUAMGuardBG = round(uamPredBG) }
            if iobPredBG < minIOBGuardBG { minIOBGuardBG = round(iobPredBG) }
            if ztPredBG < minZTGuardBG { minZTGuardBG = round(ztPredBG) }
            let insulinPeak5m = 18.0
            if Double(iobPred.count) > insulinPeak5m && iobPredBG < minIOBPredBG { minIOBPredBG = round(iobPredBG) }
            if iobPredBG > maxIOBPredBG { maxIOBPredBG = iobPredBG }
            if carbsExpected && Double(cobPred.count) > insulinPeak5m && cobPredBG < minCOBPredBG {
                minCOBPredBG = round(cobPredBG)
            }
            if carbsExpected && cobPredBG > maxIOBPredBG { maxCOBPredBG = cobPredBG }
            if enableUAM && uamPred.count > 12 && uamPredBG < minUAMPredBG { minUAMPredBG = round(uamPredBG) }
        }

        func clamp(_ a: inout [Double]) { a = a.map { round(min(401, max(39, $0))) } }
        func trimFlat(_ a: inout [Double]) {
            var i = a.count - 1
            while i > 12 {
                if a[i - 1] != a[i] { break }
                a.removeLast()
                i -= 1
            }
        }
        clamp(&iobPred); trimFlat(&iobPred)
        clamp(&ztPred)
        var i = ztPred.count - 1
        while i > 6 {
            if ztPred[i - 1] >= ztPred[i] || ztPred[i] <= targetBG { break }
            ztPred.removeLast()
            i -= 1
        }
        let showsCOB = meal.mealCOB > 0 && (ci > 0 || remainingCIpeak > 0)
        if showsCOB {
            clamp(&cobPred); trimFlat(&cobPred)
            eventualBG = max(eventualBG, round(cobPred[cobPred.count - 1]))
            rT.cobCurve = cobPred
        }
        if ci > 0 || remainingCIpeak > 0 {
            if enableUAM {
                clamp(&uamPred); trimFlat(&uamPred)
                if uamPred[uamPred.count - 1] != 0 { eventualBG = max(eventualBG, round(uamPred[uamPred.count - 1])) }
                rT.uamCurve = uamPred
            }
            rT.eventualBG = eventualBG
        }
        rT.iobCurve = iobPred
        rT.ztCurve = ztPred

        minIOBPredBG = max(39, minIOBPredBG)
        minCOBPredBG = max(39, minCOBPredBG)
        minUAMPredBG = max(39, minUAMPredBG)
        var minPredBG = round(minIOBPredBG)
        let fractionCarbsLeft = meal.carbs != 0 ? meal.mealCOB / meal.carbs : 0
        var avgPredBG: Double
        if minUAMPredBG < 999 && minCOBPredBG < 999 {
            avgPredBG = round((1 - fractionCarbsLeft) * uamPredBG + fractionCarbsLeft * cobPredBG)
        } else if minCOBPredBG < 999 {
            avgPredBG = round((iobPredBG + cobPredBG) / 2)
        } else if minUAMPredBG < 999 {
            avgPredBG = round((iobPredBG + uamPredBG) / 2)
        } else {
            avgPredBG = round(iobPredBG)
        }
        if minZTGuardBG > avgPredBG { avgPredBG = minZTGuardBG }

        if carbsExpected {
            minGuardBG = enableUAM ? fractionCarbsLeft * minCOBGuardBG + (1 - fractionCarbsLeft) * minUAMGuardBG
                                   : minCOBGuardBG
        } else if enableUAM {
            minGuardBG = minUAMGuardBG
        } else {
            minGuardBG = minIOBGuardBG
        }
        minGuardBG = round(minGuardBG)

        var minZTUAMPredBG = minUAMPredBG
        if minZTGuardBG < threshold {
            minZTUAMPredBG = (minUAMPredBG + minZTGuardBG) / 2
        } else if minZTGuardBG < targetBG {
            let blendPct = (minZTGuardBG - threshold) / (targetBG - threshold)
            let blended = minUAMPredBG * blendPct + minZTGuardBG * (1 - blendPct)
            minZTUAMPredBG = (minUAMPredBG + blended) / 2
        } else if minZTGuardBG > minUAMPredBG {
            minZTUAMPredBG = (minUAMPredBG + minZTGuardBG) / 2
        }
        minZTUAMPredBG = round(minZTUAMPredBG)

        if meal.carbs != 0 {
            if !enableUAM && minCOBPredBG < 999 {
                minPredBG = round(max(minIOBPredBG, minCOBPredBG))
            } else if minCOBPredBG < 999 {
                let blended = fractionCarbsLeft * minCOBPredBG + (1 - fractionCarbsLeft) * minZTUAMPredBG
                minPredBG = round(max(minIOBPredBG, minCOBPredBG, blended))
            } else if enableUAM {
                minPredBG = minZTUAMPredBG
            } else {
                minPredBG = minGuardBG
            }
        } else if enableUAM {
            minPredBG = round(max(minIOBPredBG, minZTUAMPredBG))
        }
        minPredBG = min(minPredBG, avgPredBG)
        if maxCOBPredBG > bg { minPredBG = min(minPredBG, maxCOBPredBG) }
        rT.minPredBG = minPredBG
        rT.minGuardBG = minGuardBG
        rT.reason = "Glucides restants \(fmt(meal.mealCOB)) g, prévision basse \(fmt(minPredBG)), garde \(fmt(minGuardBG)) ; "

        // Glucides nécessaires pour éviter une hypo.
        var carbsReqBG = naiveEventualBG
        if carbsReqBG < 40 { carbsReqBG = min(minGuardBG, carbsReqBG) }
        var bgUndershoot = threshold - carbsReqBG
        var minutesAboveThreshold = 240.0
        let guardCurve = showsCOB ? cobPred : iobPred
        if let index = guardCurve.firstIndex(where: { $0 < threshold }) { minutesAboveThreshold = 5 * Double(index) }

        if smb && minGuardBG < threshold { smb = false }
        if maxDelta > 0.2 * bg {
            rT.reason += "montée trop brutale : pas de microbolus ; "
            smb = false
        }

        let zeroTempEffect = profile.currentBasal * sens * minutesAboveThreshold / 60
        let cobForCarbsReq = max(0, meal.mealCOB - 0.25 * meal.carbs)
        let carbsReq = round((bgUndershoot - zeroTempEffect) / csf - cobForCarbsReq)
        if carbsReq >= profile.carbsReqThreshold && minutesAboveThreshold <= 45 {
            rT.carbsReq = carbsReq
            rT.reason += "\(fmt(carbsReq)) g de glucides conseillés d'ici \(fmt(minutesAboveThreshold)) min ; "
        }

        // Cœur de la décision : première situation rencontrée.
        if bg < threshold && insulin.iob < -profile.currentBasal * 20 / 60 && minDelta > 0 && minDelta > expectedDelta {
            rT.reason += "insuline active très négative et glycémie qui remonte ; "
        } else if bg < threshold || minGuardBG < threshold {
            rT.reason += "garde \(fmt(minGuardBG)) sous \(fmt(threshold)) : basale coupée"
            bgUndershoot = targetBG - minGuardBG
            let worstCaseInsulinReq = bgUndershoot / sens
            var durationReq = round(60 * worstCaseInsulinReq / profile.currentBasal)
            durationReq = round(durationReq / 30) * 30
            durationReq = min(120, max(30, durationReq))
            setTempBasal(0, durationReq, profile, &rT, ct)
            return rT
        }

        let minuteOfHour = Double(Int((now.timeIntervalSince1970 / 60).rounded(.down)) % 60)
        if profile.skipNeutralTemps && minuteOfHour >= 55 {
            rT.reason += "annulation de la basale temporaire avant l'heure pile"
            setTempBasal(0, 0, profile, &rT, ct)
            return rT
        }

        /// « Basale programmée » : ne rien changer si elle tourne déjà, sinon la poser pour 30 min.
        func neutral() {
            if ct.duration > 15 && roundBasal(basal) == roundBasal(ct.rate) {
                rT.reason += ", basale en cours \(fmt(ct.rate)) ~ \(fmt(basal)) U/h"
            } else {
                rT.reason += " ; basale programmée de \(fmt(basal)) U/h"
                setTempBasal(basal, 30, profile, &rT, ct)
            }
        }

        if eventualBG < minBG {
            rT.reason += "glycémie finale \(fmt(eventualBG)) sous \(fmt(minBG))"
            if minDelta > expectedDelta && minDelta > 0 && carbsReq == 0 {
                if naiveEventualBG < 40 {
                    rT.reason += ", prévision sans repas sous 40"
                    setTempBasal(0, 30, profile, &rT, ct)
                    return rT
                }
                rT.reason += ", mais la glycémie monte plus vite que prévu"
                neutral()
                return rT
            }
            var insulinReq = round(2 * min(0, (eventualBG - targetBG) / sens), 2)
            let naiveInsulinReq = round(min(0, (naiveEventualBG - targetBG) / sens), 2)
            if minDelta < 0 && minDelta > expectedDelta {
                insulinReq = round(insulinReq * (minDelta / expectedDelta), 2)
            }
            let rate = roundBasal(basal + 2 * insulinReq)
            let insulinScheduled = ct.duration * (ct.rate - basal) / 60
            let minInsulinReq = min(insulinReq, naiveInsulinReq)
            if insulinScheduled < minInsulinReq - basal * 0.3 {
                rT.reason += ", la basale en cours donne bien moins que nécessaire"
                setTempBasal(rate, 30, profile, &rT, ct)
                return rT
            }
            if ct.duration > 5 && rate >= ct.rate * 0.8 {
                rT.reason += ", basale en cours \(fmt(ct.rate)) suffisante (\(fmt(rate)) U/h demandés)"
                return rT
            }
            if rate <= 0 {
                bgUndershoot = targetBG - naiveEventualBG
                let worstCaseInsulinReq = bgUndershoot / sens
                var durationReq = round(60 * worstCaseInsulinReq / profile.currentBasal)
                if durationReq < 0 {
                    durationReq = 0
                } else {
                    durationReq = round(durationReq / 30) * 30
                    durationReq = min(120, max(0, durationReq))
                }
                if durationReq > 0 {
                    rT.reason += ", basale coupée \(fmt(durationReq)) min"
                    setTempBasal(rate, durationReq, profile, &rT, ct)
                    return rT
                }
            } else {
                rT.reason += ", basale à \(fmt(rate)) U/h"
            }
            setTempBasal(rate, 30, profile, &rT, ct)
            return rT
        }

        if minDelta < expectedDelta && !(microBolusAllowed && smb) {
            rT.reason += "glycémie finale \(fmt(eventualBG)) correcte mais baisse plus rapide que prévu"
            neutral()
            return rT
        }
        if min(eventualBG, minPredBG) < maxBG && !(microBolusAllowed && smb) {
            rT.reason += "\(fmt(eventualBG))-\(fmt(minPredBG)) dans la cible"
            neutral()
            return rT
        }
        if eventualBG >= maxBG { rT.reason += "glycémie finale \(fmt(eventualBG)) au-dessus de \(fmt(maxBG)), " }
        if insulin.iob > maxIOB {
            rT.reason += "insuline active \(fmt(insulin.iob)) U au-dessus du maximum \(fmt(maxIOB)) U"
            neutral()
            return rT
        }

        var insulinReq = round((min(minPredBG, eventualBG) - targetBG) / sens, 2)
        if insulinReq > maxIOB - insulin.iob {
            rT.reason += "limité par l'insuline active maximale, "
            insulinReq = maxIOB - insulin.iob
        }
        var rate = roundBasal(basal + 2 * insulinReq)
        insulinReq = round(insulinReq, 3)
        rT.insulinReq = insulinReq
        let lastBolusAge = round((nowMs - (insulin.lastBolusTime.timeIntervalSince1970 * 1000).rounded()) / 60000, 1)
        if microBolusAllowed && smb && bg > threshold {
            let mealInsulinReq = round(meal.mealCOB / profile.carbRatio, 3)
            let maxBolus: Double
            if insulin.iob > mealInsulinReq && insulin.iob > 0 {
                let minutes = profile.maxUAMSMBBasalMinutes != 0 ? profile.maxUAMSMBBasalMinutes : 30
                maxBolus = round(profile.currentBasal * minutes / 60, 1)
            } else {
                maxBolus = round(profile.currentBasal * profile.maxSMBBasalMinutes / 60, 1)
            }
            let roundSMBTo = 1 / profile.bolusIncrement
            let microBolus = (min(insulinReq / 2, maxBolus) * roundSMBTo).rounded(.down) / roundSMBTo
            let worstCaseInsulinReq = (targetBG - (naiveEventualBG + minIOBPredBG) / 2) / sens
            var durationReq = round(60 * worstCaseInsulinReq / profile.currentBasal)
            if insulinReq > 0 && microBolus < profile.bolusIncrement { durationReq = 0 }
            var smbLowTempReq = 0.0
            if durationReq <= 0 {
                durationReq = 0
            } else if durationReq >= 30 {
                durationReq = round(durationReq / 30) * 30
                durationReq = min(60, max(0, durationReq))
            } else {
                smbLowTempReq = round(basal * durationReq / 30, 2)
                durationReq = 30
            }
            rT.reason += "insuline nécessaire \(fmt(insulinReq)) U"
            if microBolus >= maxBolus { rT.reason += ", microbolus maximal \(fmt(maxBolus)) U" }
            if durationReq > 0 { rT.reason += ", basale à \(fmt(smbLowTempReq)) U/h pendant \(fmt(durationReq)) min" }
            rT.reason += ". "
            let interval = min(10, max(1, profile.smbInterval != 0 ? profile.smbInterval : 3))
            if lastBolusAge > interval {
                if microBolus > 0 {
                    rT.units = microBolus
                    rT.reason += "Microbolus de \(fmt(microBolus)) U. "
                }
            } else {
                rT.reason += "Microbolus suivant dans \(fmt(round(interval - lastBolusAge, 0))) min. "
            }
            if durationReq > 0 {
                rT.rate = smbLowTempReq
                rT.duration = durationReq
                return rT
            }
        }

        let safe = maxSafeBasal(profile)
        if rate > safe {
            rT.reason += "débit ramené à la basale maximale sûre \(fmt(safe)) U/h, "
            rate = roundBasal(safe)
        }
        let insulinScheduled = ct.duration * (ct.rate - basal) / 60
        if insulinScheduled >= insulinReq * 2 {
            rT.reason += "la basale en cours donnerait plus du double : basale à \(fmt(rate)) U/h. "
            setTempBasal(rate, 30, profile, &rT, ct)
            return rT
        }
        if ct.duration == 0 {
            rT.reason += "basale à \(fmt(rate)) U/h. "
            setTempBasal(rate, 30, profile, &rT, ct)
            return rT
        }
        if ct.duration > 5 && roundBasal(rate) <= roundBasal(ct.rate) {
            rT.reason += "basale en cours \(fmt(ct.rate)) suffisante (\(fmt(rate)) U/h demandés). "
            return rT
        }
        rT.reason += "basale relevée de \(fmt(ct.rate)) à \(fmt(rate)) U/h. "
        setTempBasal(rate, 30, profile, &rT, ct)
        return rT
    }
}
