import XCTest
@testable import LoopV4Kit

/// De l'historique brut à la décision : la chaîne Swift doit donner les mêmes entrées et la même décision que la
/// chaîne d'origine d'oref0 sur les 400 historiques de Fixtures/oref-e2e.json.
final class OrefInputsTests: XCTestCase {
    struct Case: Decodable {
        struct R: Decodable { let date, mgdl: Double }
        struct B: Decodable { let date, units: Double }
        struct T: Decodable { let start, minutes, rate: Double }
        struct C: Decodable { let date, grams: Double }
        struct CT: Decodable { let duration, rate: Double }
        struct P: Decodable {
            let current_basal, max_basal, max_daily_basal, max_iob, sens, carb_ratio: Double
            let enableSMB_always, enableUAM: Bool
        }
        struct LT: Decodable { let date, duration, rate: Double }
        struct Mid: Decodable {
            let glucose, delta, short, long, gsDate, iob: Double
            let act, zt: [Double]
            let lastBolusTime: Double, lastTemp: LT?
            let carbs, mealCOB, slopeMax, slopeMin: Double
        }
        struct Out: Decodable { let rate, duration, units, insulinReq, carbsReq, eventualBG: Double? }
        let now: Double, micro: Bool, readings: [R], boluses: [B], temps: [T], carbs: [C]
        let currenttemp: CT, profile: P, mid: Mid, out: Out
    }

    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

    func testWholeChainMatchesOriginal() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "oref-e2e", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertEqual(cases.count, 400)
        var failures: [String] = []
        func same(_ a: Double?, _ b: Double?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return abs(x - y) < 1e-6
            default: return false
            }
        }
        for (n, c) in cases.enumerated() {
            var p = OrefDosing.Profile(currentBasal: c.profile.current_basal, maxBasal: c.profile.max_basal,
                                       maxDailyBasal: c.profile.max_daily_basal, maxIOB: c.profile.max_iob,
                                       sens: c.profile.sens, carbRatio: c.profile.carb_ratio, minBG: 100, maxBG: 100)
            p.enableSMBAlways = c.profile.enableSMB_always
            p.enableUAM = c.profile.enableUAM
            let now = Self.date(c.now)
            let readings = c.readings.map { OrefInputs.Reading(date: Self.date($0.date), mgdl: $0.mgdl) }
            let boluses = c.boluses.map { OrefInputs.Bolus(date: Self.date($0.date), units: $0.units) }
            let temps = c.temps.map { OrefInputs.TempBasal(start: Self.date($0.start), minutes: $0.minutes, rate: $0.rate,
                                                           scheduled: c.profile.current_basal) }
            let carbs = c.carbs.map { OrefInputs.Carbs(date: Self.date($0.date), grams: $0.grams) }
            guard let prepared = OrefInputs.prepare(readings: readings, boluses: boluses, temps: temps, carbs: carbs,
                                                    profile: p, diaHours: 6, ultraRapid: false, now: now) else {
                failures.append("cas \(n) : aucune préparation"); continue
            }
            var diff: [String] = []
            let g = prepared.glucose
            if !same(g.glucose, c.mid.glucose) || !same(g.delta, c.mid.delta) || !same(g.shortAvgDelta, c.mid.short)
                || !same(g.longAvgDelta, c.mid.long) || !same(OrefInputs.ms(g.date), c.mid.gsDate) {
                diff.append("glycémie \(g) ≠ \(c.mid.glucose) \(c.mid.delta) \(c.mid.short) \(c.mid.long)")
            }
            if !same(prepared.insulin.iob, c.mid.iob) { diff.append("iob \(prepared.insulin.iob) ≠ \(c.mid.iob)") }
            if let k = zip(prepared.insulin.activity, c.mid.act).enumerated().first(where: { !same($0.element.0, $0.element.1) }) {
                diff.append("activité[\(k.offset)] \(k.element.0) ≠ \(k.element.1)")
            }
            if let k = zip(prepared.insulin.zeroTempActivity, c.mid.zt).enumerated().first(where: { !same($0.element.0, $0.element.1) }) {
                diff.append("activité basale coupée[\(k.offset)] \(k.element.0) ≠ \(k.element.1)")
            }
            if !same(OrefInputs.ms(prepared.insulin.lastBolusTime), c.mid.lastBolusTime) { diff.append("dernier bolus") }
            if !same(prepared.insulin.lastTemp.map { OrefInputs.ms($0.date) }, c.mid.lastTemp?.date)
                || !same(prepared.insulin.lastTemp?.duration, c.mid.lastTemp?.duration)
                || !same(prepared.insulin.lastTemp?.rate, c.mid.lastTemp?.rate) {
                diff.append("dernière basale \(String(describing: prepared.insulin.lastTemp)) ≠ \(String(describing: c.mid.lastTemp))")
            }
            let m = prepared.meal
            if !same(m.carbs, c.mid.carbs) || !same(m.mealCOB, c.mid.mealCOB) || !same(m.slopeFromMaxDeviation, c.mid.slopeMax)
                || !same(m.slopeFromMinDeviation, c.mid.slopeMin) {
                diff.append("repas \(m.carbs) \(m.mealCOB) \(m.slopeFromMaxDeviation) \(m.slopeFromMinDeviation) ≠ \(c.mid.carbs) \(c.mid.mealCOB) \(c.mid.slopeMax) \(c.mid.slopeMin)")
            }
            let d = OrefDosing.determine(glucose: prepared.glucose,
                                         currentTemp: .init(duration: c.currenttemp.duration, rate: c.currenttemp.rate),
                                         insulin: prepared.insulin, profile: p, meal: prepared.meal,
                                         microBolusAllowed: c.micro, now: now)
            if !same(d.rate, c.out.rate) || !same(d.duration, c.out.duration) || !same(d.units, c.out.units)
                || !same(d.insulinReq, c.out.insulinReq) || !same(d.carbsReq, c.out.carbsReq) || !same(d.eventualBG, c.out.eventualBG) {
                diff.append("décision \(String(describing: d.rate)) \(String(describing: d.duration)) \(String(describing: d.units)) ≠ \(String(describing: c.out.rate)) \(String(describing: c.out.duration)) \(String(describing: c.out.units))")
            }
            if !diff.isEmpty { failures.append("cas \(n) : " + diff.joined(separator: " ; ")) }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) écarts avec oref0 :\n" + failures.prefix(20).joined(separator: "\n"))
    }

    func testNoGlucoseGivesNoDecision() {
        let p = OrefDosing.Profile(currentBasal: 1, maxBasal: 3, maxDailyBasal: 1, maxIOB: 5, sens: 40, carbRatio: 10,
                                   minBG: 100, maxBG: 100)
        XCTAssertNil(OrefInputs.decide(readings: [], boluses: [], temps: [], carbs: [], profile: p, currentTemp: .none,
                                       diaHours: 6, ultraRapid: false, microBolusAllowed: true, now: Date()))
    }

    /// Un capteur à la minute est ramené au rythme de 5 min.
    func testThinningKeepsFiveMinuteSpacing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let readings = (0..<60).map { OrefInputs.Reading(date: now.addingTimeInterval(-Double($0) * 60), mgdl: 120) }
        let thin = OrefInputs.thinned(readings, now: now)
        XCTAssertEqual(thin.count, 12)
        XCTAssertEqual(thin.first?.date, now)
    }
}
