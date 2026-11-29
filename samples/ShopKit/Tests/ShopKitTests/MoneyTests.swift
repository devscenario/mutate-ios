import XCTest
@testable import ShopKit

final class MoneyTests: XCTestCase {
    func testArithmetic() {
        XCTAssertEqual(Money.of(3) + Money(cents: 50), Money(cents: 350))
        XCTAssertEqual(Money.of(3) - Money.of(1), Money.of(2))
        XCTAssertEqual(Money(cents: 125) * 4, Money.of(5))
    }

    func testPercentRoundsHalfUp() {
        XCTAssertEqual(Money(cents: 1000).percent(18), Money(cents: 180))
        XCTAssertEqual(Money(cents: 250).percent(1), Money(cents: 3))
    }

    func testDescription() {
        XCTAssertEqual(Money(cents: 1205).description, "12.05")
        XCTAssertEqual(Money(cents: -150).description, "-1.50")
    }

    func testApproval() {
        XCTAssertTrue(Money.of(5_000).needsApproval)
        XCTAssertFalse(Money.of(10).needsApproval)
    }

    func testOrdering() {
        XCTAssertLessThan(Money.of(1), Money.of(2))
        XCTAssertFalse(Money.of(2) < Money.of(2))
    }
}
