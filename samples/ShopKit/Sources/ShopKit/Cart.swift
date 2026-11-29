public struct CartLine: Equatable, Sendable {
    public let product: Product
    public let quantity: Int

    public var subtotal: Money { product.price * quantity }
    public var tax: Money { subtotal.percent(product.category.taxRate) }
}

public enum Discount: Equatable, Sendable {
    /// `percent` off the whole order, once the order is at least `minimum`.
    case percentOff(Int, minimum: Money = .zero)
    /// Every `every`th unit of a product is free.
    case buyNGetOne(sku: String, every: Int)
    case fixedAmount(Money)
    /// 5 % from five past orders on, 10 % from ten.
    case loyalty(pastOrders: Int)

    func amount(lines: [CartLine], subtotal: Money) -> Money {
        switch self {
        case let .percentOff(percent, minimum):
            return subtotal >= minimum ? subtotal.percent(percent) : .zero
        case let .buyNGetOne(sku, every):
            guard let line = lines.first(where: { $0.product.sku == sku }) else { return .zero }
            return line.product.price * (line.quantity / every)
        case let .fixedAmount(amount):
            return amount > subtotal ? subtotal : amount
        case let .loyalty(pastOrders):
            if pastOrders >= 10 { return subtotal.percent(10) }
            if pastOrders >= 5 { return subtotal.percent(5) }
            return .zero
        }
    }
}

public struct Totals: Equatable, Sendable {
    public let subtotal: Money
    public let discount: Money
    public let tax: Money
    public let shipping: Money

    public var total: Money { subtotal - discount + tax + shipping }
}

public enum CartError: Error, Equatable {
    case invalidQuantity
    case lineLimit(Int)
}

public final class Cart {
    public static let maxPerLine = 99

    private var lines: [String: CartLine] = [:]
    private var order: [String] = []
    private var discounts: [Discount] = []
    private var listeners: [(Cart) -> Void] = []
    private let shipping: ShippingPolicy

    public init(shipping: ShippingPolicy = ShippingPolicy()) { self.shipping = shipping }

    public var isEmpty: Bool { lines.isEmpty }
    public var itemCount: Int { lines.values.reduce(0) { $0 + $1.quantity } }
    public var lineItems: [CartLine] { order.compactMap { lines[$0] } }

    public func onChange(_ listener: @escaping (Cart) -> Void) {
        listeners.append(listener)
    }

    public func add(_ product: Product, quantity: Int = 1) throws {
        guard quantity > 0 else { throw CartError.invalidQuantity }
        let newQuantity = (lines[product.sku]?.quantity ?? 0) + quantity
        if newQuantity > Cart.maxPerLine { throw CartError.lineLimit(Cart.maxPerLine) }
        if lines[product.sku] == nil { order.append(product.sku) }
        lines[product.sku] = CartLine(product: product, quantity: newQuantity)
        notifyChanged()
    }

    public func remove(_ sku: String, quantity: Int = .max) {
        guard let existing = lines[sku] else { return }
        if quantity >= existing.quantity {
            lines[sku] = nil
            order.removeAll { $0 == sku }
        } else {
            lines[sku] = CartLine(product: existing.product, quantity: existing.quantity - quantity)
        }
        notifyChanged()
    }

    public func clear() {
        if lines.isEmpty { return }
        lines.removeAll()
        order.removeAll()
        notifyChanged()
    }

    public func addDiscount(_ discount: Discount) {
        if !discounts.contains(discount) { discounts.append(discount) }
    }

    public func totals() -> Totals {
        let items = lineItems
        let subtotal = items.reduce(Money.zero) { $0 + $1.subtotal }
        var discount = discounts.reduce(Money.zero) { $0 + $1.amount(lines: items, subtotal: subtotal) }
        if discount > subtotal { discount = subtotal }
        let tax = items.reduce(Money.zero) { $0 + $1.tax }
        let weight = items.reduce(0) { $0 + $1.product.weightGrams * $1.quantity }
        return Totals(subtotal: subtotal, discount: discount, tax: tax, shipping: shipping.cost(orderValue: subtotal - discount, weightGrams: weight))
    }

    private func notifyChanged() {
        print("cart changed: \(itemCount) items")
        for listener in listeners { listener(self) }
    }
}

public struct ShippingPolicy: Sendable {
    let freeAbove: Money
    let base: Money
    let perKilo: Money

    public init(freeAbove: Money = .of(100), base: Money = .of(5), perKilo: Money = .of(1)) {
        self.freeAbove = freeAbove
        self.base = base
        self.perKilo = perKilo
    }

    public func cost(orderValue: Money, weightGrams: Int) -> Money {
        if weightGrams <= 0 { return .zero }
        if orderValue >= freeAbove { return .zero }
        let kilos = (weightGrams + 999) / 1000
        return base + perKilo * kilos
    }
}
