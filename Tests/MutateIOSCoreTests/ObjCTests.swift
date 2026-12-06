import XCTest
@testable import MutateIOSCore

final class ObjCTests: XCTestCase {
    private func analyze(_ source: String, path: String = "A.m", operators: Set<MutationOperator> = Set(MutationOperator.allCases)) -> FileAnalysis {
        var options = Analyzer.Options()
        options.operators = operators
        return Analyzer.analyze(path: path, source: source, options: options, firstMutant: 1, firstSite: 0).0
    }

    private func ops(_ a: FileAnalysis) -> [String] { a.mutants.map { "\($0.mutationOperator.rawValue) \($0.original) → \($0.replacement)" } }

    func testTokenizerSkipsCommentsStringsAndPreprocessorLines() {
        let tokens = CTokenizer.tokenize("#import <A/B.h>\n// a < b\n/* c > d */ x = @\"<s>\" + 'q';")
        XCTAssertEqual(tokens.map(\.text), ["x", "=", "@\"<s>\"", "+", "'q'", ";"])
    }

    func testConditionsReturnsAndCalls() {
        let source = """
        @implementation A
        - (BOOL)ok:(NSInteger)n {
            if (n > 0 && !self.closed) { [self log]; }
            for (int i = 0; i < n; i++) { total = total * 2; }
            return n == 3;
        }
        @end
        """
        XCTAssertEqual(ops(analyze(source)), [
            "CONDITIONALS_BOUNDARY n > 0 → n >= 0", "NEGATE_CONDITIONALS n > 0 → n <= 0", "REMOVE_NEGATION !self.closed → self.closed",
            "LOGICAL_OPERATORS n > 0 && !self.closed → n > 0 || !self.closed", "VOID_CALLS [self log] → ",
            "CONDITIONALS_BOUNDARY i < n → i <= n", "NEGATE_CONDITIONALS i < n → i >= n", "MATH total * 2 → total / 2",
            "NEGATE_CONDITIONALS n == 3 → n != 3",
        ], "a returned comparison gets no return-value mutant")
    }

    func testReturnValuesFollowTheDeclaredType() {
        let source = """
        @implementation A
        - (instancetype)init { self = [super init]; return self; }
        - (NSInteger)count { return items.count; }
        - (BOOL)ready { return flag; }
        - (void)run { [queue addOperationWithBlock:^{ return; }]; }
        - (NSString *)name { dispatch_block_t b = ^{ }; return nil; }
        @end
        static CGFloat half(CGFloat x) { return x / 2; }
        """
        XCTAssertEqual(ops(analyze(source, operators: [.returnValues])), [
            "RETURN_VALUES return self → return nil", "RETURN_VALUES return items.count → return 0", "RETURN_VALUES return flag → return !(flag)",
            "RETURN_VALUES return x / 2 → return 0",
        ])
    }

    func testCallsInsideSingleStatementBodiesAndLoggingStay() {
        let source = "void f(void) { if (x) [a b]; NSLog(@\"%d\", 1); [super viewDidLoad]; g(); }"
        XCTAssertEqual(ops(analyze(source, path: "f.c", operators: [.voidCalls])), ["VOID_CALLS g() → "])
    }

    /// The rewritten file, helpers included, compiles as Objective-C.
    func testSchemataCompilesWithClang() throws {
        let source = """
        #import <Foundation/Foundation.h>
        @interface A : NSObject
        @property BOOL closed;
        - (NSInteger)score:(NSInteger)n;
        @end
        @implementation A
        - (NSInteger)score:(NSInteger)n {
            if (n > 10 && !self.closed) { [self description]; return n - 10; }
            while (n % 3 != 0) { n++; }
            return n / 2;
        }
        @end
        """
        let analysis = analyze(source)
        XCTAssertGreaterThan(analysis.mutants.count, 8)
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try analysis.schemata!.write(toFile: dir + "/A.m", atomically: true, encoding: .utf8)
        let result = try Shell.run(["xcrun", "clang", "-fsyntax-only", "-fobjc-arc", "-Werror", "-Wno-unused-value", dir + "/A.m"])
        XCTAssertTrue(result.succeeded, result.output)
    }

    func testCompileErrorsMapToTheVariantOrTheLinesFirstSite() throws {
        let source = "long f(char *a, char *b) {\n    return a - b;\n}\n"
        let analysis = analyze(source, path: "f.c", operators: [.math, .returnValues])
        let math = try XCTUnwrap(analysis.mutants.first { $0.mutationOperator == .math }).id
        let returned = try XCTUnwrap(analysis.mutants.first { $0.mutationOperator == .returnValues }).id
        let text = try XCTUnwrap(analysis.schemata)
        let body = text.components(separatedBy: "#line 1\n")[1]
        let line = body.components(separatedBy: "\n")[1]
        let column = line.utf8.distance(from: line.startIndex, to: line.range(of: "a + b")!.lowerBound) + 1
        XCTAssertEqual(CompileErrors.mutants(at: .init(file: "/w/f.c", line: 2, column: column, message: "invalid operands"), in: text), [math])
        XCTAssertEqual(CompileErrors.mutants(at: .init(file: "/w/f.c", line: 2, column: 1, message: "x"), in: text), [returned],
                       "outside every variant: the first site on the line, the outermost")

        // The real loop: clang's error on the variant names the mutant; without it the file compiles.
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try text.write(toFile: dir + "/f.c", atomically: true, encoding: .utf8)
        let failed = try Shell.run(["xcrun", "clang", "-fsyntax-only", dir + "/f.c"])
        XCTAssertFalse(failed.succeeded)
        let diagnostics = CompileErrors.parse(failed.output)
        XCTAssertEqual(Set(diagnostics.compactMap { CompileErrors.mutants(at: $0, in: text) }.flatMap { $0 }), [math])
        var options = Analyzer.Options()
        options.operators = [.math, .returnValues]
        let again = Analyzer.analyze(path: "f.c", source: source, options: options, excluded: [math], firstMutant: 1, firstSite: 0).0
        try again.schemata!.write(toFile: dir + "/f.c", atomically: true, encoding: .utf8)
        let fixed = try Shell.run(["xcrun", "clang", "-fsyntax-only", dir + "/f.c"])
        XCTAssertTrue(fixed.succeeded, fixed.output)
    }

    func testAForHeaderHoldsNoStatements() {
        let source = """
        @implementation A
        - (int)sum:(int)n {
            int total = 0;
            for (int i = 0; i < n; i += 2) total += i;
            for (i = 0; [self more]; step()) { }
            return total;
        }
        @end
        """
        let found = ops(analyze(source))
        XCTAssertTrue(found.contains("CONDITIONALS_BOUNDARY i < n → i <= n"), "\(found)")
        XCTAssertEqual(found.filter { $0.hasPrefix("MATH") || $0.hasPrefix("VOID_CALLS") }, [],
                       "the increment and the condition are clauses, not statements to rewrite or remove")
    }

    func testAssignmentsCompoundOperatorsAndConstants() {
        let source = """
        typedef NS_ENUM(NSInteger, Mode) { ModeA = 1 << 2, ModeB = 3 + 4 };
        static const int kLimit = 10 * 2;
        struct Size { int w; };
        @implementation A {
            int _count;
        }
        - (void)update:(NSString *)name {
            NSString *label = name;
            double area = self.w * self.h;
            _count += 2;
            self.ratio /= 3;
            ready = YES;
        }
        @end
        """
        XCTAssertEqual(ops(analyze(source)), [
            "MATH self.w * self.h → self.w / self.h", "MATH _count += 2 → _count -= 2", "MATH self.ratio /= 3 → self.ratio *= 3",
            "BOOLEAN_LITERALS YES → NO",
        ], "enum values and file-scope constants stay constant expressions; a pointer declaration is not an expression")
    }

    func testObjectiveCPlusPlusScopesAndLambdas() {
        let source = """
        @implementation P
        - (BOOL)any {
            auto above = [self](int v) { return v > limit; };
            return std::count_if(items.begin(), items.end(), above) > 0;
        }
        @end
        """
        XCTAssertEqual(ops(analyze(source, path: "P.mm", operators: [.conditionalsBoundary, .returnValues])), [
            "CONDITIONALS_BOUNDARY v > limit → v >= limit",
            "CONDITIONALS_BOUNDARY std::count_if(items.begin(), items.end(), above) > 0 → std::count_if(items.begin(), items.end(), above) >= 0",
        ], "`::` is one token, not a ternary's `:`; a lambda's return is not the method's")
    }

    func testObjectiveCPlusPlusSchemataCompilesWithClang() throws {
        let source = """
        #import <Foundation/Foundation.h>
        #include <vector>
        #include <cmath>
        @interface P : NSObject
        - (double)length;
        @end
        @implementation P {
            std::vector<double> _values;
        }
        - (double)length {
            double total = 0;
            for (size_t i = 1; i < _values.size(); i++) {
                total += std::fabs(_values[i] - _values[i - 1]);
            }
            auto big = [](double v) { return v > 10; };
            return big(total) ? total * 2 : total;
        }
        @end
        """
        let analysis = analyze(source, path: "P.mm")
        XCTAssertGreaterThan(analysis.mutants.count, 5)
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try analysis.schemata!.write(toFile: dir + "/P.mm", atomically: true, encoding: .utf8)
        let result = try Shell.run(["xcrun", "clang++", "-fsyntax-only", "-fobjc-arc", "-std=c++17", "-Werror", "-Wno-unused-value", dir + "/P.mm"])
        XCTAssertTrue(result.succeeded, result.output)
    }

    /// The Objective-C worker appended to a test file compiles against XCTest.
    func testObjectiveCWorkerCompiles() throws {
        let dir = NSTemporaryDirectory() + "mutate-ios-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let test = "#import <XCTest/XCTest.h>\n@interface ATests : XCTestCase\n@end\n@implementation ATests\n- (void)testA { XCTAssertTrue(YES); }\n@end\n"
        try (test + SupportCode.objcWorker(index: 3)).write(toFile: dir + "/ATests.m", atomically: true, encoding: .utf8)
        let platform = try Shell.run(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try Shell.run(["xcrun", "--sdk", "macosx", "clang", "-fsyntax-only", "-fobjc-arc", "-fmodules", "-Werror",
                                    "-F", platform + "/Developer/Library/Frameworks", dir + "/ATests.m"])
        XCTAssertTrue(result.succeeded, result.output)
    }
}
