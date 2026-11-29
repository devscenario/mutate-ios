import XCTest
@testable import ShopKit

final class CartTests: XCTestCase {
    let book = Product(sku: "B1", name: "Book", price: .of(20), category: .books, weightGrams: 500)
    let food = Product(sku: "F1", name: "Bread", price: .of(3), category: .food, weightGrams: 400)

    func testAddMergesLines() throws {
        let cart = Cart()
        try cart.add(book)
        try cart.add(book, quantity: 2)
        try cart.add(food)
        XCTAssertEqual(cart.itemCount, 4)
        XCTAssertEqual(cart.lineItems.map(\.quantity), [3, 1])
    }

    func testRejectsInvalidQuantity() {
        let cart = Cart()
        XCTAssertThrowsError(try cart.add(book, quantity: 0))
        XCTAssertThrowsError(try cart.add(book, quantity: 100))
    }

    func testRemove() throws {
        let cart = Cart()
        try cart.add(book, quantity: 3)
        cart.remove("B1", quantity: 1)
        XCTAssertEqual(cart.itemCount, 2)
        cart.remove("B1")
        XCTAssertTrue(cart.isEmpty)
    }

    func testTotalsWithTaxAndShipping() throws {
        let cart = Cart()
        try cart.add(book, quantity: 2)
        try cart.add(food)
        let totals = cart.totals()
        XCTAssertEqual(totals.subtotal, .of(43))
        XCTAssertEqual(totals.tax, Money(cents: 360))
        XCTAssertEqual(totals.shipping, .of(7))
        XCTAssertEqual(totals.total, Money(cents: 5360))
    }

    func testFreeShippingAboveThreshold() throws {
        let cart = Cart()
        try cart.add(book, quantity: 6)
        XCTAssertEqual(cart.totals().shipping, .zero)
    }

    func testPercentDiscount() throws {
        let cart = Cart()
        try cart.add(book, quantity: 2)
        cart.addDiscount(.percentOff(10, minimum: .of(30)))
        XCTAssertEqual(cart.totals().discount, .of(4))
    }

    func testBuyNGetOne() throws {
        let cart = Cart()
        try cart.add(food, quantity: 7)
        cart.addDiscount(.buyNGetOne(sku: "F1", every: 3))
        XCTAssertEqual(cart.totals().discount, .of(6))
    }

    func testLoyalty() throws {
        let cart = Cart()
        try cart.add(book, quantity: 5)
        cart.addDiscount(.loyalty(pastOrders: 12))
        XCTAssertEqual(cart.totals().discount, .of(10))
    }

    func testListenersAreNotified() throws {
        let cart = Cart()
        var calls = 0
        cart.onChange { _ in calls += 1 }
        try cart.add(book)
        XCTAssertGreaterThan(calls, 0)
    }
}
