import Observation

@Observable
final class TipCalculatorModel {
    var billText = ""
    var tipPercent = 15
    var people = 1
    private(set) var history: [Int] = []

    var billCents: Int? {
        let cleaned = billText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value >= 0 else { return nil }
        return Int((value * 100).rounded())
    }

    var canSplit: Bool { billCents != nil && people > 0 }

    var shareText: String {
        guard let bill = billCents else { return "–" }
        return TipCalculator.format(cents: TipCalculator(billCents: bill, tipPercent: tipPercent, people: people).shareCents)
    }

    func addPerson() {
        if people < 20 { people += 1 }
    }

    func removePerson() {
        if people > 1 { people -= 1 }
    }

    func save() {
        guard let bill = billCents else { return }
        history.append(bill)
        print("saved \(bill)")
    }
}
