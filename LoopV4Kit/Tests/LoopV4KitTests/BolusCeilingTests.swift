import XCTest
@testable import LoopV4Kit

final class BolusCeilingTests: XCTestCase {
    func testUnderAndAtLimitPass() {
        XCTAssertFalse(BolusCeiling.exceeds(recent: 0, units: 5))
        XCTAssertFalse(BolusCeiling.exceeds(recent: 20, units: 5), "25 U pile : permis")
    }

    func testOverLimitOrUnknownAsks() {
        XCTAssertTrue(BolusCeiling.exceeds(recent: 20, units: 5.05))
        XCTAssertTrue(BolusCeiling.exceeds(recent: 25, units: 0.1))
        XCTAssertTrue(BolusCeiling.exceeds(recent: nil, units: 1), "total inconnu : on demande")
        XCTAssertTrue(BolusCeiling.exceeds(recent: .nan, units: 1))
    }

    func testMessages() {
        XCTAssertTrue(BolusCeiling.blockedBody(units: 1.5, recent: 24).contains("1,5 U"))
        XCTAssertTrue(BolusCeiling.blockedBody(units: 1.5, recent: 24).contains("Déjà 24 U"))
        XCTAssertTrue(BolusCeiling.confirmBody(units: 6, recent: nil).contains("n'a pas pu être lu"))
    }
}
