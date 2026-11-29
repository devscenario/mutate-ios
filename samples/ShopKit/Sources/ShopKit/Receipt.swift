/// Formats a receipt for printing. No test reaches it yet.
public enum Receipt {
    public static func lines(for cart: Cart) -> [String] {
        var out: [String] = []
        for line in cart.lineItems {
            let label = line.quantity > 1 ? "\(line.quantity) × \(line.product.name)" : line.product.name
            out.append("\(label)  \(line.subtotal)")
        }
        let totals = cart.totals()
        if totals.discount > .zero { out.append("Discount  -\(totals.discount)") }
        out.append("Total  \(totals.total)")
        return out
    }
}
