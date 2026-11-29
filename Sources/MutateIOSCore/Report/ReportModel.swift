import Foundation

/// Mutants grouped by source file, with the source text.
struct FileReport {
    let path: String
    let source: String?
    let mutants: [MutantResult]
    var score: Score { Score.of(mutants) }
    var isUntested: Bool { !mutants.isEmpty && mutants.allSatisfy(\.isUntestedFile) }
    /// The directory, the iOS stand-in for a package.
    var group: String { (path as NSString).deletingLastPathComponent }
    /// Types and functions the mutants sit in, for the file header.
    var scopes: [String] {
        var seen: [String] = []
        for m in mutants { let top = m.mutant.scope.split(separator: ".").first.map(String.init) ?? ""; if !top.isEmpty && !seen.contains(top) { seen.append(top) } }
        return seen
    }
}

struct GroupReport {
    let name: String
    let files: [FileReport]
    var score: Score { Score.of(files.flatMap(\.mutants)) }
}

struct TestReport {
    let outcome: TestOutcome
    let kills: Int
    let covers: Int
}

/// Everything the reporters render, derived once from a run.
struct ReportModel {
    let run: MutationRun
    let files: [FileReport]
    let groups: [GroupReport]
    let tests: [TestReport]
    let survivors: [MutantResult]
    let untestedFiles: Int
    let untestedMutants: Int
    let suppressedMutants: Int
    let compileErrors: Int

    init(run: MutationRun) {
        self.run = run
        let byFile = Dictionary(grouping: run.results) { $0.mutant.file }
        files = byFile.keys.sorted().map { path in
            FileReport(path: path, source: try? String(contentsOfFile: run.projectRoot + "/" + path, encoding: .utf8),
                       mutants: byFile[path]!.sorted { ($0.mutant.line, $0.mutant.column, $0.mutant.id) < ($1.mutant.line, $1.mutant.column, $1.mutant.id) })
        }
        let grouped = Dictionary(grouping: files.filter { !$0.isUntested }, by: \.group)
        groups = grouped.keys.sorted().map { GroupReport(name: $0, files: grouped[$0]!) }
        var kills: [String: Int] = [:], covers: [String: Int] = [:]
        for r in run.results {
            for t in r.killedBy { kills[t, default: 0] += 1 }
            for t in r.coveredBy { covers[t, default: 0] += 1 }
        }
        tests = run.tests.map { TestReport(outcome: $0, kills: kills[$0.id] ?? 0, covers: covers[$0.id] ?? 0) }
        survivors = files.flatMap { $0.mutants.filter { $0.status == .survived || $0.status == .noCoverage } }
        let untested = run.results.filter(\.isUntestedFile)
        untestedFiles = Set(untested.map(\.mutant.file)).count
        untestedMutants = untested.count
        suppressedMutants = run.results.filter(\.isSuppressed).count
        compileErrors = run.results.filter(\.isCompileError).count
    }
}

/// What a reader can do about a mutant the tests did not catch: one sentence naming the missing input
/// or assertion, built from the mutant's own text.
enum Hints {
    static let noCoverage = "No test executes this line. Add a test that reaches it, then assert what it does."

    static func of(_ result: MutantResult) -> String? {
        switch result.status {
        case .survived: return survivor(result.mutant)
        case .noCoverage: return noCoverage
        default: return nil
        }
    }

    private static let disagree: [String: String] = [
        "<|<=": "equals", "<=|<": "equals", ">|>=": "equals", ">=|>": "equals",
    ]

    static func survivor(_ m: Mutant) -> String {
        let original = m.original, replacement = m.replacement
        switch m.mutationOperator {
        case .conditionalsBoundary:
            let parts = comparison(original)
            if let (left, op, right) = parts, let newOp = comparison(replacement)?.1 {
                return "They differ only when `\(left)` \(disagree["\(op)|\(newOp)"] ?? "equals") `\(right)`, and no test has that case: add one and assert which branch it takes."
            }
            return "Add a test at the boundary itself, where both sides of the comparison are equal."
        case .negateConditionals:
            return "Nothing asserts the outcome on either side of `\(original)`: add a case where it holds and one where it does not, and assert the result of each."
        case .math:
            return "No test notices `\(original)` becoming `\(replacement)`: assert the computed value with inputs where the two differ."
        case .logicalOperators:
            let isAnd = original.contains(" && ")
            let sides = original.components(separatedBy: isAnd ? " && " : " || ")
            if sides.count == 2 {
                return "The tests pass with `\(isAnd ? "||" : "&&")` in place of `\(isAnd ? "&&" : "||")`: no test has exactly one of `\(sides[0])` and `\(sides[1])` true and asserts the outcome. Add one."
            }
            return "Add a test where exactly one side of the condition holds and assert the outcome."
        case .booleanLiterals:
            return "No test depends on this `\(original)`: the tests pass with `\(replacement)`. Assert a result that changes with it."
        case .removeNegation:
            return "The tests pass without the `!` in `\(original)`: no test takes the other branch and asserts it."
        case .returnValues:
            return "No test asserts what this returns here: the tests pass with `\(replacement.replacingOccurrences(of: "return ", with: ""))` instead. Assert the returned value and its content."
        case .voidCalls:
            return "Nothing verifies that `\(original)` is called: verify its effect, a state change or an interaction with a collaborator."
        }
    }

    private static func comparison(_ text: String) -> (String, String, String)? {
        for op in ["<=", ">=", "==", "!=", "<", ">"] {
            if let range = text.range(of: " \(op) ") {
                return (String(text[..<range.lowerBound]), op, String(text[range.upperBound...]))
            }
        }
        return nil
    }
}
