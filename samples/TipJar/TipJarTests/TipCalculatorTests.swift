import XCTest
@testable import TipJar

@MainActor
final class TipCalculatorTests: XCTestCase {
    func testTipAndTotal() {
        let calc = TipCalculator(billCents: 10_000, tipPercent: 15, people: 1)
        XCTAssertEqual(calc.tipCents, 1_500)
        XCTAssertEqual(calc.totalCents, 11_500)
    }

    func testShareRoundsUp() {
        let calc = TipCalculator(billCents: 10_000, tipPercent: 0, people: 3)
        XCTAssertEqual(calc.shareCents, 3_334)
        XCTAssertEqual(calc.overpaymentCents, 2)
    }

    func testSuggestedTip() {
        XCTAssertEqual(TipCalculator.suggestedTip(forRating: 5), 20)
        XCTAssertEqual(TipCalculator.suggestedTip(forRating: 1), 10)
    }

    func testFormat() {
        XCTAssertEqual(TipCalculator.format(cents: 1_205), "12.05")
    }
}
