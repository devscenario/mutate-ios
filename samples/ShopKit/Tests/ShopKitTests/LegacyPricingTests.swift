import XCTest
import LegacyPricing

/// Swift tests for the Objective-C target.
final class LegacyPricingTests: XCTestCase {
    let rules = LPPriceRules(freeShippingAbove: 5_000)

    func testFreeShipping() {
        XCTAssertTrue(rules.qualifies(forFreeShipping: 6_000))
        XCTAssertFalse(rules.qualifies(forFreeShipping: 100))
    }

    func testBulkDiscount() {
        XCTAssertEqual(rules.bulkDiscount(forQuantity: 20, unitCents: 100), 100)
        XCTAssertEqual(rules.bulkDiscount(forQuantity: 5, unitCents: 100), 0)
    }

    func testCouponCode() {
        XCTAssertEqual(rules.couponCode(forTier: 2), "TIER2")
        XCTAssertNil(rules.couponCode(forTier: 0))
    }

    func testRecordPurchase() {
        rules.recordPurchase(250)
        XCTAssertEqual(rules.history, [250])
    }

    func testSku() {
        XCTAssertTrue(LPIsValidSku("SKU123"))
    }
}
