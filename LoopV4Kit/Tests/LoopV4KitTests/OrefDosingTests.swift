import XCTest
@testable import LoopV4Kit

/// L'algorithme de Trio porté en Swift doit décider exactement comme le code d'origine (oref0, determine-basal.js)
/// sur les 800 situations de Fixtures/oref-reference.json, produites en faisant tourner ce code d'origine.
final class OrefDosingTests: XCTestCase {
    struct Case: Decodable {
        struct GS: Decodable { let glucose, delta, short_avgdelta, long_avgdelta, date: Double }
        struct M: Decodable { let carbs, mealCOB, slopeMax, slopeMin, lastCarbTime: Double }
        struct LT: Decodable { let date, duration, rate: Double }
        struct P: Decodable {
            let current_basal, max_basal, max_daily_basal, max_iob, sens, carb_ratio, carbsReqThreshold: Double
            let skip_neutral_temps, enableSMB_always, enableUAM: Bool
        }
        struct CT: Decodable { let duration, rate: Double }
        struct Out: Decodable { let rate, duration, units, insulinReq, carbsReq, eventualBG: Double? }
        struct Dbg: Decodable { let minGuardBG, minPredBG, eventualBG, naive_eventualBG: Double }
        let now: Double, micro: Bool, gs: GS, meal: M, iob0: Double, act: [Double], zt: [Double]
        let lastBolusTime: Double, lastTemp: LT, profile: P, currenttemp: CT, out: Out, dbg: Dbg?
    }

    static func loadCases() throws -> [Case] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "oref-reference", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

    static func decide(_ c: Case) -> OrefDosing.Decision {
        var p = OrefDosing.Profile(currentBasal: c.profile.current_basal, maxBasal: c.profile.max_basal,
                                   maxDailyBasal: c.profile.max_daily_basal, maxIOB: c.profile.max_iob,
                                   sens: c.profile.sens, carbRatio: c.profile.carb_ratio, minBG: 100, maxBG: 100)
        p.skipNeutralTemps = c.profile.skip_neutral_temps
        p.enableSMBAlways = c.profile.enableSMB_always
        p.enableUAM = c.profile.enableUAM
        p.carbsReqThreshold = c.profile.carbsReqThreshold
        return OrefDosing.determine(
            glucose: .init(glucose: c.gs.glucose, delta: c.gs.delta, shortAvgDelta: c.gs.short_avgdelta,
                           longAvgDelta: c.gs.long_avgdelta, date: date(c.gs.date)),
            currentTemp: .init(duration: c.currenttemp.duration, rate: c.currenttemp.rate),
            insulin: .init(iob: c.iob0, activity: c.act, zeroTempActivity: c.zt, lastBolusTime: date(c.lastBolusTime),
                           lastTemp: (date(c.lastTemp.date), c.lastTemp.duration, c.lastTemp.rate)),
            profile: p,
            meal: .init(carbs: c.meal.carbs, mealCOB: c.meal.mealCOB, slopeFromMaxDeviation: c.meal.slopeMax,
                        slopeFromMinDeviation: c.meal.slopeMin, lastCarbTime: date(c.meal.lastCarbTime)),
            microBolusAllowed: c.micro, now: date(c.now))
    }

    func testMatchesOriginalOnEveryReferenceCase() throws {
        let cases = try Self.loadCases()
        XCTAssertEqual(cases.count, 800)
        var failures: [String] = []
        func same(_ a: Double?, _ b: Double?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return abs(x - y) < 1e-6
            default: return false
            }
        }
        for (n, c) in cases.enumerated() {
            let d = Self.decide(c)
            var diff: [String] = []
            if !same(d.rate, c.out.rate) { diff.append("débit \(String(describing: d.rate)) ≠ \(String(describing: c.out.rate))") }
            if !same(d.duration, c.out.duration) { diff.append("durée \(String(describing: d.duration)) ≠ \(String(describing: c.out.duration))") }
            if !same(d.units, c.out.units) { diff.append("microbolus \(String(describing: d.units)) ≠ \(String(describing: c.out.units))") }
            if !same(d.insulinReq, c.out.insulinReq) { diff.append("insulinReq \(String(describing: d.insulinReq)) ≠ \(String(describing: c.out.insulinReq))") }
            if !same(d.carbsReq, c.out.carbsReq) { diff.append("carbsReq \(String(describing: d.carbsReq)) ≠ \(String(describing: c.out.carbsReq))") }
            if !same(d.eventualBG, c.out.eventualBG) { diff.append("eventualBG \(String(describing: d.eventualBG)) ≠ \(String(describing: c.out.eventualBG))") }
            if let g = c.dbg {
                if !same(d.minGuardBG, g.minGuardBG) { diff.append("minGuardBG \(String(describing: d.minGuardBG)) ≠ \(g.minGuardBG)") }
                if !same(d.minPredBG, g.minPredBG) { diff.append("minPredBG \(String(describing: d.minPredBG)) ≠ \(g.minPredBG)") }
            }
            if !diff.isEmpty { failures.append("cas \(n) : " + diff.joined(separator: " ; ")) }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) écarts avec oref0 :\n" + failures.prefix(25).joined(separator: "\n"))
    }

    /// Les cas de référence couvrent bien chaque type de décision.
    func testReferenceCoversEveryKindOfDecision() throws {
        let cases = try Self.loadCases()
        XCTAssertGreaterThan(cases.filter { $0.out.units != nil }.count, 100)
        XCTAssertGreaterThan(cases.filter { $0.out.rate == 0 && $0.out.duration ?? 0 > 0 }.count, 100)
        XCTAssertGreaterThan(cases.filter { ($0.out.rate ?? 0) > $0.profile.current_basal }.count, 100)
        XCTAssertGreaterThan(cases.filter { $0.out.rate == nil }.count, 20)
        XCTAssertGreaterThan(cases.filter { $0.out.carbsReq != nil }.count, 20)
    }

    func testIncoherentInputGivesNoDose() {
        let p = OrefDosing.Profile(currentBasal: 1, maxBasal: 3, maxDailyBasal: 1, maxIOB: 5, sens: .nan, carbRatio: 10,
                                   minBG: 100, maxBG: 100)
        let d = OrefDosing.determine(
            glucose: .init(glucose: 250, delta: 5, shortAvgDelta: 5, longAvgDelta: 5, date: Date()),
            currentTemp: .none,
            insulin: .init(iob: 0, activity: Array(repeating: 0, count: 48), zeroTempActivity: Array(repeating: 0, count: 48),
                           lastBolusTime: .distantPast),
            profile: p, meal: .init(carbs: 0, mealCOB: 0, slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0, lastCarbTime: .distantPast),
            microBolusAllowed: true, now: Date())
        XCTAssertNotNil(d.error)
        XCTAssertNil(d.units)
        XCTAssertNil(d.rate)
    }
}
