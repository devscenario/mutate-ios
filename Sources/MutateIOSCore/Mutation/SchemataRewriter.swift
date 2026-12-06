import Foundation
import SwiftParser
import SwiftSyntax

/// Ids shared by every file of a run, so a mutant keeps its id while the build loop drops others.
final class IdAllocator {
    var nextMutant = 1
    var nextSite = 0
}

/// Rewrites one (operator-folded) source file into its schemata form: every mutation site becomes a
/// ternary chain that records its probe and picks the variant of the active mutant,
///
///     (__mutate_on_F(site, 17) ? (a <= b) : __mutate_is_F(18) ? (a >= b) : (a < b))
///
/// and every removable call statement becomes `if !__mutate_on_F(site, 19) { call() }` (`F` is unique per file). Only one branch
/// ever runs, so operands are evaluated once whichever mutant is active.
final class SchemataRewriter: SyntaxRewriter {
    struct Settings {
        var operators: Set<MutationOperator>
        var ignoredCalls: Set<String>
        /// Mutants whose variant does not compile; their ids stay allocated but nothing is emitted.
        var excluded: Set<Int>
        /// When set, only mutants on these lines are kept (`--since`).
        var lines: Set<Int>?
        /// Rewritten operands larger than this are not duplicated again (exponential growth guard).
        var maxOperandLength = 6000
        /// Unique per file: the helpers' name suffix.
        var suffix = "0"
    }

    private let file: String
    private let converter: SourceLocationConverter
    private let directives: SourceDirectives
    private let settings: Settings
    private let ids: IdAllocator
    private let textConcat: TextConcat
    private(set) var mutants: [Mutant] = []

    private var returnKinds: [ReturnKind?] = []
    private var staticDepth = 0
    private var builderDepth = 0
    private var scopes: [String] = []

    init(file: String, tree: Syntax, directives: SourceDirectives, settings: Settings, ids: IdAllocator) {
        self.file = file
        self.converter = SourceLocationConverter(fileName: file, tree: tree)
        self.directives = directives
        self.settings = settings
        self.ids = ids
        self.textConcat = TextConcat(tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    var emitted: [Mutant] { mutants.filter { $0.ignoredReason == nil && !settings.excluded.contains($0.id) } }

    // MARK: - Context

    override func visit(_ node: FunctionDeclSyntax) -> DeclSyntax {
        if isSkippedDecl(node.attributes) { return DeclSyntax(node) }
        let builder = hasBuilderAttribute(node.attributes)
        return withContext(scope: node.name.text, returnKind: ReturnKind(node.signature.returnClause?.type), builder: builder) {
            super.visit(node)
        }
    }

    override func visit(_ node: InitializerDeclSyntax) -> DeclSyntax {
        withContext(scope: "init", returnKind: nil, builder: false) { super.visit(node) }
    }

    override func visit(_ node: ClosureExprSyntax) -> ExprSyntax {
        withContext(scope: nil, returnKind: nil, builder: isBuilderClosure(node)) { super.visit(node) }
    }

    override func visit(_ node: StructDeclSyntax) -> DeclSyntax {
        if isSkippedDecl(node.attributes) || inherits(node.inheritanceClause, "PreviewProvider") { return DeclSyntax(node) }
        return withContext(scope: node.name.text, returnKind: nil, builder: false) { super.visit(node) }
    }

    override func visit(_ node: ClassDeclSyntax) -> DeclSyntax {
        if isSkippedDecl(node.attributes) { return DeclSyntax(node) }
        return withContext(scope: node.name.text, returnKind: nil, builder: false) { super.visit(node) }
    }

    override func visit(_ node: EnumDeclSyntax) -> DeclSyntax {
        withContext(scope: node.name.text, returnKind: nil, builder: false) { super.visit(node) }
    }

    override func visit(_ node: ExtensionDeclSyntax) -> DeclSyntax {
        withContext(scope: node.extendedType.trimmedDescription, returnKind: nil, builder: false) { super.visit(node) }
    }

    override func visit(_ node: VariableDeclSyntax) -> DeclSyntax {
        if isSkippedDecl(node.attributes) { return DeclSyntax(node) }
        let isStaticStorage = node.modifiers.contains { ["static", "class"].contains($0.name.text) }
            || node.parent?.parent?.is(SourceFileSyntax.self) == true
            || node.parent?.parent?.parent?.is(SourceFileSyntax.self) == true
        let bindings = PatternBindingListSyntax(node.bindings.map { binding in
            let name = binding.pattern.trimmedDescription
            let type = binding.typeAnnotation?.type
            let builder = hasBuilderAttribute(node.attributes) || (name == "body" && (type?.trimmedDescription.contains("View") ?? false))
            return withContext(scope: name, returnKind: ReturnKind(type), builder: builder) {
                if isStaticStorage, binding.initializer != nil {
                    staticDepth += 1
                    defer { staticDepth -= 1 }
                    return visit(binding)
                }
                return visit(binding)
            }
        })
        return DeclSyntax(node.with(\.bindings, bindings))
    }

    // Places where an expression must stay a literal or is not code that runs.
    override func visit(_ node: InitializerClauseSyntax) -> InitializerClauseSyntax {
        // A default argument may only reference declarations as visible as its function.
        if node.parent?.is(FunctionParameterSyntax.self) == true || node.parent?.is(EnumCaseParameterSyntax.self) == true { return node }
        return super.visit(node)
    }
    override func visit(_ node: AttributeSyntax) -> AttributeSyntax { node }
    override func visit(_ node: EnumCaseDeclSyntax) -> DeclSyntax { DeclSyntax(node) }
    override func visit(_ node: MacroExpansionExprSyntax) -> ExprSyntax { ExprSyntax(node) }
    override func visit(_ node: MacroExpansionDeclSyntax) -> DeclSyntax { DeclSyntax(node) }
    override func visit(_ node: SwitchCaseLabelSyntax) -> SwitchCaseLabelSyntax { node }

    override func visit(_ node: FunctionCallExprSyntax) -> ExprSyntax {
        let (base, name) = calleeName(node.calledExpression)
        if Noise.isIgnoredCall(base: base, name: name, extra: settings.ignoredCalls) { return ExprSyntax(node) }
        return super.visit(node)
    }

    // MARK: - Expression sites

    override func visit(_ node: InfixOperatorExprSyntax) -> ExprSyntax {
        let rewritten = super.visit(node)
        guard let op = node.operator.as(BinaryOperatorExprSyntax.self)?.operator.text,
              let infix = rewritten.as(InfixOperatorExprSyntax.self) else { return rewritten }
        let lhs = infix.leftOperand.trimmedDescription
        let rhs = infix.rightOperand.trimmedDescription
        var variants: [(MutationOperator, String)] = []
        switch op {
        case "==": variants = [(.negateConditionals, "!=")]
        case "!=": variants = [(.negateConditionals, "==")]
        case "===": variants = [(.negateConditionals, "!==")]
        case "!==": variants = [(.negateConditionals, "===")]
        case "<": variants = [(.conditionalsBoundary, "<="), (.negateConditionals, ">=")]
        case "<=": variants = [(.conditionalsBoundary, "<"), (.negateConditionals, ">")]
        case ">": variants = [(.conditionalsBoundary, ">="), (.negateConditionals, "<=")]
        case ">=": variants = [(.conditionalsBoundary, ">"), (.negateConditionals, "<")]
        case "&&": variants = [(.logicalOperators, "||")]
        case "||": variants = [(.logicalOperators, "&&")]
        case "+", "+=":
            if isTextOrCollection(node.leftOperand) || isTextOrCollection(node.rightOperand) || textConcat.joinsText(node) { return rewritten }
            variants = [(.math, op == "+" ? "-" : "-=")]
        case "-": variants = [(.math, "+")]
        case "-=": variants = [(.math, "+=")]
        case "*": variants = [(.math, "/")]
        case "*=": variants = [(.math, "/=")]
        case "/": variants = [(.math, "*")]
        case "/=": variants = [(.math, "*=")]
        case "%": variants = [(.math, "*")]
        default: return rewritten
        }
        let shownLeft = display(node.leftOperand), shownRight = display(node.rightOperand)
        let candidates = variants.map { (oper, newOp) in
            Candidate(op: oper, original: "\(shownLeft) \(op) \(shownRight)", replacement: "\(shownLeft) \(newOp) \(shownRight)",
                      description: "changed \(op) to \(newOp)", code: "\(lhs) \(newOp) \(rhs)")
        }
        let original = "\(lhs) \(op) \(rhs)"
        if original.count > settings.maxOperandLength { return rewritten }
        return site(node: Syntax(node), rewritten: rewritten, original: original, candidates: candidates)
    }

    override func visit(_ node: PrefixOperatorExprSyntax) -> ExprSyntax {
        let rewritten = super.visit(node)
        guard node.operator.text == "!", let prefix = rewritten.as(PrefixOperatorExprSyntax.self) else { return rewritten }
        let inner = prefix.expression.trimmedDescription
        let candidate = Candidate(op: .removeNegation, original: "!\(display(node.expression))", replacement: display(node.expression),
                                  description: "removed negation", code: inner)
        return site(node: Syntax(node), rewritten: rewritten, original: "!\(inner)", candidates: [candidate])
    }

    override func visit(_ node: BooleanLiteralExprSyntax) -> ExprSyntax {
        // `return true` in a `-> Bool` function is flipped by the return-value operator already. Anywhere else
        // (a closure, an optional or unknown return type, that operator switched off) the literal is the only site.
        if node.parent?.is(ReturnStmtSyntax.self) == true, (returnKinds.last ?? nil) == .bool, settings.operators.contains(.returnValues) {
            return ExprSyntax(node)
        }
        let value = node.literal.text
        let flipped = value == "true" ? "false" : "true"
        let candidate = Candidate(op: .booleanLiterals, original: value, replacement: flipped, description: "changed \(value) to \(flipped)", code: flipped)
        return site(node: Syntax(node), rewritten: ExprSyntax(node), original: value, candidates: [candidate])
    }

    override func visit(_ node: ReturnStmtSyntax) -> StmtSyntax {
        let rewritten = super.visit(node)
        guard let kind = returnKinds.last ?? nil, let expr = node.expression,
              let ret = rewritten.as(ReturnStmtSyntax.self), let newExpr = ret.expression else { return rewritten }
        let text = expr.trimmedDescription
        guard let replacement = kind.replacement(for: text, expression: expr) else { return rewritten }
        let candidate = Candidate(op: .returnValues, original: "return \(display(expr))", replacement: "return \(replacement)",
                                  description: "replaced return value with \(replacement)", code: replacement)
        let siteExpr = site(node: Syntax(expr), rewritten: newExpr, original: newExpr.trimmedDescription, candidates: [candidate])
        return StmtSyntax(ret.with(\.expression, siteExpr))
    }

    // MARK: - Statement sites

    override func visit(_ node: CodeBlockItemListSyntax) -> CodeBlockItemListSyntax {
        let rewritten = super.visit(node)
        // A lone statement may be an implicit return; removing it would change the type of the body.
        guard node.count > 1, builderDepth == 0, settings.operators.contains(.voidCalls) else { return rewritten }
        var items = Array(rewritten)
        for (index, original) in node.enumerated() {
            guard case .expr(let expr) = original.item, let call = callOf(expr) else { continue }
            let (base, name) = calleeName(call.calledExpression)
            if name == "init" || base == "super" || base == "self" && name == "init" || Noise.isIgnoredCall(base: base, name: name, extra: settings.ignoredCalls) { continue }
            if name.first?.isUppercase == true { continue } // constructing a value for nothing is not a side effect worth asking about
            guard let newItem = items[index].item.as(ExprSyntax.self) else { continue }
            let text = display(expr)
            let candidate = Candidate(op: .voidCalls, original: text, replacement: "", description: "removed call to \(name)", code: "")
            guard let (siteId, emitted) = allocate(node: Syntax(expr), candidates: [candidate]), let id = emitted.first else { continue }
            let code = "if !__mutate_on_\(settings.suffix)(\(siteId), \(id)) { \(newItem.trimmedDescription) }"
            var parser = Parser(code)
            let stmt = ExprSyntax.parse(from: &parser)
            items[index] = items[index].with(\.item, .expr(stmt.with(\.leadingTrivia, newItem.leadingTrivia).with(\.trailingTrivia, newItem.trailingTrivia)))
        }
        return CodeBlockItemListSyntax(items)
    }

    // MARK: - Site emission

    struct Candidate {
        var op: MutationOperator
        var original: String
        var replacement: String
        var description: String
        var code: String
    }

    /// Allocates ids for [candidates] at [node]; returns the site and the ids to compile in, or nil when none.
    private func allocate(node: Syntax, candidates: [Candidate]) -> (Int, [Int])? {
        guard !isInIfConfigCondition(node) else { return nil }
        let start = node.startLocation(converter: converter, afterLeadingTrivia: true)
        let end = node.endLocation(converter: converter, afterTrailingTrivia: false)
        let enabled = candidates.filter { settings.operators.contains($0.op) }
        guard !enabled.isEmpty else { return nil }
        if let lines = settings.lines, !lines.contains(start.line) { return nil }
        let siteId = ids.nextSite
        ids.nextSite += 1
        var emitted: [Int] = []
        for candidate in enabled {
            let id = ids.nextMutant
            ids.nextMutant += 1
            let reason = directives.reason(for: candidate.op, line: start.line)
            mutants.append(Mutant(
                id: id, site: siteId, file: file, line: start.line, column: start.column, endLine: end.line, endColumn: end.column,
                mutationOperator: candidate.op, original: candidate.original, replacement: candidate.replacement,
                description: candidate.description, scope: scopes.joined(separator: "."), isStatic: staticDepth > 0, ignoredReason: reason
            ))
            if reason == nil && !settings.excluded.contains(id) { emitted.append(id) }
        }
        return emitted.isEmpty ? nil : (siteId, emitted)
    }

    private func site(node: Syntax, rewritten: ExprSyntax, original: String, candidates: [Candidate]) -> ExprSyntax {
        guard let (siteId, ids) = allocate(node: node, candidates: candidates) else { return rewritten }
        let enabled = candidates.filter { settings.operators.contains($0.op) }
        let codes = Dictionary(uniqueKeysWithValues: zip(mutants.suffix(enabled.count).map(\.id), enabled.map(\.code)))
        var text = ""
        for (index, id) in ids.enumerated() {
            let condition = index == 0 ? "__mutate_on_\(settings.suffix)(\(siteId), \(id))" : "__mutate_is_\(settings.suffix)(\(id))"
            text += "\(condition) ? (\(codes[id]!)) : "
        }
        text = "(\(text)(\(original)))"
        var parser = Parser(text)
        let expr = ExprSyntax.parse(from: &parser)
        return expr.with(\.leadingTrivia, rewritten.leadingTrivia).with(\.trailingTrivia, rewritten.trailingTrivia)
    }

    // MARK: - Helpers

    private func withContext<T>(scope: String?, returnKind: ReturnKind?, builder: Bool, _ body: () -> T) -> T {
        if let scope { scopes.append(scope) }
        returnKinds.append(returnKind)
        if builder { builderDepth += 1 }
        defer {
            if scope != nil { scopes.removeLast() }
            returnKinds.removeLast()
            if builder { builderDepth -= 1 }
        }
        return body()
    }

    private func isSkippedDecl(_ attributes: AttributeListSyntax) -> Bool {
        // Previews are not behaviour.
        attributes.contains { $0.trimmedDescription.hasPrefix("@Preview") }
    }

    private func hasBuilderAttribute(_ attributes: AttributeListSyntax) -> Bool {
        attributes.contains { attr in
            guard let name = attr.as(AttributeSyntax.self)?.attributeName.trimmedDescription else { return false }
            return name.hasSuffix("Builder")
        }
    }

    private func inherits(_ clause: InheritanceClauseSyntax?, _ name: String) -> Bool {
        clause?.inheritedTypes.contains { $0.type.trimmedDescription == name } ?? false
    }

    /// A closure SwiftUI treats as a view builder: content of a container or of a view modifier.
    private func isBuilderClosure(_ node: ClosureExprSyntax) -> Bool {
        var parent = node.parent
        if parent?.is(LabeledExprSyntax.self) == true { parent = parent?.parent?.parent }
        if parent?.is(MultipleTrailingClosureElementSyntax.self) == true {
            let label = parent?.as(MultipleTrailingClosureElementSyntax.self)?.label.text
            if label == "label" || label == "content" { return true }
            parent = parent?.parent?.parent
        }
        guard let call = parent?.as(FunctionCallExprSyntax.self) else { return false }
        let (base, name) = calleeName(call.calledExpression)
        if base == nil, Noise.viewBuilderCallees.contains(name) { return true }
        return base != nil && Noise.viewBuilderModifiers.contains(name) || base == "" && Noise.viewBuilderModifiers.contains(name)
    }

    private func isInIfConfigCondition(_ node: Syntax) -> Bool {
        var current = node
        while let parent = current.parent {
            if let clause = parent.as(IfConfigClauseSyntax.self) { return clause.condition?.id == current.id }
            current = parent
        }
        return false
    }

    private func callOf(_ expr: ExprSyntax) -> FunctionCallExprSyntax? {
        if let call = expr.as(FunctionCallExprSyntax.self) { return call }
        if let t = expr.as(TryExprSyntax.self) { return callOf(t.expression) }
        if let a = expr.as(AwaitExprSyntax.self) { return callOf(a.expression) }
        return nil
    }

    /// `(base, name)` of a callee: `foo` → (nil, foo); `a.b.foo` → ("a.b", foo); `.foo` → ("", foo).
    private func calleeName(_ expr: ExprSyntax) -> (String?, String) {
        if let ref = expr.as(DeclReferenceExprSyntax.self) { return (nil, ref.baseName.text) }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            return (member.base?.trimmedDescription ?? "", member.declName.baseName.text)
        }
        if let special = expr.as(SuperExprSyntax.self) { return ("super", special.trimmedDescription) }
        return (nil, expr.trimmedDescription)
    }

    private func isTextOrCollection(_ expr: ExprSyntax) -> Bool {
        expr.is(StringLiteralExprSyntax.self) || expr.is(ArrayExprSyntax.self) || expr.is(DictionaryExprSyntax.self)
    }

    /// Operand text for the reports: one line, shortened.
    private func display(_ node: some SyntaxProtocol) -> String {
        let text = node.trimmedDescription.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return text.count > 80 ? String(text.prefix(77)) + "…" : text
    }
}

/// What a `return` can be replaced with, from the declared return type.
enum ReturnKind {
    case bool, number, string, array, dictionary, optional

    init?(_ type: TypeSyntax?) {
        guard let type else { return nil }
        let text = type.trimmedDescription
        if type.is(OptionalTypeSyntax.self) || type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) || text.hasPrefix("Optional<") { self = .optional; return }
        if let array = type.as(ArrayTypeSyntax.self), !array.element.trimmedDescription.isEmpty { self = .array; return }
        if type.is(DictionaryTypeSyntax.self) { self = .dictionary; return }
        switch text {
        case "Bool": self = .bool
        case "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
             "Double", "Float", "CGFloat", "Decimal", "TimeInterval": self = .number
        case "String": self = .string
        default: return nil
        }
    }

    /// The replacement for `return text`, or nil when it would be the same value or duplicate another operator.
    func replacement(for text: String, expression: ExprSyntax) -> String? {
        switch self {
        case .bool:
            if text == "true" { return "false" }
            if text == "false" { return "true" }
            // A comparison or logical expression is already covered by the conditional operators.
            if expression.is(InfixOperatorExprSyntax.self) || expression.is(PrefixOperatorExprSyntax.self) { return nil }
            return "!(\(text))"
        case .number: return text == "0" || text == "0.0" ? "1" : "0"
        case .string: return text == "\"\"" ? nil : "\"\""
        case .array: return text == "[]" ? nil : "[]"
        case .dictionary: return text == "[:]" ? nil : "[:]"
        case .optional: return text == "nil" ? nil : "nil"
        }
    }
}
