import Foundation

/// `// mutate: disable` comments of one source file, the same syntax as mutate-jvm:
///
/// ```
/// // mutate: disable                       every mutant from here to `// mutate: restore` or the end of the file
/// // mutate: disable MATH, VOID_CALLS      only these operators
/// // mutate: disable next-line: reason     the next line
/// total = a + b  // mutate: disable: reason   this line
/// // mutate: restore
/// ```
public struct SourceDirectives: Sendable {
    struct Rule: Sendable {
        var lines: ClosedRange<Int>
        var operators: Set<String>
        var reason: String?
    }

    var rules: [Rule] = []
    static let reasonPrefix = "disabled in source"

    public init(source: String) {
        let lines = source.components(separatedBy: "\n")
        // Blocks may overlap (`disable MATH` … `disable VOID_CALLS` … `restore`): each stays open until `restore`.
        var open: [(start: Int, ops: Set<String>, reason: String?)] = []
        for (index, text) in lines.enumerated() {
            let line = index + 1
            guard let marker = text.range(of: #"//\s*mutate:\s*"#, options: .regularExpression) else { continue }
            let directive = String(text[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
            let head = directive.split(separator: ":", maxSplits: 1).first.map(String.init) ?? directive
            let reason = directive.contains(":")
                ? directive.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
                : nil
            var words = head.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init)
            guard let verb = words.first?.lowercased() else { continue }
            words.removeFirst()
            switch verb {
            case "disable":
                let nextLine = words.first?.lowercased() == "next-line"
                if nextLine { words.removeFirst() }
                let ops = Set(words.map { $0.uppercased() })
                let codeBefore = !text[..<marker.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty
                if nextLine {
                    rules.append(Rule(lines: (line + 1)...(line + 1), operators: ops, reason: reason))
                } else if codeBefore {
                    rules.append(Rule(lines: line...line, operators: ops, reason: reason))
                } else {
                    open.append((line, ops, reason))
                }
            case "restore":
                for o in open { rules.append(Rule(lines: o.start...line, operators: o.ops, reason: o.reason)) }
                open.removeAll()
            default:
                continue
            }
        }
        for o in open { rules.append(Rule(lines: o.start...max(o.start, lines.count), operators: o.ops, reason: o.reason)) }
    }

    /// The reason shown in the reports, or nil when nothing disables [op] on [line].
    public func reason(for op: MutationOperator, line: Int) -> String? {
        for rule in rules.reversed() where rule.lines.contains(line) && (rule.operators.isEmpty || rule.operators.contains(op.rawValue)) {
            return rule.reason.map { "\(Self.reasonPrefix): \($0)" } ?? Self.reasonPrefix
        }
        return nil
    }

    public var isEmpty: Bool { rules.isEmpty }
}
