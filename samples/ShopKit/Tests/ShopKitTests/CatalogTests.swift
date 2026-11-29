import XCTest
@testable import ShopKit

final class CatalogTests: XCTestCase {
    let apple = Product(sku: "A1", name: "Apple", price: Money(cents: 120), category: .food, weightGrams: 200, tags: ["fruit"])
    let book = Product(sku: "B1", name: "Swift Book", price: .of(30), category: .books, weightGrams: 800)
    let phone = Product(sku: "P1", name: "Phone", price: .of(600), category: .electronics, weightGrams: 6_000)

    func testFindAndCount() {
        let catalog = Catalog([apple, book, phone])
        XCTAssertEqual(catalog.count, 3)
        XCTAssertEqual(catalog.find("B1"), book)
        XCTAssertNil(catalog.find("nope"))
    }

    func testSearchMatchesNameTagAndSku() {
        let catalog = Catalog([apple, book, phone])
        XCTAssertEqual(catalog.search("fruit"), [apple])
        XCTAssertEqual(catalog.search("swift"), [book])
        XCTAssertEqual(catalog.search("p1"), [phone])
        XCTAssertEqual(catalog.search("", limit: 2), [apple, book])
    }

    func testSearchByCategory() {
        let catalog = Catalog([apple, book, phone])
        XCTAssertEqual(catalog.search("", category: .books), [book])
    }

    func testCheapest() {
        let catalog = Catalog([apple, book, phone])
        XCTAssertEqual(catalog.cheapest(in: .electronics), phone)
    }

    func testHeavyAndTax() {
        XCTAssertTrue(phone.isHeavy)
        XCTAssertFalse(book.isHeavy)
        XCTAssertTrue(Category.food.isTaxFree)
    }

    func testTotalWeight() {
        let catalog = Catalog([apple, book])
        XCTAssertEqual(catalog.totalWeight(of: ["A1", "B1", "missing"]), 1_000)
    }
}
