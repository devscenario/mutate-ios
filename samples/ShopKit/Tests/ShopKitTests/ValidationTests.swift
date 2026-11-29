import Testing
@testable import ShopKit

/// Swift Testing, next to the XCTest files of the same target: mutate-ios runs both.
@Suite struct ValidationTests {
    @Test(arguments: ["ana@example.com", "Ana@Example.ORG"])
    func acceptsAllowedDomains(_ email: String) {
        #expect(Validation.isValidEmail(email))
    }

    @Test func rejectsOtherDomainsAndEmptyNames() {
        #expect(!Validation.isValidEmail("ana@elsewhere.com"))
        #expect(!Validation.isValidEmail("@example.com"))
    }

    @Test func cardNumber() {
        #expect(Validation.isValidCardNumber("4539 1488 0343 6467"))
        #expect(!Validation.isValidCardNumber("4539 1488 0343 6468"))
        #expect(!Validation.isValidCardNumber("1234"))
    }

    @Test func password() {
        #expect(Validation.isStrongPassword("Secret12345"))
        #expect(!Validation.isStrongPassword("secret12345"))
    }
}

@Test func moneyDescriptionPadsCents() {
    #expect(Money(cents: 1205).description == "12.05")
}
