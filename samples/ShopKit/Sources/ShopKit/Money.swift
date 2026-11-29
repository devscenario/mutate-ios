/// An amount in cents, so sums never drift.
public struct Money: Comparable, Hashable, CustomStringConvertible, Sendable {
    public let cents: Int

    public init(cents: Int) { self.cents = cents }

    public static let zero = Money(cents: 0)

    public static func of(_ units: Int) -> Money { Money(cents: units * 100) }

    public static func + (lhs: Money, rhs: Money) -> Money { Money(cents: lhs.cents + rhs.cents) }
    public static func - (lhs: Money, rhs: Money) -> Money { Money(cents: lhs.cents - rhs.cents) }
    public static func * (lhs: Money, factor: Int) -> Money { Money(cents: lhs.cents * factor) }
    public static func < (lhs: Money, rhs: Money) -> Bool { lhs.cents < rhs.cents }

    /// `rate` percent of this amount, rounded half up.
    public func percent(_ rate: Int) -> Money {
        Money(cents: (cents * rate + 50) / 100)
    }

    public var isNegative: Bool { cents < 0 }

    /// Amounts above 1000.00 need a manager's approval.
    public var needsApproval: Bool { cents > 100_000 }

    public var description: String {
        let sign = cents < 0 ? "-" : ""
        let absolute = abs(cents)
        let fraction = absolute % 100
        return "\(sign)\(absolute / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }
}
