public enum Category: Int, CaseIterable, Sendable {
    case food = 0, books = 9, electronics = 18, clothing = 19

    public var taxRate: Int { rawValue }
    public var isTaxFree: Bool { taxRate == 0 }
}

public struct Product: Hashable, Sendable {
    public let sku: String
    public let name: String
    public let price: Money
    public let category: Category
    public let weightGrams: Int
    public let tags: Set<String>

    public init(sku: String, name: String, price: Money, category: Category, weightGrams: Int = 0, tags: Set<String> = []) {
        self.sku = sku
        self.name = name
        self.price = price
        self.category = category
        self.weightGrams = weightGrams
        self.tags = tags
    }

    public var isHeavy: Bool { weightGrams > 5_000 }

    public func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if needle.isEmpty { return true }
        return name.lowercased().contains(needle) || sku.lowercased() == needle || tags.contains { $0.lowercased() == needle }
    }
}

public final class Catalog {
    private let bySku: [String: Product]

    public init(_ products: [Product]) {
        var map: [String: Product] = [:]
        for product in products { map[product.sku] = product }
        bySku = map
    }

    public var count: Int { bySku.count }

    public func find(_ sku: String) -> Product? { bySku[sku] }

    public func search(_ query: String, category: Category? = nil, limit: Int = 20) -> [Product] {
        let found = bySku.values
            .filter { category == nil || $0.category == category }
            .filter { $0.matches(query) }
            .sorted { $0.price != $1.price ? $0.price < $1.price : $0.name < $1.name }
        return Array(found.prefix(limit))
    }

    public func cheapest(in category: Category) -> Product? {
        bySku.values.filter { $0.category == category }.min { $0.price < $1.price }
    }

    public func totalWeight(of skus: [String]) -> Int {
        var total = 0
        for sku in skus {
            guard let product = find(sku) else { continue }
            total += product.weightGrams
        }
        return total
    }
}
import Foundation
