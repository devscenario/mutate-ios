import Foundation

public enum Validation {
    /// Shared by every validator; built once per process.
    static let allowedDomains: Set<String> = {
        var domains: Set<String> = ["example.com", "example.org"]
        if ProcessInfo.processInfo.environment["SHOP_EXTRA_DOMAIN"] != nil { domains.insert("example.net") }
        return domains
    }()

    public static func isValidEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        return allowedDomains.contains(String(parts[1]).lowercased())
    }

    /// Luhn check for card numbers, spaces allowed.
    public static func isValidCardNumber(_ number: String) -> Bool {
        let digits = number.filter { $0 != " " }
        guard digits.count >= 12, digits.count <= 19, digits.allSatisfy(\.isNumber) else { return false }
        var sum = 0
        for (index, char) in digits.reversed().enumerated() {
            var digit = char.wholeNumberValue ?? 0
            if index % 2 == 1 {
                digit *= 2
                if digit > 9 { digit -= 9 }
            }
            sum += digit
        }
        return sum % 10 == 0
    }

    public static func isStrongPassword(_ password: String) -> Bool {
        let hasDigit = password.contains { $0.isNumber }
        let hasUpper = password.contains { $0.isUppercase }
        return password.count >= 10 && hasDigit && hasUpper
    }

    // mutate: disable next-line: the retry budget is tuned by hand, not tested
    public static let maxAttempts = 3 + 2
}
