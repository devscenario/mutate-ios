import Foundation

/// Mutation operators. The ids are the `mutatorName` in the Stryker report and what `--operators` and
/// `// mutate: disable OPERATOR` comments name.
public enum MutationOperator: String, CaseIterable, Codable, Sendable {
    /// `==` ↔ `!=`, `<` → `>=`, `<=` → `>`, `>` → `<=`, `>=` → `<`.
    case negateConditionals = "NEGATE_CONDITIONALS"
    /// `<` ↔ `<=`, `>` ↔ `>=`.
    case conditionalsBoundary = "CONDITIONALS_BOUNDARY"
    /// `+` ↔ `-`, `*` ↔ `/`, `%` → `*`, and the compound assignments.
    case math = "MATH"
    /// `&&` ↔ `||`.
    case logicalOperators = "LOGICAL_OPERATORS"
    /// `true` ↔ `false`.
    case booleanLiterals = "BOOLEAN_LITERALS"
    /// `!x` → `x`.
    case removeNegation = "REMOVE_NEGATION"
    /// `return x` → a default of the declared type: `!x`, `0`, `""`, `[]`, `nil`.
    case returnValues = "RETURN_VALUES"
    /// A call statement whose result is unused is removed.
    case voidCalls = "VOID_CALLS"
}

public enum MutantStatus: String, Codable, Sendable, CaseIterable {
    case killed = "KILLED"
    case survived = "SURVIVED"
    case timeout = "TIMEOUT"
    case noCoverage = "NO_COVERAGE"
    case runError = "RUN_ERROR"
    case ignored = "IGNORED"

    /// The status name the Stryker report schema uses.
    public var strykerName: String {
        switch self {
        case .killed: return "Killed"
        case .survived: return "Survived"
        case .timeout: return "Timeout"
        case .noCoverage: return "NoCoverage"
        case .runError: return "RuntimeError"
        case .ignored: return "Ignored"
        }
    }

    var isDetected: Bool { self == .killed || self == .timeout }
}

/// One source change, compiled into the schemata copy behind its id.
public struct Mutant: Codable, Sendable, Hashable {
    public var id: Int
    /// The probe that records which tests reach this mutant's site; several mutants share one site.
    public var site: Int
    /// Path relative to the project root.
    public var file: String
    public var line: Int
    public var column: Int
    public var endLine: Int
    public var endColumn: Int
    public var mutationOperator: MutationOperator
    public var original: String
    public var replacement: String
    public var description: String
    /// The enclosing function, property or type, for the reports.
    public var scope: String
    /// Evaluated once per process (a `static let` or global initializer): needs a fresh process.
    public var isStatic: Bool
    /// Why the mutant is not run (a `// mutate: disable` comment); compiled out.
    public var ignoredReason: String?

    /// Stable across runs while the line does not move: the history key.
    public var key: String { "\(file)|\(line)|\(column)|\(mutationOperator.rawValue)|\(replacement)" }
}

public struct MutantResult: Codable, Sendable {
    public var mutant: Mutant
    public var status: MutantStatus
    public var killedBy: [String] = []
    public var coveredBy: [String] = []
    public var testsRun: Int = 0
    public var durationMs: Int = 0
    public var message: String?
    public var fromHistory = false
    /// Ignored because no test reaches the file at all.
    public var isUntestedFile = false
    /// Ignored because it does not compile (Stryker's CompileError).
    public var isCompileError = false

    var isSuppressed: Bool { mutant.ignoredReason != nil }
}

public enum TestStatus: String, Codable, Sendable {
    case passed = "PASSED", failed = "FAILED", skipped = "SKIPPED"
}

/// A test as the worker names it: `Class/method`.
public struct TestOutcome: Codable, Sendable {
    public var id: String
    public var status: TestStatus
    public var durationMs: Double
    public var message: String?
    public var className: String { TestId.className(id) }
    public var name: String { String(id.split(separator: "/").last ?? Substring(id)) }
}

public struct Score: Sendable {
    public var killed = 0, survived = 0, timeout = 0, noCoverage = 0, runError = 0, ignored = 0, compileError = 0

    public init() {}

    public static func of<S: Sequence>(_ results: S) -> Score where S.Element == MutantResult {
        var s = Score()
        for r in results {
            switch r.status {
            case .killed: s.killed += 1
            case .survived: s.survived += 1
            case .timeout: s.timeout += 1
            case .noCoverage: s.noCoverage += 1
            case .runError: s.runError += 1
            case .ignored: if r.isCompileError { s.compileError += 1 } else { s.ignored += 1 }
            }
        }
        return s
    }

    public var total: Int { killed + survived + timeout + noCoverage + runError + ignored + compileError }
    public var scored: Int { killed + timeout + survived + noCoverage }
    public var percent: Double? { scored == 0 ? nil : Double(killed + timeout) * 100 / Double(scored) }
    public var coveredPercent: Double? {
        let covered = killed + timeout + survived
        return covered == 0 ? nil : Double(killed + timeout) * 100 / Double(covered)
    }
}

public struct Timings: Codable, Sendable {
    public var analysisMs = 0, buildMs = 0, workerStartMs = 0, discoveryMs = 0, baselineMs = 0, mutantsMs = 0, totalMs = 0
}

/// Everything one run produced; the reporters render it.
public struct MutationRun: Sendable {
    public var projectName: String
    public var projectRoot: String
    public var results: [MutantResult]
    public var tests: [TestOutcome]
    public var baselineFailures: [TestOutcome]
    public var timings: Timings
    public var workers: Int
    public var reusedFromHistory: Int
    public var operators: [MutationOperator]
    public var thresholds: (high: Int, low: Int)
    public var scopeLabel: String?
    public var finishedAt: Date
    public var mutatedFiles: Int
    public var baselineOnly: Bool

    public var score: Score { Score.of(results) }
}

/// Test ids: `Class/method` for XCTest, `Module.Suite/name()` (suites may nest) for Swift Testing.
public enum TestId {
    /// Everything before the last `/`.
    public static func className(_ id: String) -> String {
        id.lastIndex(of: "/").map { String(id[..<$0]) } ?? id
    }

    /// The key the history tracks a test's source by: the innermost type name (`Suite`, `CartTests`),
    /// or the module for free `@Test` functions.
    static func historyKey(_ id: String) -> String {
        let cls = className(id)
        let last = cls.split(separator: "/").last.map(String.init) ?? cls
        return last.split(separator: ".").last.map(String.init) ?? last
    }
}
