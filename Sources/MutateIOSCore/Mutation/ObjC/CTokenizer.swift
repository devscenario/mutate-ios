import Foundation

/// A C / Objective-C token with its byte range in the source. Comments, whitespace and preprocessor
/// lines are not tokens; their text stays in place because rewriting works on byte ranges.
struct CToken {
    enum Kind { case identifier, number, string, punct }
    var kind: Kind
    var text: String
    var start: Int
    var end: Int
}

enum CTokenizer {
    private static let puncts = ["<<=", ">>=", "...", "->", "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&", "||",
                                 "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "##", "::"]

    static func tokenize(_ source: String) -> [CToken] {
        let bytes = Array(source.utf8)
        var tokens: [CToken] = []
        var i = 0
        var lineStart = true
        func at(_ k: Int) -> UInt8 { k < bytes.count ? bytes[k] : 0 }
        while i < bytes.count {
            let c = bytes[i]
            if c == 10 { lineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 47, at(i + 1) == 47 { while i < bytes.count && bytes[i] != 10 { i += 1 }; continue }
            if c == 47, at(i + 1) == 42 {
                i += 2
                while i < bytes.count && !(bytes[i] == 42 && at(i + 1) == 47) { i += 1 }
                i += 2
                continue
            }
            if c == 35, lineStart { // preprocessor line, with continuations
                while i < bytes.count && !(bytes[i] == 10 && at(i - 1) != 92) { i += 1 }
                continue
            }
            lineStart = false
            let start = i
            if c == 34 || (c == 64 && at(i + 1) == 34) || c == 39 { // "…", @"…", '…'
                let quote: UInt8 = c == 39 ? 39 : 34
                i += c == 64 ? 2 : 1
                while i < bytes.count && bytes[i] != quote { if bytes[i] == 92 { i += 1 }; i += 1 }
                i += 1
                tokens.append(CToken(kind: .string, text: String(decoding: bytes[start..<min(i, bytes.count)], as: UTF8.self), start: start, end: min(i, bytes.count)))
                continue
            }
            if isIdentStart(c) || (c == 64 && isIdentStart(at(i + 1))) {
                i += 1
                while i < bytes.count && isIdent(bytes[i]) { i += 1 }
                tokens.append(CToken(kind: .identifier, text: String(decoding: bytes[start..<i], as: UTF8.self), start: start, end: i))
                continue
            }
            if c >= 48 && c <= 57 || (c == 46 && at(i + 1) >= 48 && at(i + 1) <= 57) {
                i += 1
                while i < bytes.count && (isIdent(bytes[i]) || bytes[i] == 46) { i += 1 }
                tokens.append(CToken(kind: .number, text: String(decoding: bytes[start..<i], as: UTF8.self), start: start, end: i))
                continue
            }
            var matched = String(UnicodeScalar(c))
            for p in puncts where Array(p.utf8) == Array(bytes[i..<min(i + p.utf8.count, bytes.count)]) { matched = p; break }
            i += matched.utf8.count
            tokens.append(CToken(kind: .punct, text: matched, start: start, end: i))
        }
        return tokens
    }

    private static func isIdentStart(_ c: UInt8) -> Bool { c == 95 || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    private static func isIdent(_ c: UInt8) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }

    /// For each opening `(`, `[`, `{` its matching closer, by token index.
    static func matches(_ tokens: [CToken]) -> [Int: Int] {
        var stack: [Int] = []
        var result: [Int: Int] = [:]
        for (index, token) in tokens.enumerated() where token.kind == .punct {
            switch token.text {
            case "(", "[", "{": stack.append(index)
            case ")", "]", "}": if let open = stack.popLast() { result[open] = index }
            default: break
            }
        }
        return result
    }
}
