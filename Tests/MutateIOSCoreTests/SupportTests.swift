import XCTest
@testable import MutateIOSCore

final class DirectivesTests: XCTestCase {
    func testBlockNextLineTrailingAndOperators() {
        let source = """
        let a = 1
        // mutate: disable MATH: generated table
        let b = 2
        // mutate: restore
        // mutate: disable next-line
        let c = 3
        let d = 4 // mutate: disable: tuned by hand
        """
        let d = SourceDirectives(source: source)
        XCTAssertNil(d.reason(for: .math, line: 1))
        XCTAssertEqual(d.reason(for: .math, line: 3), "disabled in source: generated table")
        XCTAssertNil(d.reason(for: .negateConditionals, line: 3), "only the named operators")
        XCTAssertEqual(d.reason(for: .voidCalls, line: 6), "disabled in source")
        XCTAssertEqual(d.reason(for: .math, line: 7), "disabled in source: tuned by hand")
        XCTAssertNil(d.reason(for: .math, line: 8))
    }

    func testASecondBlockKeepsTheFirstOpen() {
        let source = """
        // mutate: disable MATH
        let a = 1 + 2
        // mutate: disable VOID_CALLS
        let b = 3 + 4
        // mutate: restore
        let c = 5 + 6
        """
        let d = SourceDirectives(source: source)
        XCTAssertNotNil(d.reason(for: .math, line: 2))
        XCTAssertNotNil(d.reason(for: .math, line: 4), "the first block lasts until restore")
        XCTAssertNotNil(d.reason(for: .voidCalls, line: 4))
        XCTAssertNil(d.reason(for: .voidCalls, line: 2))
        XCTAssertNil(d.reason(for: .math, line: 6))
    }
}

final class CompileErrorsTests: XCTestCase {
    func testParsesSwiftcAndXcodebuildErrors() {
        let output = """
        /w/Sources/A.swift:12:20: error: cannot convert value of type 'Money' to 'Int'
        /w/Sources/A.swift:12:20: error: cannot convert value of type 'Money' to 'Int'
        /w/Sources/B.swift:3:1: warning: unused
        """
        let diagnostics = CompileErrors.parse(output)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertEqual(diagnostics[0].line, 12)
        XCTAssertEqual(diagnostics[0].column, 20)
    }

    func testAnErrorInsideAVariantNamesThatMutant() throws {
        let source = "func f(_ m: Money, _ n: Int) -> Money { m * n }"
        let a = Analyzer.analyze(path: "F.swift", source: source, options: .init(), firstMutant: 7, firstSite: 0).0
        let text = try XCTUnwrap(a.schemata)
        let (line, column) = try XCTUnwrap(position(of: "m / n", in: text))
        let ids = CompileErrors.mutants(at: .init(file: "F.swift", line: line, column: column, message: "x"), in: text)
        XCTAssertEqual(ids, [7])
    }

    /// 1-based line and column of the first [needle] in [text].
    private func position(of needle: String, in text: String) -> (Int, Int)? {
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if let range = line.range(of: needle) { return (index + 1, line.utf8.distance(from: line.startIndex, to: range.lowerBound) + 1) }
        }
        return nil
    }

    func testAnErrorOnTheWholeExpressionDropsTheOutermostSiteFirst() throws {
        let source = "func f(_ a: Int, _ b: Int, _ c: Int) -> Int {\n    return a + b * c\n}"
        var options = Analyzer.Options()
        options.operators = [.math]
        let a = Analyzer.analyze(path: "F.swift", source: source, options: options, firstMutant: 1, firstSite: 0).0
        let outer = a.mutants.first { $0.original == "a + b * c" }!.id
        let ids = CompileErrors.mutants(at: .init(file: "F.swift", line: 2, column: 5, message: "too complex"), in: try XCTUnwrap(a.schemata))
        XCTAssertEqual(ids, [outer])
    }
}

final class GitChangesTests: XCTestCase {
    func testAddedLinesFromAZeroContextDiff() {
        let diff = """
        diff --git a/Sources/A.swift b/Sources/A.swift
        --- a/Sources/A.swift
        +++ b/Sources/A.swift
        @@ -3,0 +4,2 @@ struct A {
        +  let x = 1
        +  let y = 2
        @@ -10 +12 @@
        -old
        +new
        @@ -20,3 +22,0 @@
        """
        let lines = GitChanges.parse(diff: diff, gitTop: "/repo", root: "/repo")
        XCTAssertEqual(lines["Sources/A.swift"], [4, 5, 12])
    }

    func testPathsAreRelativeToTheProjectRoot() {
        let diff = "+++ b/app/Sources/A.swift\n@@ -1 +1 @@\n"
        XCTAssertEqual(GitChanges.parse(diff: diff, gitTop: "/repo", root: "/repo/app").keys.first, "Sources/A.swift")
    }

    func testANameWithSpacesEndsWithATab() {
        let diff = "+++ b/Sources/My File.swift\t\n@@ -1 +1 @@\n"
        XCTAssertEqual(GitChanges.parse(diff: diff, gitTop: "/repo", root: "/repo").keys.first, "Sources/My File.swift")
    }
}

final class GlobAndNoiseTests: XCTestCase {
    func testGlobs() {
        XCTAssertTrue(Glob.matches("Sources/**/*.swift", "Sources/A/B/C.swift"))
        XCTAssertFalse(Glob.matches("Sources/*.swift", "Sources/A/C.swift"))
        XCTAssertTrue(Glob.matches("*Mock*.swift", "Tests/Support/NetworkMock.swift"), "a pattern without a slash matches the file name")
        XCTAssertTrue(Glob.matches("Sources/**/*.swift", "Sources/A.swift"), "**/ also matches no directory")
        XCTAssertTrue(Glob.matches("**/Cart.swift", "Cart.swift"))
        XCTAssertFalse(Glob.matches("Sources/**/*.swift", "Tests/A.swift"))
    }

    func testGeneratedFiles() {
        XCTAssertTrue(Noise.isGeneratedFile(path: "R.generated.swift", source: ""))
        XCTAssertTrue(Noise.isGeneratedFile(path: "A.swift", source: "// Generated using Sourcery 2.0\nstruct A {}"))
        XCTAssertTrue(Noise.isGeneratedFile(path: "Model.pb.swift", source: ""))
        XCTAssertFalse(Noise.isGeneratedFile(path: "Cart.swift", source: "struct Cart {}"))
        XCTAssertTrue(Noise.isGeneratedFile(path: "Sources/GraphQL/API.swift", source: ""), "Apollo's file")
        XCTAssertFalse(Noise.isGeneratedFile(path: "Sources/CartAPI.swift", source: "struct CartAPI {}"), "a hand-written file that ends in API")
    }

    func testOnlyAnXCTestImportMakesATestFile() {
        XCTAssertTrue(ProjectFiles.isTestSource("import Foundation\nimport XCTest\n"))
        XCTAssertTrue(ProjectFiles.isTestSource("@testable import App\nimport Testing\n"))
        XCTAssertFalse(ProjectFiles.isTestSource("import XCTestDynamicOverlay\nstruct Client {}\n"), "a production file with a test-support dependency")
    }
}

final class HistoryTests: XCTestCase {
    private let mutant = Mutant(id: 1, site: 0, file: "A.swift", line: 3, column: 5, endLine: 3, endColumn: 10, mutationOperator: .math,
                                original: "a + b", replacement: "a - b", description: "", scope: "f", isStatic: false, ignoredReason: nil)

    func testReuseNeedsTheSameFileAndCoveringClasses() {
        var history = History()
        var result = MutantResult(mutant: mutant, status: .killed)
        result.killedBy = ["ATests/testOne"]
        result.coveredBy = ["ATests/testOne"]
        history.update(with: [result], analysedFiles: ["A.swift"], fileHashes: ["A.swift": "h1"], classHashes: ["ATests": "t1", "BTests": "t2"])
        XCTAssertNotNil(history.reusable(mutant, fileHash: "h1", covering: ["ATests/testOne"], classHashes: ["ATests": "t1"]))
        XCTAssertNil(history.reusable(mutant, fileHash: "h2", covering: ["ATests/testOne"], classHashes: ["ATests": "t1"]), "source changed")
        XCTAssertNil(history.reusable(mutant, fileHash: "h1", covering: ["ATests/testOne"], classHashes: ["ATests": "t9"]), "test changed")
        XCTAssertNil(history.reusable(mutant, fileHash: "h1", covering: ["BTests/testTwo"], classHashes: ["BTests": "t2"]), "a new covering class")
    }

    func testAKillNeedsItsKillersClassUnchanged() {
        var history = History()
        var result = MutantResult(mutant: mutant, status: .killed)
        result.killedBy = ["ATests/testOne"]
        result.coveredBy = ["ATests/testOne", "BTests/testTwo"]
        let hashes = ["ATests": "t1", "BTests": "t2"]
        history.update(with: [result], analysedFiles: ["A.swift"], fileHashes: ["A.swift": "h1"], classHashes: hashes)
        XCTAssertNotNil(history.reusable(mutant, fileHash: "h1", covering: result.coveredBy, classHashes: hashes))
        XCTAssertNil(history.reusable(mutant, fileHash: "h1", covering: ["BTests/testTwo"], classHashes: ["BTests": "t2"]),
                     "the killer's class is gone: the tests that are left never killed it")
    }
}

final class CLITests: XCTestCase {
    func testANumberThatDoesNotParseIsAnError() throws {
        let root = NSTemporaryDirectory() + "mutate-ios-cli-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        FileManager.default.createFile(atPath: root + "/Package.swift", contents: nil)
        var good = [root, "--fail-below", "80", "--workers=3"]
        let config = try CLI.parse(&good)
        XCTAssertEqual(config.failBelow, 80)
        XCTAssertEqual(config.workers, 3)
        var gate = [root, "--fail-below", "8O"]
        XCTAssertThrowsError(try CLI.parse(&gate), "ignored, the gate would be off")
        var workers = [root, "--workers", "many"]
        XCTAssertThrowsError(try CLI.parse(&workers))
    }
}

final class ReportTests: XCTestCase {
    func testStrykerJsonAndMarkdown() throws {
        let m = Mutant(id: 4, site: 0, file: "Sources/A.swift", line: 1, column: 20, endLine: 1, endColumn: 25, mutationOperator: .conditionalsBoundary,
                       original: "a < 3", replacement: "a <= 3", description: "", scope: "f", isStatic: false, ignoredReason: nil)
        var survived = MutantResult(mutant: m, status: .survived)
        survived.coveredBy = ["ATests/testA"]
        var compileError = MutantResult(mutant: m, status: .ignored)
        compileError.mutant.id = 5
        compileError.isCompileError = true
        let run = MutationRun(projectName: "P", projectRoot: "/nowhere", results: [survived, compileError], tests: [TestOutcome(id: "ATests/testA", status: .passed, durationMs: 1)],
                              baselineFailures: [], timings: Timings(), workers: 1, reusedFromHistory: 0, operators: [.conditionalsBoundary],
                              thresholds: (80, 60), scopeLabel: nil, finishedAt: Date(), mutatedFiles: 1, baselineOnly: false)
        let model = ReportModel(run: run)
        let json = try JSONSerialization.jsonObject(with: Data(StrykerJsonReporter.render(model).utf8)) as! [String: Any]
        XCTAssertEqual(json["schemaVersion"] as? String, "2")
        let mutants = ((json["files"] as! [String: Any])["Sources/A.swift"] as! [String: Any])["mutants"] as! [[String: Any]]
        XCTAssertEqual(mutants.map { $0["status"] as! String }, ["Survived", "CompileError"])
        let md = MarkdownReporter.render(model)
        XCTAssertTrue(md.contains("## P: 0.0 % mutation score"))
        XCTAssertTrue(md.contains("`Sources/A.swift:1` `a < 3` → `a <= 3` (1 covering test)"))
        XCTAssertTrue(md.contains("1 mutants do not compile"))
        XCTAssertEqual(Score.of(run.results).scored, 1)
        let html = HtmlReporter.render(model)
        XCTAssertFalse(html.contains(HtmlReporter.placeholder))
        XCTAssertTrue(html.contains("\"project\":\"P\""))
    }

    func testHintsNameTheBoundary() {
        let m = Mutant(id: 1, site: 0, file: "A.swift", line: 1, column: 1, endLine: 1, endColumn: 2, mutationOperator: .conditionalsBoundary,
                       original: "age < 18", replacement: "age <= 18", description: "", scope: "", isStatic: false, ignoredReason: nil)
        XCTAssertEqual(Hints.survivor(m), "They differ only when `age` equals `18`, and no test has that case: add one and assert which branch it takes.")
    }
}

final class TestIdTests: XCTestCase {
    func testClassIsEverythingBeforeTheLastSlash() {
        XCTAssertEqual(TestId.className("CartTests/testAdd"), "CartTests")
        XCTAssertEqual(TestId.className("ShopKitTests.Outer/Inner/check()"), "ShopKitTests.Outer/Inner")
        XCTAssertEqual(TestOutcome(id: "ShopKitTests.Outer/Inner/check()", status: .passed, durationMs: 0).name, "check()")
    }

    func testHistoryKeyIsTheInnermostTypeOrTheModule() {
        XCTAssertEqual(TestId.historyKey("CartTests/testAdd"), "CartTests")
        XCTAssertEqual(TestId.historyKey("ShopKitTests.ValidationTests/password()"), "ValidationTests")
        XCTAssertEqual(TestId.historyKey("ShopKitTests/moneyDescription()"), "ShopKitTests")
    }

    func testSwiftTestingSuitesAndModulesHaveHashes() {
        let root = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root + "/Tests/ShopKitTests", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        try? "import Testing\n@Suite struct ValidationTests {}\n@Test func free() {}\n".write(toFile: root + "/Tests/ShopKitTests/V.swift", atomically: true, encoding: .utf8)
        let hashes = TestClasses.hashes(root: root, testFiles: ["Tests/ShopKitTests/V.swift"])
        XCTAssertNotNil(hashes["ValidationTests"])
        XCTAssertNotNil(hashes["ShopKitTests"], "free @Test functions are tracked by their test module's files")
    }
}
