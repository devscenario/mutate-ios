import SwiftSyntax

/// Finds `+` / `+=` that join text or collections rather than add numbers. Their `-` variants never
/// compile (String, Text and arrays have no `-`), and in a long chain every variant multiplies the work
/// of the type checker until a build fails with "unable to type-check this expression in reasonable
/// time". Such chains get no mutants.
///
/// Syntax only. An operand counts as text when it is a string literal; a `String(…)`, `Text(…)`,
/// `AttributedString(…)` or `Substring(…)` call (SwiftUI modifiers on `Text(…)` included); an `as String`
/// cast; a call of a String method such as `lowercased()` or `trimmingCharacters(in:)`; a member of a
/// generated strings type (`L10n`, `Localizable`, `Strings`); or a name the file declares with one of
/// those types or initialises with a string literal. Names are not scoped: a name declared as text
/// anywhere in the file counts as text everywhere in it. An operand counts as a collection when it is
/// an array literal, `x ?? []`, an `Array(…)` call or a `map`/`filter`-style call.
struct TextConcat {
    private static let textTypes: Set<String> = ["String", "Substring", "Text", "AttributedString", "NSAttributedString"]
    private static let stringMethods: Set<String> = ["lowercased", "uppercased", "capitalized", "trimmingCharacters",
                                                     "replacingOccurrences", "appending", "appendingFormat", "joined",
                                                     "padding", "localizedCapitalized", "localizedUppercase", "localizedLowercase"]
    private static let collectionMethods: Set<String> = ["map", "compactMap", "flatMap", "filter", "sorted", "reversed", "shuffled"]
    private static let stringsTypes: Set<String> = ["L10n", "Localizable", "Strings"]
    private let textNames: Set<String>

    init(tree: Syntax) {
        final class Collector: SyntaxVisitor {
            var names: Set<String> = []
            override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
                if let name = node.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                   TextConcat.isTextType(node.typeAnnotation?.type) || node.initializer.map({ TextConcat.isTextLiteralOrCall($0.value) }) == true {
                    names.insert(name)
                }
                return .visitChildren
            }
            override func visit(_ node: FunctionParameterSyntax) -> SyntaxVisitorContinueKind {
                if TextConcat.isTextType(node.type) { names.insert((node.secondName ?? node.firstName).text) }
                return .visitChildren
            }
            override func visit(_ node: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
                if TextConcat.isTextType(node.type) { names.insert((node.secondName ?? node.firstName).text) }
                return .visitChildren
            }
        }
        let collector = Collector(viewMode: .sourceAccurate)
        collector.walk(tree)
        textNames = collector.names
    }

    /// Whether the `+` or `+=` expression [node] belongs to a chain with a text operand.
    func joinsText(_ node: InfixOperatorExprSyntax) -> Bool {
        var root = node
        while let parent = Self.unparenthesized(root.parent), let infix = parent.as(InfixOperatorExprSyntax.self), Self.isPlus(infix) {
            root = infix
        }
        return leaves(of: ExprSyntax(root)).contains(where: isText)
    }

    private func leaves(of expr: ExprSyntax) -> [ExprSyntax] {
        var expr = expr
        while let tuple = expr.as(TupleExprSyntax.self), tuple.elements.count == 1, let inner = tuple.elements.first?.expression { expr = inner }
        guard let infix = expr.as(InfixOperatorExprSyntax.self), Self.isPlus(infix) else { return [expr] }
        return leaves(of: infix.leftOperand) + leaves(of: infix.rightOperand)
    }

    private func isText(_ expr: ExprSyntax) -> Bool {
        if Self.isTextLiteralOrCall(expr) || Self.isCollection(expr) || Self.isGeneratedString(expr) { return true }
        if let call = expr.as(FunctionCallExprSyntax.self), let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
            let name = member.declName.baseName.text
            if Self.stringMethods.contains(name) || Self.collectionMethods.contains(name) { return true }
            // SwiftUI modifiers on Text(…) keep it Text.
            var base = member.base
            while let inner = base?.as(FunctionCallExprSyntax.self), let next = inner.calledExpression.as(MemberAccessExprSyntax.self) { base = next.base }
            if let callee = base?.as(FunctionCallExprSyntax.self)?.calledExpression.as(DeclReferenceExprSyntax.self), callee.baseName.text == "Text" { return true }
        }
        if let cast = expr.as(AsExprSyntax.self), Self.isTextType(cast.type) { return true }
        if let name = expr.as(DeclReferenceExprSyntax.self)?.baseName.text { return textNames.contains(name) }
        if let member = expr.as(MemberAccessExprSyntax.self), member.base?.trimmedDescription == "self" {
            return textNames.contains(member.declName.baseName.text)
        }
        return false
    }

    private static func isCollection(_ expr: ExprSyntax) -> Bool {
        if expr.is(ArrayExprSyntax.self) { return true }
        if let infix = expr.as(InfixOperatorExprSyntax.self), infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text == "??",
           infix.rightOperand.is(ArrayExprSyntax.self) { return true }
        return expr.as(FunctionCallExprSyntax.self)?.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Array"
    }

    /// `L10n.title`, `Localizable.greeting(name)`: strings generated from a strings file.
    private static func isGeneratedString(_ expr: ExprSyntax) -> Bool {
        var expr = expr
        if let call = expr.as(FunctionCallExprSyntax.self) { expr = call.calledExpression }
        var base = expr.as(MemberAccessExprSyntax.self)?.base
        while let member = base?.as(MemberAccessExprSyntax.self) { base = member.base }
        return base?.as(DeclReferenceExprSyntax.self).map { stringsTypes.contains($0.baseName.text) } ?? false
    }

    fileprivate static func isTextLiteralOrCall(_ expr: ExprSyntax) -> Bool {
        if expr.is(StringLiteralExprSyntax.self) { return true }
        if let call = expr.as(FunctionCallExprSyntax.self), let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) {
            return textTypes.contains(callee.baseName.text)
        }
        return false
    }

    fileprivate static func isTextType(_ type: TypeSyntax?) -> Bool {
        guard var type else { return false }
        while let wrapped = type.as(OptionalTypeSyntax.self)?.wrappedType ?? type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self)?.wrappedType {
            type = wrapped
        }
        return textTypes.contains(type.trimmedDescription)
    }

    private static func isPlus(_ infix: InfixOperatorExprSyntax) -> Bool {
        let op = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text
        return op == "+" || op == "+="
    }

    /// [node] itself, or the expression a parenthesis around it belongs to.
    private static func unparenthesized(_ node: Syntax?) -> Syntax? {
        var node = node
        while let current = node, current.is(LabeledExprSyntax.self) || current.is(LabeledExprListSyntax.self) ||
                (current.as(TupleExprSyntax.self)?.elements.count == 1) {
            node = current.parent
        }
        return node
    }
}
