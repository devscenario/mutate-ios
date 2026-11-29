import XCTest
@testable import TipJar

@MainActor
final class TipCalculatorModelTests: XCTestCase {
    func testParsesBill() {
        let model = TipCalculatorModel()
        model.billText = "12,50"
        XCTAssertEqual(model.billCents, 1_250)
        model.billText = "abc"
        XCTAssertNil(model.billCents)
    }

    func testShareText() {
        let model = TipCalculatorModel()
        model.billText = "100"
        model.tipPercent = 10
        model.people = 2
        XCTAssertEqual(model.shareText, "55.00")
    }

    func testPeopleBounds() {
        let model = TipCalculatorModel()
        model.removePerson()
        XCTAssertEqual(model.people, 1)
        model.addPerson()
        XCTAssertEqual(model.people, 2)
    }

    func testSaveKeepsHistory() {
        let model = TipCalculatorModel()
        model.billText = "8"
        model.save()
        XCTAssertEqual(model.history, [800])
    }
}
