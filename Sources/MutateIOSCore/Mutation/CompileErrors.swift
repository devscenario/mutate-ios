import Foundation
import SwiftOperators
import SwiftParser
import SwiftSyntax

/// A schemata build compiles every mutant at once, so one variant that does not type-check (`Money / Int`,
/// `-` on strings) breaks the whole build. The compiler's errors are mapped back to the variants they sit
/// in; those mutants are dropped and the build runs again.
enum CompileErrors {
    struct Diagnostic: Hashable {
        var file: String
        var line: Int
        var column: Int
        var message: String
    }

    static func parse(_ output: String) -> [Diagnostic] {
        var result: [Diagnostic] = []
        let regex = try! NSRegularExpression(pattern: #"^(/[^:\n]+\.(?:swift|mm|m|c)):(\d+):(\d+): error: (.*)$"#, options: .anchorsMatchLines)
        let ns = output as NSString
        for match in regex.matches(in: output, range: NSRange(location: 0, length: ns.length)) {
            let diagnostic = Diagnostic(
                file: ns.substring(with: match.range(at: 1)), line: Int(ns.substring(with: match.range(at: 2))) ?? 0,
                column: Int(ns.substring(with: match.range(at: 3))) ?? 0, message: ns.substring(with: match.range(at: 4))
            )
            if !result.contains(diagnostic) { result.append(diagnostic) }
        }
        return result
    }

    /// The mutants responsible for [diagnostic] in the schemata [text], or nil when it is not in a variant.
    static func mutants(at diagnostic: Diagnostic, in text: String) -> Set<Int>? {
        if Analyzer.isCFamily(diagnostic.file) { return cMutants(at: diagnostic, in: text) }
        let tree = OperatorTable.standardOperators.foldAll(Parser.parse(source: text)) { _ in }
        let converter = SourceLocationConverter(fileName: diagnostic.file, tree: tree)
        let position = converter.position(ofLine: diagnostic.line, column: max(1, diagnostic.column))
        guard let token = tree.token(at: position) else { return nil }
        var current = Syntax(token)
        while let parent = current.parent {
            if let ternary = parent.as(TernaryExprSyntax.self), let id = mutantId(ternary.condition), ternary.thenExpression.id == current.id {
                return [id]
            }
            current = parent
        }
        // Not inside one variant (a whole expression too complex to type-check): the outermost site of the
        // statement goes first; inner sites stay, and a later round drops them only if they fail too.
        current = Syntax(token)
        while let parent = current.parent, !parent.is(CodeBlockItemSyntax.self) && !parent.is(MemberBlockItemSyntax.self) { current = parent }
        let ids = outermostSite(current.parent ?? current)
        return ids.isEmpty ? nil : ids
    }

    /// The ids along the first site chain found in [node]: `c1 ? v1 : c2 ? v2 : original`.
    private static func outermostSite(_ node: Syntax) -> Set<Int> {
        final class Finder: SyntaxVisitor {
            var chain: TernaryExprSyntax?
            override func visit(_ node: TernaryExprSyntax) -> SyntaxVisitorContinueKind {
                if chain == nil, CompileErrors.mutantId(node.condition) != nil { chain = node; return .skipChildren }
                return chain == nil ? .visitChildren : .skipChildren
            }
            override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind { chain == nil ? .visitChildren : .skipChildren }
        }
        let finder = Finder(viewMode: .sourceAccurate)
        finder.walk(node)
        var ids: Set<Int> = []
        var link = finder.chain
        while let ternary = link, let id = mutantId(ternary.condition) {
            ids.insert(id)
            var next = ternary.elseExpression
            while let tuple = next.as(TupleExprSyntax.self), tuple.elements.count == 1, let inner = tuple.elements.first?.expression { next = inner }
            link = next.as(TernaryExprSyntax.self)
        }
        if ids.isEmpty { ids = collectIds(node) }
        return ids
    }

    /// C and Objective-C: the variant whose `( … )` branch holds the error (`#line 1` after the helpers keeps
    /// the compiler's lines those of the rewritten source); else the first site on the error's line.
    static func cMutants(at diagnostic: Diagnostic, in text: String) -> Set<Int>? {
        let body = text.components(separatedBy: "#line 1\n").dropFirst().joined(separator: "#line 1\n")
        let lines = body.components(separatedBy: "\n")
        guard diagnostic.line >= 1, diagnostic.line <= lines.count else { return nil }
        let offset = lines[0..<(diagnostic.line - 1)].reduce(0) { $0 + $1.utf8.count + 1 } + max(0, diagnostic.column - 1)
        let tokens = CTokenizer.tokenize(body)
        let pairs = CTokenizer.matches(tokens)
        var best: (id: Int, size: Int)?
        var firstOnLine: Int?
        for (i, t) in tokens.enumerated() where t.kind == .identifier && (t.text.hasPrefix("__mutate_on_") || t.text.hasPrefix("__mutate_is_")) {
            guard i + 1 < tokens.count, let close = pairs[i + 1], let id = Int(tokens[close - 1].text) else { continue }
            let line = body.utf8.prefix(t.start).filter { $0 == 10 }.count + 1
            if line == diagnostic.line, firstOnLine == nil { firstOnLine = id }
            // `cond ? ( variant ) : …`
            guard close + 2 < tokens.count, tokens[close + 1].text == "?", tokens[close + 2].text == "(", let end = pairs[close + 2] else { continue }
            let range = tokens[close + 2].start...tokens[end].end
            if range.contains(offset), best == nil || range.count < best!.size { best = (id, range.count) }
        }
        if let best { return [best.id] }
        return firstOnLine.map { [$0] }
    }

    private static func mutantId(_ condition: ExprSyntax) -> Int? {
        var expr = condition
        if let prefix = expr.as(PrefixOperatorExprSyntax.self) { expr = prefix.expression }
        guard let call = expr.as(FunctionCallExprSyntax.self),
              let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text,
              name.hasPrefix("__mutate_on_") || name.hasPrefix("__mutate_is_"),
              let last = call.arguments.last?.expression.as(IntegerLiteralExprSyntax.self) else { return nil }
        return Int(last.literal.text)
    }

    private static func collectIds(_ node: Syntax) -> Set<Int> {
        final class Collector: SyntaxVisitor {
            var ids: Set<Int> = []
            override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
                if let id = CompileErrors.mutantId(ExprSyntax(node)) { ids.insert(id) }
                return .visitChildren
            }
        }
        let collector = Collector(viewMode: .sourceAccurate)
        collector.walk(node)
        return collector.ids
    }
}
