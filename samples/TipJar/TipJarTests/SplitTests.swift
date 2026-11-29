import Testing
@testable import TipJar

@MainActor
@Suite struct SplitTests {
    @Test(arguments: [(0, 1), (1, 2), (19, 20), (25, 20)])
    func addPersonStopsAtTwenty(taps: Int, people: Int) {
        let model = TipCalculatorModel()
        for _ in 0..<taps { model.addPerson() }
        #expect(model.people == people)
    }

    @Test func suggestedTipForAMiddleRating() {
        #expect(TipCalculator.suggestedTip(forRating: 3) == 15)
    }
}
