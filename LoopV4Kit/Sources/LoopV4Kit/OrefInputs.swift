import Foundation

// Entrées de l'algorithme de Trio, calculées à partir de l'historique brut : portage d'oref0 (OpenAPS, licence MIT)
// - `glucose-get-last.js` : glycémie et tendances ;
// - `iob/history.js`, `iob/total.js`, `iob/calculate.js` : insuline active, basales temporaires comprises
//   (découpées en doses de ± 0,05 U), courbe exponentielle « rapid-acting » ou « ultra-rapid » ;
// - `determine-basal/cob.js`, `meal/total.js` : glucides restants d'après les déviations de la glycémie.
// Vérifié de bout en bout contre le code d'origine (OrefInputsTests, Fixtures/oref-e2e.json).
// Écart voulu avec `meal/total.js` : l'heure des calculs est toujours « maintenant » (le code d'origine laisse
// traîner l'heure de l'appel précédent). Fonctions pures : rien n'est envoyé à la pompe.

public enum OrefInputs {
    public struct Reading: Equatable, Sendable {
        public var date: Date, mgdl: Double
        public init(date: Date, mgdl: Double) { self.date = date; self.mgdl = mgdl }
    }

    public struct Bolus: Equatable, Sendable {
        public var date: Date, units: Double
        public init(date: Date, units: Double) { self.date = date; self.units = units }
    }

    /// Basale temporaire (ou suspension : débit 0) : début, durée prévue en minutes, débit, et basale programmée
    /// à ce moment-là (U/h).
    public struct TempBasal: Equatable, Sendable {
        public var start: Date, minutes: Double, rate: Double, scheduled: Double
        public init(start: Date, minutes: Double, rate: Double, scheduled: Double) {
            self.start = start; self.minutes = minutes; self.rate = rate; self.scheduled = scheduled
        }
    }

    public struct Carbs: Equatable, Sendable {
        public var date: Date, grams: Double
        public init(date: Date, grams: Double) { self.date = date; self.grams = grams }
    }

    static func ms(_ d: Date) -> Double { (d.timeIntervalSince1970 * 1000).rounded() }
    static func round(_ x: Double, _ digits: Int = 0) -> Double { OrefDosing.round(x, digits) }
    /// `toFixed(2)` puis relu comme nombre.
    static func fixed2(_ x: Double) -> Double { Double(String(format: "%.2f", x)) ?? x }

    // MARK: - Insuline

    struct Treatment { var ms: Double, insulin: Double }
    struct Temp { var ms: Double, minutes: Double, rate: Double, scheduled: Double }

    /// `calcTempTreatments` : bolus et basales temporaires converties en petites doses. `zeroTempMinutes` > 0 :
    /// comme si la basale était coupée pendant ce temps à partir de maintenant.
    static func treatments(boluses: [Bolus], temps: [TempBasal], currentBasal: Double, nowMs: Double,
                           zeroTempMinutes: Double) -> (doses: [Treatment], temps: [Temp]) {
        var doses = boluses.filter { ms($0.date) <= nowMs && $0.units > 0 }.map { Treatment(ms: ms($0.date), insulin: $0.units) }
        var history = temps.filter { ms($0.start) <= nowMs && $0.minutes > 0 }
            .map { Temp(ms: ms($0.start), minutes: $0.minutes, rate: $0.rate, scheduled: $0.scheduled) }
        // Fin des basales en cours une minute après maintenant (et, pour la variante, basale coupée ensuite).
        history.append(Temp(ms: nowMs + 60000, minutes: zeroTempMinutes, rate: 0, scheduled: currentBasal))
        history = history.enumerated().sorted { $0.element.ms != $1.element.ms ? $0.element.ms < $1.element.ms : $0.offset < $1.offset }
            .map(\.element)
        if history.count > 1 {
            for i in 0..<(history.count - 1) where history[i].ms + history[i].minutes * 60000 > history[i + 1].ms {
                history[i].minutes = (history[i + 1].ms - history[i].ms) / 60000
            }
        }
        for temp in history {
            // Morceaux de 30 min au plus (le début des suivants est ramené à la seconde, comme l'original).
            var chunks: [Temp] = []
            var rest = temp
            while rest.minutes > 30 {
                chunks.append(Temp(ms: rest.ms, minutes: 30, rate: rest.rate, scheduled: rest.scheduled))
                rest.ms = ((rest.ms + 30 * 60000) / 1000).rounded(.down) * 1000
                rest.minutes -= 30
            }
            chunks.append(rest)
            for c in chunks where c.minutes > 0 {
                let net = c.rate - round(c.scheduled, 3)
                let size = net < 0 ? -0.05 : 0.05
                let amount = round(net * c.minutes * 10 / 6) / 100
                let count = round(amount / size)
                guard count >= 1 else { continue }
                let spacing = c.minutes / count
                for j in 0..<Int(count) { doses.append(Treatment(ms: c.ms + Double(j) * spacing * 60000, insulin: size)) }
            }
        }
        return (doses, history)
    }

    /// `iobTotal` : insuline active (U, 3 décimales) et activité (U/min, 4 décimales) à l'instant `t`.
    static func total(_ doses: [Treatment], at t: Double, diaHours: Double, peak: Double) -> (iob: Double, activity: Double) {
        let dia = max(diaHours, 5)
        let end = dia * 60
        let tau = peak * (1 - peak / end) / (1 - 2 * peak / end)
        let a = 2 * tau / end
        let s = 1 / (1 - a + (1 + a) * exp(-end / tau))
        var iob = 0.0, activity = 0.0
        for d in doses where d.ms <= t && d.ms > t - dia * 3_600_000 {
            // L'original lit l'heure de la dose à la milliseconde entière.
            let m = round((t - d.ms.rounded(.towardZero)) / 1000 / 60)
            guard m < end else { continue }
            activity += d.insulin * (s / (tau * tau)) * m * (1 - m / end) * exp(-m / tau)
            iob += d.insulin * (1 - s * (1 - a) * ((m * m / (tau * end * (1 - a)) - m / tau - 1) * exp(-m / tau) + 1))
        }
        return (round(iob * 1000) / 1000, round(activity * 10000) / 10000)
    }

    public static func insulin(boluses: [Bolus], temps: [TempBasal], currentBasal: Double, diaHours: Double,
                               ultraRapid: Bool, now: Date) -> OrefDosing.Insulin {
        let nowMs = ms(now)
        let peak = ultraRapid ? 55.0 : 75.0
        let normal = treatments(boluses: boluses, temps: temps, currentBasal: currentBasal, nowMs: nowMs, zeroTempMinutes: 0)
        let zero = treatments(boluses: boluses, temps: temps, currentBasal: currentBasal, nowMs: nowMs, zeroTempMinutes: 240)
        var activity: [Double] = [], zeroActivity: [Double] = []
        for i in 0..<48 {
            let t = nowMs + Double(i) * 300_000
            activity.append(total(normal.doses, at: t, diaHours: diaHours, peak: peak).activity)
            zeroActivity.append(total(zero.doses, at: t, diaHours: diaHours, peak: peak).activity)
        }
        let lastBolus = boluses.filter { ms($0.date) <= nowMs && $0.units > 0 }.map { ms($0.date) }.max() ?? 0
        var lastTemp: (date: Date, duration: Double, rate: Double)?
        var lastMs = 0.0
        for t in normal.temps where t.minutes != 0 && t.ms > lastMs {
            lastMs = t.ms
            lastTemp = (Date(timeIntervalSince1970: t.ms / 1000), round(t.minutes * 100) / 100, t.rate)
        }
        return OrefDosing.Insulin(iob: total(normal.doses, at: nowMs, diaHours: diaHours, peak: peak).iob,
                                  activity: activity, zeroTempActivity: zeroActivity,
                                  lastBolusTime: Date(timeIntervalSince1970: lastBolus / 1000), lastTemp: lastTemp)
    }

    // MARK: - Glycémie

    /// Mesures valides, de la plus récente à la plus ancienne, espacées d'au moins 4 min 30 (un capteur à la
    /// minute est ramené au rythme de 5 min attendu par oref).
    public static func thinned(_ readings: [Reading], now: Date) -> [Reading] {
        var out: [Reading] = []
        for r in readings.filter({ $0.mgdl.isFinite && $0.mgdl >= 39 && $0.date <= now.addingTimeInterval(300) })
            .sorted(by: { $0.date > $1.date }) {
            if let last = out.last, last.date.timeIntervalSince(r.date) < 270 { continue }
            out.append(r)
        }
        return out
    }

    /// `glucose-get-last.js`. `data` : de la plus récente à la plus ancienne.
    public static func glucoseStatus(_ data: [Reading]) -> OrefDosing.GlucoseStatus? {
        guard let first = data.first else { return nil }
        var nowGlucose = first.mgdl, nowDate = ms(first.date)
        var last: [Double] = [], short: [Double] = [], long: [Double] = []
        for then in data.dropFirst() where then.mgdl > 38 {
            let minutesAgo = round((nowDate - ms(then.date)) / 60000)
            let avgDelta = (nowGlucose - then.mgdl) / minutesAgo * 5
            if -2 < minutesAgo && minutesAgo < 2.5 {
                nowGlucose = (nowGlucose + then.mgdl) / 2
                nowDate = (nowDate + ms(then.date)) / 2
            } else if 2.5 < minutesAgo && minutesAgo < 17.5 {
                short.append(avgDelta)
                if minutesAgo < 7.5 { last.append(avgDelta) }
            } else if 17.5 < minutesAgo && minutesAgo < 42.5 {
                long.append(avgDelta)
            }
        }
        let mean = { (l: [Double]) in l.isEmpty ? 0 : l.reduce(0, +) / Double(l.count) }
        return OrefDosing.GlucoseStatus(glucose: round(nowGlucose * 100) / 100, delta: round(mean(last) * 100) / 100,
                                        shortAvgDelta: round(mean(short) * 100) / 100,
                                        longAvgDelta: round(mean(long) * 100) / 100,
                                        date: Date(timeIntervalSince1970: nowDate / 1000))
    }

    // MARK: - Glucides

    struct Absorption {
        var carbsAbsorbed = 0.0
        var currentDeviation: Double?
        var slopeFromMax = 0.0, slopeFromMin = 999.0
    }

    /// `detectCarbAbsorption` (`cob.js`).
    static func detect(_ data: [Reading], doses: [Treatment], diaHours: Double, peak: Double, sens: Double,
                       carbRatio: Double, mealTime: Double, ciTime: Double?) -> Absorption {
        var out = Absorption()
        guard let first = data.first else { return out }
        var b: [(ms: Double, g: Double)] = [(ms(first.date), first.mgdl)]
        var lastIndex = 0
        var foundPreMeal = false
        for i in 1..<max(data.count, 1) {
            let bgTime = ms(data[i].date), g = data[i].mgdl
            if g < 39 { continue }
            let hoursAfterMeal = (bgTime - mealTime) / 3_600_000
            if hoursAfterMeal > 6 || foundPreMeal { continue } else if hoursAfterMeal < 0 { foundPreMeal = true }
            if let ciTime {
                let ago = (ciTime - bgTime) / 2_700_000
                if ago > 1 || ago < 0 { continue }
            }
            var lastTime = ms(data[lastIndex].date)
            var elapsed = (bgTime - lastTime) / 60000
            if abs(elapsed) > 8 {
                var lastG = data[lastIndex].mgdl
                elapsed = min(240, abs(elapsed))
                while elapsed > 5 {
                    let previousTime = lastTime - 300_000
                    let previousG = lastG + 5 / elapsed * (g - lastG)
                    b.append((previousTime, round(previousG)))
                    elapsed -= 5
                    lastG = previousG
                    lastTime = previousTime
                }
            } else if abs(elapsed) > 2 {
                b.append((bgTime, g))
            } else {
                b[b.count - 1].g = (b[b.count - 1].g + g) / 2
            }
            lastIndex = i
        }
        var maxDeviation = 0.0, minDeviation = 999.0
        guard b.count > 3 else { return out }
        for i in 0..<(b.count - 3) {
            let bgTime = b[i].ms, bg = b[i].g
            if bg < 39 || b[i + 3].g < 39 { continue }
            let avgDelta = fixed2((bg - b[i + 3].g) / 3)
            let delta = bg - b[i + 1].g
            let activity = total(doses, at: bgTime, diaHours: diaHours, peak: peak).activity
            let bgi = fixed2(round(-activity * sens * 5 * 100) / 100)
            let deviation = fixed2(delta - bgi)
            if i == 0 {
                out.currentDeviation = round((avgDelta - bgi) * 1000) / 1000
            } else if let ciTime, ciTime > bgTime, let current = out.currentDeviation {
                let avgDeviation = round((avgDelta - bgi) * 1000) / 1000
                let slope = (avgDeviation - current) / (bgTime - ciTime) * 1000 * 60 * 5
                if avgDeviation > maxDeviation { out.slopeFromMax = min(0, slope); maxDeviation = avgDeviation }
                if avgDeviation < minDeviation { out.slopeFromMin = max(0, slope); minDeviation = avgDeviation }
            }
            if bgTime > mealTime, let current = out.currentDeviation {
                out.carbsAbsorbed += max(deviation, current / 2, 8) * carbRatio / sens
            }
        }
        return out
    }

    /// `meal/total.js` : glucides des 6 dernières heures, ce qu'il en reste, pentes des déviations.
    public static func meal(readings data: [Reading], carbs: [Carbs], boluses: [Bolus], temps: [TempBasal],
                            currentBasal: Double, diaHours: Double, ultraRapid: Bool, sens: Double, carbRatio: Double,
                            now: Date) -> OrefDosing.Meal {
        let nowMs = ms(now)
        let peak = ultraRapid ? 55.0 : 75.0
        let doses = treatments(boluses: boluses, temps: temps, currentBasal: currentBasal, nowMs: nowMs, zeroTempMinutes: 0).doses
        let entries = carbs.enumerated().sorted { ms($0.element.date) != ms($1.element.date) ? ms($0.element.date) > ms($1.element.date) : $0.offset < $1.offset }
            .map(\.element)
        var total = 0.0, cob = 0.0, toRemove = 0.0, lastCarbTime = 0.0
        for e in entries where ms(e.date) > nowMs - 6 * 3_600_000 && ms(e.date) <= nowMs && e.grams >= 1 {
            total += e.grams
            lastCarbTime = max(lastCarbTime, ms(e.date))
            let absorbed = detect(data, doses: doses, diaHours: diaHours, peak: peak, sens: sens, carbRatio: carbRatio,
                                  mealTime: ms(e.date), ciTime: nil).carbsAbsorbed
            let mine = max(0, total - absorbed)
            cob = max(cob, mine)
            if mine < cob { toRemove += e.grams } else { toRemove = 0 }
        }
        total -= toRemove
        let c = detect(data, doses: doses, diaHours: diaHours, peak: peak, sens: sens, carbRatio: carbRatio,
                       mealTime: nowMs - 6 * 3_600_000, ciTime: nowMs)
        cob = min(120, cob)
        if c.currentDeviation == nil { cob = 0 }
        return OrefDosing.Meal(carbs: round(total * 1000) / 1000, mealCOB: round(cob),
                               slopeFromMaxDeviation: round(c.slopeFromMax * 1000) / 1000,
                               slopeFromMinDeviation: round(c.slopeFromMin * 1000) / 1000,
                               lastCarbTime: Date(timeIntervalSince1970: lastCarbTime / 1000))
    }

    // MARK: - Tout ensemble

    public struct Prepared: Equatable, Sendable {
        public var glucose: OrefDosing.GlucoseStatus
        public var insulin: OrefDosing.Insulin
        public var meal: OrefDosing.Meal
    }

    /// nil sans glycémie exploitable.
    public static func prepare(readings: [Reading], boluses: [Bolus], temps: [TempBasal], carbs: [Carbs],
                               profile: OrefDosing.Profile, diaHours: Double, ultraRapid: Bool, now: Date) -> Prepared? {
        let data = thinned(readings, now: now)
        guard let gs = glucoseStatus(data), profile.sens > 0, profile.carbRatio > 0, profile.currentBasal > 0 else { return nil }
        let insulin = insulin(boluses: boluses, temps: temps, currentBasal: profile.currentBasal, diaHours: diaHours,
                              ultraRapid: ultraRapid, now: now)
        let meal = meal(readings: data, carbs: carbs, boluses: boluses, temps: temps, currentBasal: profile.currentBasal,
                        diaHours: diaHours, ultraRapid: ultraRapid, sens: profile.sens, carbRatio: profile.carbRatio, now: now)
        return Prepared(glucose: gs, insulin: insulin, meal: meal)
    }

    /// Décision de Trio à partir de l'historique brut. nil sans glycémie exploitable.
    public static func decide(readings: [Reading], boluses: [Bolus], temps: [TempBasal], carbs: [Carbs],
                              profile: OrefDosing.Profile, currentTemp: OrefDosing.CurrentTemp, diaHours: Double,
                              ultraRapid: Bool, microBolusAllowed: Bool, now: Date) -> OrefDosing.Decision? {
        guard let p = prepare(readings: readings, boluses: boluses, temps: temps, carbs: carbs, profile: profile,
                              diaHours: diaHours, ultraRapid: ultraRapid, now: now) else { return nil }
        return OrefDosing.determine(glucose: p.glucose, currentTemp: currentTemp, insulin: p.insulin, profile: profile,
                                    meal: p.meal, microBolusAllowed: microBolusAllowed, now: now)
    }
}
