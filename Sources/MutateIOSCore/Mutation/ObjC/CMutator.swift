import Foundation

/// Objective-C (`.m`) and C (`.c`) files, the lightweight way: no full parser, a tokenizer plus a small
/// precedence parser for the expressions where most logic lives. Mutated:
///
/// - conditions of `if`, `while` and `for`, `return` expressions and the right-hand side of assignments in
///   function bodies: relational, equality, logical, `+`/`-`/`*`/`/`/`%` (a `*` after an operand inside an
///   expression is multiplication; declarations are never parsed as expressions), `!` removal,
///   `YES`/`NO` and `true`/`false`; compound assignments (`+=` ↔ `-=`, `*=` ↔ `/=`);
/// - return values, from the method's or function's declared type (`BOOL`, numbers, object pointers);
/// - message sends and function calls standing alone as statements (removed).
///
/// The schemata are the Swift ones in C: a ternary chain per site, `static` helpers at the top of the file.
final class CMutator {
    private let path: String
    private let source: String
    private let bytes: [UInt8]
    private let tokens: [CToken]
    private let pairs: [Int: Int]
    private let lineStarts: [Int]
    private let directives: SourceDirectives
    private let settings: SchemataRewriter.Settings
    private let ids: IdAllocator
    private(set) var mutants: [Mutant] = []
    private var emittedAny = false

    static let ignoredCalls: Set<String> = ["NSLog", "NSAssert", "NSCAssert", "NSParameterAssert", "NSCParameterAssert", "printf", "fprintf",
                                            "assert", "abort", "exit", "os_log", "DDLogDebug", "DDLogInfo", "DDLogWarn", "DDLogError", "DDLogVerbose"]
    private static let precedence: [String: Int] = ["||": 1, "&&": 2, "|": 3, "^": 4, "&": 5, "==": 6, "!=": 6, "<": 7, "<=": 7, ">": 7, ">=": 7,
                                                    "<<": 8, ">>": 8, "+": 9, "-": 9, "*": 10, "/": 10, "%": 10]
    private static let separators: Set<String> = ["?", ":", ",", "=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]

    init(path: String, source: String, settings: SchemataRewriter.Settings, ids: IdAllocator) {
        self.path = path
        self.source = source
        self.bytes = Array(source.utf8)
        self.tokens = CTokenizer.tokenize(source)
        self.pairs = CTokenizer.matches(tokens)
        var starts = [0]
        for (i, b) in bytes.enumerated() where b == 10 { starts.append(i + 1) }
        self.lineStarts = starts
        self.directives = SourceDirectives(source: source)
        self.settings = settings
        self.ids = ids
    }

    /// The schemata text, or nil when nothing is compiled in.
    func rewrite() -> String? {
        var edits: [(start: Int, end: Int, text: String)] = []
        for (i, token) in tokens.enumerated() {
            switch (token.kind, token.text) {
            case (.identifier, "if"), (.identifier, "while"):
                guard let open = next(i, "("), let close = pairs[open], close > open + 1, !contains(open + 1, close, "{") else { continue }
                edits.append((tokens[open + 1].start, tokens[close - 1].end, render(open + 1, close)))
            case (.identifier, "for"):
                guard let open = next(i, "("), let close = pairs[open] else { continue }
                let semis = topLevel(open + 1, close).filter { tokens[$0].text == ";" }
                guard semis.count == 2, semis[1] > semis[0] + 1, !contains(semis[0] + 1, semis[1], "{") else { continue }
                edits.append((tokens[semis[0] + 1].start, tokens[semis[1] - 1].end, render(semis[0] + 1, semis[1])))
            case (.identifier, "return"):
                guard let end = statementEnd(i + 1), end > i + 1, !contains(i + 1, end, "{") else { continue }
                edits.append((tokens[i + 1].start, tokens[end - 1].end, returnSite(i, i + 1, end)))
            case (.punct, "["), (.identifier, _):
                if let edit = assignment(i) ?? removableCall(i) { edits.append(edit) }
            default:
                continue
            }
        }
        guard emittedAny else { return nil }
        var out = bytes
        for edit in edits.sorted(by: { $0.start > $1.start }) where edit.start < edit.end {
            out.replaceSubrange(edit.start..<edit.end, with: Array(edit.text.utf8))
        }
        return SupportCode.cSchemata(suffix: settings.suffix) + String(decoding: out, as: UTF8.self)
    }

    // MARK: - Expressions

    /// The text of tokens [lo, hi) with every mutation site inside rewritten.
    private func render(_ lo: Int, _ hi: Int) -> String {
        guard lo < hi else { return "" }
        let separators = topLevel(lo, hi).filter { Self.separators.contains(tokens[$0].text) }
        if !separators.isEmpty { // a ternary, a comma list or an assignment: each part on its own
            var out = "", start = lo
            for s in separators {
                out += render(start, s) + gap(s > lo ? s - 1 : s, s) + tokens[s].text + gap(s, s + 1)
                start = s + 1
            }
            return out + render(start, hi)
        }
        if let split = lowestBinary(lo, hi) {
            let op = tokens[split].text
            let lhs = render(lo, split), rhs = render(split + 1, hi)
            let original = lhs + gap(split - 1, split) + op + gap(split, split + 1) + rhs
            let variants = Self.variants(op, leftIsText: tokens[lo].kind == .string, rightIsText: tokens[split + 1].kind == .string)
            guard !variants.isEmpty else { return original }
            let shownLeft = display(lo, split), shownRight = display(split + 1, hi)
            return site(lo, hi, original: original, candidates: variants.map { oper, newOp in
                .init(op: oper, original: "\(shownLeft) \(op) \(shownRight)", replacement: "\(shownLeft) \(newOp) \(shownRight)",
                      description: "changed \(op) to \(newOp)", code: "\(lhs) \(newOp) \(rhs)")
            })
        }
        let first = tokens[lo]
        if first.text == "!", hi - lo > 1 {
            let inner = render(lo + 1, hi)
            return site(lo, hi, original: "!" + gap(lo, lo + 1) + inner, candidates: [
                .init(op: .removeNegation, original: display(lo, hi), replacement: display(lo + 1, hi), description: "removed negation", code: inner),
            ])
        }
        if first.text == "(", pairs[lo] == hi - 1 { return "(" + gap(lo, lo + 1) + render(lo + 1, hi - 1) + gap(hi - 2, hi - 1) + ")" }
        if hi - lo == 1, let flipped = ["YES": "NO", "NO": "YES", "true": "false", "false": "true"][first.text] {
            return site(lo, hi, original: first.text, candidates: [
                .init(op: .booleanLiterals, original: first.text, replacement: flipped, description: "changed \(first.text) to \(flipped)", code: flipped),
            ])
        }
        return text(lo, hi)
    }

    private static func variants(_ op: String, leftIsText: Bool, rightIsText: Bool) -> [(MutationOperator, String)] {
        switch op {
        case "==": return [(.negateConditionals, "!=")]
        case "!=": return [(.negateConditionals, "==")]
        case "<": return [(.conditionalsBoundary, "<="), (.negateConditionals, ">=")]
        case "<=": return [(.conditionalsBoundary, "<"), (.negateConditionals, ">")]
        case ">": return [(.conditionalsBoundary, ">="), (.negateConditionals, "<=")]
        case ">=": return [(.conditionalsBoundary, ">"), (.negateConditionals, "<")]
        case "&&": return [(.logicalOperators, "||")]
        case "||": return [(.logicalOperators, "&&")]
        case "+": return leftIsText || rightIsText ? [] : [(.math, "-")]
        case "-": return [(.math, "+")]
        case "*": return [(.math, "/")] // in an expression, after an operand: multiplication, never a pointer
        case "/": return [(.math, "*")]
        case "%": return [(.math, "*")]
        default: return []
        }
    }

    /// The binary operator to split [lo, hi) at: the lowest precedence, the rightmost of equals (left associative).
    private func lowestBinary(_ lo: Int, _ hi: Int) -> Int? {
        var best: (index: Int, rank: Int)?
        for k in topLevel(lo, hi) where k > lo && k < hi - 1 {
            guard let rank = Self.precedence[tokens[k].text], endsOperand(k - 1) else { continue }
            if best == nil || rank <= best!.rank { best = (k, rank) }
        }
        return best?.index
    }

    /// True when token [k] can end an operand, so the token after it is a binary operator.
    private func endsOperand(_ k: Int) -> Bool {
        let t = tokens[k]
        switch t.kind {
        case .identifier: return !["return", "sizeof", "case", "else", "do"].contains(t.text)
        case .number, .string: return true
        case .punct: return t.text == ")" || t.text == "]" || ((t.text == "++" || t.text == "--") && k > 0 && endsOperand(k - 1))
        }
    }

    // MARK: - Statements

    private func returnSite(_ returnIndex: Int, _ lo: Int, _ hi: Int) -> String {
        let rendered = render(lo, hi)
        guard let kind = returnKind(at: returnIndex) else { return rendered }
        let text = self.text(lo, hi)
        let replacement: String?
        switch kind {
        case .bool:
            if ["YES", "true"].contains(text) || ["NO", "false"].contains(text) {
                replacement = nil // the boolean literal operator flips it already
            } else if lowestBinary(lo, hi) != nil || tokens[lo].text == "!" {
                replacement = nil // a comparison is the conditional operators' job
            } else {
                replacement = "!(\(rendered))"
            }
        case .number: replacement = text == "0" ? "1" : "0"
        case .object: replacement = ["nil", "NULL", "Nil"].contains(text) ? nil : "nil"
        }
        guard let replacement else { return rendered }
        return site(lo, hi, original: rendered, candidates: [
            .init(op: .returnValues, original: "return \(display(lo, hi))", replacement: "return \(replacement)",
                  description: "replaced return value with \(replacement)", code: replacement),
        ])
    }

    private static let statementKeywords: Set<String> = ["if", "while", "for", "return", "switch", "case", "do", "else", "default", "goto",
                                                          "break", "continue", "@try", "@catch", "@finally", "@synchronized", "@autoreleasepool", "throw", "try"]
    private static let assignments: Set<String> = ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]
    private static let compound: [String: String] = ["+=": "-=", "-=": "+=", "*=": "/=", "/=": "*="]

    /// `target = expression;` (or `+=` …) in a function body: the right-hand side's sites, and the compound
    /// operator swapped.
    private func assignment(_ i: Int) -> (start: Int, end: Int, text: String)? {
        guard i > 0, ["{", "}", ";"].contains(tokens[i - 1].text), !Self.statementKeywords.contains(tokens[i].text), directlyInBlock(i),
              let end = statementEnd(i), end > i + 2, !contains(i, end, "{"), insideFunctionBody(i),
              let k = topLevel(i, end).first(where: { Self.assignments.contains(tokens[$0].text) }), k > i, k + 1 < end else { return nil }
        let rhs = render(k + 1, end)
        let op = tokens[k].text
        guard let newOp = Self.compound[op] else { return (tokens[k + 1].start, tokens[end - 1].end, rhs) }
        let lhs = text(i, k)
        let original = lhs + gap(k - 1, k) + op + gap(k, k + 1) + rhs
        let replaced = site(i, end, original: original, candidates: [
            .init(op: .math, original: display(i, end), replacement: "\(display(i, k)) \(newOp) \(display(k + 1, end))",
                  description: "changed \(op) to \(newOp)", code: "\(lhs) \(newOp) \(rhs)"),
        ])
        return (tokens[i].start, tokens[end - 1].end, replaced)
    }

    /// True inside a function, method, block or lambda body, not inside an `enum`, `struct` or `union`
    /// body, an initializer or an instance-variable block, where values must stay constant expressions.
    private func insideFunctionBody(_ i: Int) -> Bool {
        guard let open = pairs.filter({ tokens[$0.key].text == "{" && $0.key < i && $0.value > i }).map(\.key).max() else { return false }
        var k = open - 1
        while k >= 0, k >= open - 8, ![";", "}", "{"].contains(tokens[k].text) {
            if ["enum", "struct", "union", "NS_ENUM", "NS_OPTIONS", "NS_CLOSED_ENUM", "=", "@interface", "@implementation"].contains(tokens[k].text) {
                return tokens[k].text == "@implementation" && open - k > 2 // `@implementation A {` is the ivar block
            }
            k -= 1
        }
        return true
    }

    /// True when the innermost bracket around token [i] is a `{`. A clause of a `for ( ; ; )` header also
    /// follows a `;`, but it is no statement: wrapped in `if`, or split at an `=` up to the body's `;`, it
    /// never compiled, and its sites overlapped the ones of the loop's condition.
    private func directlyInBlock(_ i: Int) -> Bool {
        var depth = 0
        var k = i - 1
        while k >= 0 {
            if tokens[k].kind == .punct {
                switch tokens[k].text {
                case ")", "]", "}": depth += 1
                case "(", "[", "{":
                    if depth == 0 { return tokens[k].text == "{" }
                    depth -= 1
                default: break
                }
            }
            k -= 1
        }
        return false
    }

    /// `[receiver message];` or `function(args);` alone in a block: removed behind a switch.
    private func removableCall(_ i: Int) -> (start: Int, end: Int, text: String)? {
        guard i > 0, ["{", "}", ";"].contains(tokens[i - 1].text), settings.operators.contains(.voidCalls), directlyInBlock(i) else { return nil }
        let first = tokens[i]
        let callEnd: Int
        let name: String
        if first.text == "[" {
            guard let close = pairs[i], close + 1 < tokens.count, tokens[close + 1].text == ";", i + 2 < close else { return nil }
            if tokens[i + 1].text == "super" { return nil }
            callEnd = close + 1
            name = tokens[i + 2].text
        } else {
            guard first.kind == .identifier, i + 1 < tokens.count, tokens[i + 1].text == "(", let close = pairs[i + 1],
                  close + 1 < tokens.count, tokens[close + 1].text == ";" else { return nil }
            if ["if", "while", "for", "switch", "return", "sizeof", "do", "else"].contains(first.text) { return nil }
            callEnd = close + 1
            name = first.text
        }
        if Self.ignoredCalls.contains(name) || settings.ignoredCalls.contains(name) || contains(i, callEnd, "{") { return nil }
        let statement = text(i, callEnd + 1)
        guard let (siteId, emitted) = allocate(i, callEnd + 1, candidates: [
            .init(op: .voidCalls, original: display(i, callEnd), replacement: "", description: "removed call to \(name)", code: ""),
        ]), let id = emitted.first else { return nil }
        return (first.start, tokens[callEnd].end, "if (!__mutate_on_\(settings.suffix)(\(siteId), \(id))) { \(statement) }")
    }

    private enum ReturnKind { case bool, number, object }

    /// The declared return type of the method or function around [index]; nil inside a block literal.
    private func returnKind(at index: Int) -> ReturnKind? {
        var body: Int?
        for (open, close) in pairs where tokens[open].text == "{" && open < index && close > index {
            if body == nil || open > body! { body = open }
        }
        guard var open = body else { return nil }
        // Walk out to the outermost body unless a block literal comes first.
        while true {
            if isBlockLiteral(open) { return nil }
            guard let outer = pairs.filter({ tokens[$0.key].text == "{" && $0.key < open && $0.value > open }).map(\.key).max() else { break }
            open = outer
        }
        return Self.kind(of: declaredType(beforeBody: open))
    }

    /// A block literal (`^{`, `^(…) {`, `^T(…) {`) or a C++ lambda (`[…] {`, `[…](…) {`): its returns are its own.
    private func isBlockLiteral(_ open: Int) -> Bool {
        var k = open - 1
        if k >= 0, tokens[k].text == "]" { return true }
        if k >= 0, tokens[k].text == ")", let paren = pairs.first(where: { $0.value == k })?.key, paren > 0, tokens[paren - 1].text == "]" { return true }
        if k >= 0, tokens[k].text == ")", let paren = pairs.first(where: { $0.value == k })?.key { k = paren - 1 }
        if k >= 0, tokens[k].kind == .identifier, k > 0, tokens[k - 1].text == "^" { return true }
        return k >= 0 && tokens[k].text == "^"
    }

    /// `- (BOOL)name:…` → `BOOL`; `static NSInteger total(…)` → `NSInteger`.
    private func declaredType(beforeBody open: Int) -> String {
        var start = open - 1
        while start > 0, ![";", "}", "{"].contains(tokens[start - 1].text), !tokens[start - 1].text.hasPrefix("@") { start -= 1 }
        if let method = (start..<open).first(where: { ["-", "+"].contains(tokens[$0].text) && $0 + 1 < open && tokens[$0 + 1].text == "(" }),
           let close = pairs[method + 1] {
            return text(method + 2, close)
        }
        guard let paren = (start..<open).first(where: { tokens[$0].text == "(" }), paren > start else { return "" }
        return (start..<(paren - 1)).map { tokens[$0].text }.filter { !["static", "inline", "extern", "const", "__attribute__"].contains($0) }.joined(separator: " ")
    }

    private static func kind(of type: String) -> ReturnKind? {
        let t = type.trimmingCharacters(in: .whitespaces)
        if ["BOOL", "bool", "Boolean"].contains(t) { return .bool }
        let numbers: Set<String> = ["NSInteger", "NSUInteger", "int", "long", "short", "unsigned", "CGFloat", "double", "float", "size_t",
                                    "NSTimeInterval", "int64_t", "uint64_t", "int32_t", "uint32_t", "long long", "unsigned int", "unsigned long"]
        if numbers.contains(t) { return .number }
        if t.hasSuffix("*") || t == "id" || t == "instancetype" || t.hasPrefix("id<") || t.hasPrefix("id <") {
            return t.hasPrefix("char") || t.hasPrefix("const char") || t.hasPrefix("void") ? nil : .object
        }
        return nil
    }

    // MARK: - Sites

    private func site(_ lo: Int, _ hi: Int, original: String, candidates: [SchemataRewriter.Candidate]) -> String {
        guard let (siteId, emitted) = allocate(lo, hi, candidates: candidates) else { return original }
        let enabled = candidates.filter { settings.operators.contains($0.op) }
        let codes = Dictionary(uniqueKeysWithValues: zip(mutants.suffix(enabled.count).map(\.id), enabled.map(\.code)))
        var text = ""
        for (index, id) in emitted.enumerated() {
            let condition = index == 0 ? "__mutate_on_\(settings.suffix)(\(siteId), \(id))" : "__mutate_is_\(settings.suffix)(\(id))"
            text += "\(condition) ? (\(codes[id]!)) : "
        }
        return "(\(text)(\(original)))"
    }

    private func allocate(_ lo: Int, _ hi: Int, candidates: [SchemataRewriter.Candidate]) -> (Int, [Int])? {
        let enabled = candidates.filter { settings.operators.contains($0.op) }
        guard !enabled.isEmpty else { return nil }
        let (line, column) = position(tokens[lo].start)
        let (endLine, endColumn) = position(tokens[hi - 1].end)
        if let lines = settings.lines, !lines.contains(line) { return nil }
        let siteId = ids.nextSite
        ids.nextSite += 1
        var emitted: [Int] = []
        for candidate in enabled {
            let id = ids.nextMutant
            ids.nextMutant += 1
            let reason = directives.reason(for: candidate.op, line: line)
            mutants.append(Mutant(id: id, site: siteId, file: path, line: line, column: column, endLine: endLine, endColumn: endColumn,
                                  mutationOperator: candidate.op, original: candidate.original, replacement: candidate.replacement,
                                  description: candidate.description, scope: "", isStatic: false, ignoredReason: reason))
            if reason == nil && !settings.excluded.contains(id) { emitted.append(id) }
        }
        if !emitted.isEmpty { emittedAny = true }
        return emitted.isEmpty ? nil : (siteId, emitted)
    }

    // MARK: - Helpers

    private func next(_ i: Int, _ text: String) -> Int? { i + 1 < tokens.count && tokens[i + 1].text == text ? i + 1 : nil }

    /// Indexes in [lo, hi) not nested in brackets of the range.
    private func topLevel(_ lo: Int, _ hi: Int) -> [Int] {
        var result: [Int] = []
        var k = lo
        while k < hi {
            result.append(k)
            if let close = pairs[k], close < hi { k = close + 1 } else { k += 1 }
        }
        return result
    }

    /// The `;` ending the statement that starts at [lo], skipping brackets.
    private func statementEnd(_ lo: Int) -> Int? {
        var k = lo
        while k < tokens.count {
            if tokens[k].text == ";" { return k }
            if tokens[k].text == "}" { return nil }
            k = pairs[k].map { $0 + 1 } ?? k + 1
        }
        return nil
    }

    private func contains(_ lo: Int, _ hi: Int, _ text: String) -> Bool { (lo..<hi).contains { tokens[$0].text == text } }
    private func text(_ lo: Int, _ hi: Int) -> String { String(decoding: bytes[tokens[lo].start..<tokens[hi - 1].end], as: UTF8.self) }
    private func gap(_ a: Int, _ b: Int) -> String { a < b && b < tokens.count ? String(decoding: bytes[tokens[a].end..<tokens[b].start], as: UTF8.self) : "" }

    private func display(_ lo: Int, _ hi: Int) -> String {
        let t = text(lo, hi).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.count > 80 ? String(t.prefix(77)) + "…" : t
    }

    private func position(_ offset: Int) -> (Int, Int) {
        var low = 0, high = lineStarts.count - 1
        while low < high { let mid = (low + high + 1) / 2; if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 } }
        return (low + 1, offset - lineStarts[low] + 1)
    }
}
