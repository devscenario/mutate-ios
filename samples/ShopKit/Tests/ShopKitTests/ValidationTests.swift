import XCTest
@testable import ShopKit

final class ValidationTests: XCTestCase {
    func testEmail() {
        XCTAssertTrue(Validation.isValidEmail("ana@example.com"))
        XCTAssertFalse(Validation.isValidEmail("ana@elsewhere.com"))
        XCTAssertFalse(Validation.isValidEmail("@example.com"))
    }

    func testCardNumber() {
        XCTAssertTrue(Validation.isValidCardNumber("4539 1488 0343 6467"))
        XCTAssertFalse(Validation.isValidCardNumber("4539 1488 0343 6468"))
        XCTAssertFalse(Validation.isValidCardNumber("1234"))
    }

    func testPassword() {
        XCTAssertTrue(Validation.isStrongPassword("Secret12345"))
        XCTAssertFalse(Validation.isStrongPassword("secret12345"))
    }
}
