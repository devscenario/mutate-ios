import Foundation

/// Splits a bill with a tip between people, rounding each share up to the cent.
struct TipCalculator {
    var billCents: Int
    var tipPercent: Int
    var people: Int

    var tipCents: Int { (billCents * tipPercent + 50) / 100 }
    var totalCents: Int { billCents + tipCents }

    /// Each person's share, rounded up so the bill is always covered.
    var shareCents: Int {
        guard people > 0 else { return totalCents }
        return (totalCents + people - 1) / people
    }

    /// What the rounding adds on top of the total.
    var overpaymentCents: Int { shareCents * max(people, 1) - totalCents }

    static func suggestedTip(forRating rating: Int) -> Int {
        if rating >= 5 { return 20 }
        if rating >= 3 { return 15 }
        return 10
    }

    static func format(cents: Int) -> String {
        let sign = cents < 0 ? "-" : ""
        let value = abs(cents)
        return String(format: "%@%d.%02d", sign, value / 100, value % 100)
    }
}
