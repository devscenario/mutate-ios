import XCTest
@testable import MutateIOSCore

final class RewriterTests: XCTestCase {
    private func analyze(_ source: String, operators: Set<MutationOperator> = Set(MutationOperator.allCases)) -> FileAnalysis {
        var options = Analyzer.Options()
        options.operators = operators
        return Analyzer.analyze(path: "F.swift", source: source, options: options, firstMutant: 1, firstSite: 0).0
    }

    private func ops(_ a: FileAnalysis) -> [String] { a.mutants.map { "\($0.mutationOperator.rawValue) \($0.original) → \($0.replacement)" } }

    func testRelationalOperatorsGetBoundaryAndNegation() {
        let a = analyze("func f(_ a: Int) -> Bool { a < 3 }")
        XCTAssertEqual(ops(a), ["CONDITIONALS_BOUNDARY a < 3 → a <= 3", "NEGATE_CONDITIONALS a < 3 → a >= 3"])
        XCTAssertEqual(Set(a.mutants.map(\.site)), [0], "both variants share one probe")
        let f = contentHash("F.swift")
        XCTAssertTrue(a.schemata!.contains("(__mutate_on_\(f)(0, 1) ? (a <= 3) : __mutate_is_\(f)(2) ? (a >= 3) : (a < 3))"))
    }

    func testMathSkipsStringConcatenation() {
        let a = analyze(#"func f(_ s: String, _ n: Int) -> Int { let t = s + "x"; return n * 2 }"#, operators: [.math])
        XCTAssertEqual(ops(a), ["MATH n * 2 → n / 2"])
    }

    func testMathSkipsWholeTextChains() {
        let source = #"""
        struct S {
            var title: String = ""
            func a(_ name: String, _ x: Int) -> String { return x.description + "-" + name + x.description }
            func b(_ x: Int, _ y: Int) -> String { let t = "\(x)"; return t + y.description + y.description }
            func c(_ sep: String, _ d: Date) -> String { f(d) + sep + f(d) }
            func d(_ v: Any) -> String { (v as! String) + g() + g() }
            func e(_ x: Int) -> Text { (Text("a").bold() + Text("\n") + Text("\(x)")) }
            mutating func h(_ x: Int) { title += x.description; title = self.title + x.description }
            func i(_ g: String) -> String { L10n.greeting + g.lowercased() + Localizable.title(3) }
            func j(_ a: [Int]?, _ b: [Int]) -> [Int] { (a ?? []) + b.map { $0 * 2 } + b.filter { $0 > 1 } }
            func k(_ d: (String, Int)) -> Text { Text(d.0).font(.body).bold() + Text(verbatim: "") + Text(verbatim: "") }
            func n(_ a: Int, _ b: Int, _ c: Int) -> Int { a + b + c }
        }
        """#
        XCTAssertEqual(ops(analyze(source, operators: [.math])), ["MATH $0 * 2 → $0 / 2", "MATH a + b → a - b", "MATH a + b + c → a + b - c"],
                       "chains with a literal, an interpolation, a String name, a cast, Text, generated strings, String methods or collections get none; a numeric chain keeps them")
    }

    func testLogicalAndNegationAndLiterals() {
        let a = analyze("func f(_ a: Bool, _ b: Bool) { let x = a && !b; let y = true }", operators: [.logicalOperators, .removeNegation, .booleanLiterals])
        XCTAssertEqual(Set(ops(a)), ["LOGICAL_OPERATORS a && !b → a || !b", "REMOVE_NEGATION !b → b", "BOOLEAN_LITERALS true → false"])
    }

    func testAReturnedLiteralIsFlippedOnceWhateverReturnsIt() {
        let source = """
        func f() -> Bool { return true }
        func g() { run { return true } }
        """
        XCTAssertEqual(ops(analyze(source)), ["RETURN_VALUES return true → return false", "BOOLEAN_LITERALS true → false"],
                       "a closure has no declared type for the return-value operator: the literal is its only site")
        XCTAssertEqual(ops(analyze("func f() -> Bool { return true }", operators: [.booleanLiterals])), ["BOOLEAN_LITERALS true → false"])
    }

    func testReturnValuesFollowTheDeclaredType() {
        let source = """
        func a() -> Int? { return value }
        func b() -> [String] { return names }
        func c() -> Bool { return flag }
        func d() -> Bool { return x > 1 }
        func e() -> String { return "" }
        func f() -> Int { return 0 }
        """
        let a = analyze(source, operators: [.returnValues])
        XCTAssertEqual(ops(a), [
            "RETURN_VALUES return value → return nil", "RETURN_VALUES return names → return []",
            "RETURN_VALUES return flag → return !(flag)", "RETURN_VALUES return 0 → return 1",
        ], "a comparison is left to the conditional operators; an empty string has no other default")
    }

    func testVoidCallsSkipImplicitReturnsLoggingAndInitializers() {
        let source = """
        func f() { save(); print("x"); log.debug("y"); Thing(); assert(ok) }
        func g() -> Int { compute() }
        func h() { _ = 1; items.append(2) }
        """
        let a = analyze(source, operators: [.voidCalls])
        XCTAssertEqual(ops(a), ["VOID_CALLS save() → ", "VOID_CALLS items.append(2) → "])
        XCTAssertTrue(a.schemata!.contains("if !__mutate_on_\(contentHash("F.swift"))(0, 1) { save() }"))
    }

    func testNoMutantsInsideIgnoredCallArguments() {
        let a = analyze(#"func f(_ a: Int) { print(a + 1); precondition(a > 0) }"#)
        XCTAssertTrue(a.mutants.isEmpty)
    }

    func testStaticInitializersAreMarked() {
        let source = """
        enum E { static let limit = base * 2; var x: Int { base * 3 } }
        let global = 1 + 2
        """
        let a = analyze(source, operators: [.math])
        XCTAssertEqual(a.mutants.map(\.isStatic), [true, false, true])
    }

    func testSwiftUIBodyHasNoStatementMutantsAndPreviewsNone() {
        let source = """
        import SwiftUI
        struct V: View {
            var count: Int
            var body: some View {
                VStack {
                    Text("a")
                    if count > 1 { Text("b") }
                }
            }
        }
        #Preview { V(count: 1 + 1) }
        struct V_Previews: PreviewProvider { static var previews: some View { V(count: 2 * 2) } }
        """
        let a = analyze(source)
        XCTAssertEqual(ops(a), ["CONDITIONALS_BOUNDARY count > 1 → count >= 1", "NEGATE_CONDITIONALS count > 1 → count <= 1"])
    }

    func testIfConfigConditionsAndDefaultArgumentsAreLeftAlone() {
        let source = """
        #if DEBUG && os(iOS)
        func f(limit: Int = 2 * 3) -> Int { limit + 1 }
        #endif
        """
        let a = analyze(source, operators: [.math, .logicalOperators])
        XCTAssertEqual(ops(a), ["MATH limit + 1 → limit - 1"])
    }

    func testDisableCommentsKeepTheMutantAsIgnored() {
        let source = """
        func f(_ a: Int) -> Int {
            let b = a + 1 // mutate: disable: tuned
            return a * b
        }
        """
        let a = analyze(source, operators: [.math])
        XCTAssertEqual(a.mutants.map(\.ignoredReason), ["disabled in source: tuned", nil])
        XCTAssertFalse(a.schemata!.contains("a - 1"), "an ignored mutant is not compiled in")
    }

    func testIdsStayStableWhenAMutantIsExcluded() {
        let source = "func f(_ a: Int, _ b: Int) -> Int { a * b + 1 }"
        let first = analyze(source, operators: [.math])
        let again = Analyzer.analyze(path: "F.swift", source: source, options: { var o = Analyzer.Options(); o.operators = [.math]; return o }(),
                                     excluded: [first.mutants[0].id], firstMutant: 1, firstSite: 0).0
        XCTAssertEqual(first.mutants.map(\.id), again.mutants.map(\.id))
        XCTAssertEqual(first.mutants[0].replacement, "a / b")
        XCTAssertFalse(again.schemata!.contains("a / b"), "the excluded variant is not compiled in")
        XCTAssertTrue(again.schemata!.contains("a * b - 1"), "the other one still is")
    }

    func testChangedLinesLimitTheMutants() {
        let source = "func f(_ a: Int) -> Int {\n  let b = a + 1\n  return b * 2\n}"
        var options = Analyzer.Options()
        options.operators = [.math]
        let a = Analyzer.analyze(path: "F.swift", source: source, options: options, lines: [3], firstMutant: 1, firstSite: 0).0
        XCTAssertEqual(ops(a), ["MATH b * 2 → b / 2"])
    }

    /// The worker appended to a test file type-checks in Swift 6 language mode, next to XCTest and Swift Testing.
    func testWorkerTypeChecksInSwift6Mode() throws {
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let test = "import XCTest\nfinal class ATests: XCTestCase { func testA() { XCTAssertTrue(true) } }\n"
        try (test + SupportCode.worker(index: 0)).write(toFile: dir + "/ATests.swift", atomically: true, encoding: .utf8)
        let platform = try Shell.run(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try Shell.run(["xcrun", "--sdk", "macosx", "swiftc", "-typecheck", "-swift-version", "6",
                                    "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", dir + "/ATests.swift"])
        XCTAssertTrue(result.succeeded, result.output)
    }

    /// The generated file, support code included, type-checks with the real compiler.
    func testSchemataTypeChecks() throws {
        let source = """
        struct Account {
            var balance: Int
            static let fee = 2 * 3
            mutating func withdraw(_ amount: Int) -> Bool {
                guard amount > 0 && amount <= balance else { return false }
                balance -= amount + Account.fee
                log()
                return true
            }
            func log() {}
            func label() -> String? { return balance < 0 ? "overdrawn" : nil }
            @inlinable public static func half(_ x: Int) -> Int { x / 2 }
        }
        """
        let a = analyze(source)
        XCTAssertGreaterThan(a.mutants.count, 8)
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try a.schemata!.write(toFile: dir + "/F.swift", atomically: true, encoding: .utf8)
        let result = try Shell.run(["xcrun", "swiftc", "-typecheck", "-swift-version", "6", dir + "/F.swift"])
        XCTAssertTrue(result.succeeded, result.output)
    }

    func testOnlyMainSwiftCountsAsTopLevelCode() {
        XCTAssertTrue(Analyzer.isTopLevelCodeFile("App/main.swift"))
        XCTAssertFalse(Analyzer.isTopLevelCodeFile("App/ContentView.swift"), "a #Preview at top level is a macro, not top-level code")
    }
}
