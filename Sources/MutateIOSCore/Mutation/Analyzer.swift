import Foundation
import SwiftOperators
import SwiftParser
import SwiftSyntax

/// One source file after mutation: its mutants and the schemata text to build in its place.
public struct FileAnalysis: Sendable {
    public var path: String
    public var sourceHash: String
    public var mutants: [Mutant]
    /// The text to write into the copy; nil when nothing is compiled in (the original is copied as-is).
    public var schemata: String?
    /// Where this file's ids start, so a rebuild round reproduces the same ids.
    var firstMutant: Int
    var firstSite: Int
    /// Mutants left out of [schemata] because they do not compile.
    var excluded: Set<Int> = []
}

public enum Analyzer {
    /// Objective-C, Objective-C++ and C sources go through [CMutator]; everything else is Swift.
    static func isCFamily(_ path: String) -> Bool { [".m", ".mm", ".c"].contains { path.hasSuffix($0) } }

    public struct Options: Sendable {
        public var operators: Set<MutationOperator> = Set(MutationOperator.allCases)
        public var ignoredCalls: Set<String> = []
        public init() {}
    }

    /// Parses, folds operators and rewrites [source]. [excluded] are mutants dropped by an earlier build round.
    public static func analyze(
        path: String, source: String, options: Options, lines: Set<Int>? = nil,
        excluded: Set<Int> = [], firstMutant: Int, firstSite: Int
    ) -> (FileAnalysis, nextMutant: Int, nextSite: Int) {
        let ids = IdAllocator()
        ids.nextMutant = firstMutant
        ids.nextSite = firstSite
        if isCFamily(path) {
            var settings = SchemataRewriter.Settings(operators: options.operators, ignoredCalls: options.ignoredCalls, excluded: excluded, lines: lines)
            settings.suffix = contentHash(path)
            let mutator = CMutator(path: path, source: source, settings: settings, ids: ids)
            let schemata = mutator.rewrite()
            return (FileAnalysis(path: path, sourceHash: contentHash(source), mutants: mutator.mutants, schemata: schemata,
                                 firstMutant: firstMutant, firstSite: firstSite, excluded: excluded), ids.nextMutant, ids.nextSite)
        }
        let parsed = Parser.parse(source: source)
        var table = OperatorTable.standardOperators
        try? table.addSourceFile(parsed)
        let folded = table.foldAll(parsed) { _ in }
        var settings = SchemataRewriter.Settings(operators: options.operators, ignoredCalls: options.ignoredCalls, excluded: excluded, lines: lines)
        settings.suffix = contentHash(path)
        let rewriter = SchemataRewriter(file: path, tree: folded, directives: SourceDirectives(source: source), settings: settings, ids: ids)
        let rewritten = rewriter.rewrite(folded)
        let schemata = rewriter.emitted.isEmpty ? nil : rewritten.description + "\n" + SupportCode.schemata(suffix: settings.suffix) + "\n"
        let analysis = FileAnalysis(path: path, sourceHash: contentHash(source), mutants: rewriter.mutants, schemata: schemata,
                                    firstMutant: firstMutant, firstSite: firstSite, excluded: excluded)
        return (analysis, ids.nextMutant, ids.nextSite)
    }

    /// Analyses [files] (paths relative to [root]) in order, numbering mutants across all of them.
    public static func analyzeAll(root: String, files: [String], options: Options, changedLines: [String: Set<Int>]?, console: Console) -> [FileAnalysis] {
        var nextMutant = 1, nextSite = 0
        var result: [FileAnalysis] = []
        for path in files {
            guard let source = try? String(contentsOfFile: root + "/" + path, encoding: .utf8) else { continue }
            if Noise.isGeneratedFile(path: path, source: source) { console.debug("generated, not mutated: \(path)"); continue }
            if !isCFamily(path) && ((path as NSString).lastPathComponent == "main.swift" || hasTopLevelCode(source)) { console.debug("top-level code, not mutated: \(path)"); continue }
            let lines = changedLines.map { $0[path] ?? [] }
            if let lines, lines.isEmpty { continue }
            let (analysis, m, s) = analyze(path: path, source: source, options: options, lines: lines, firstMutant: nextMutant, firstSite: nextSite)
            nextMutant = m
            nextSite = s
            if !analysis.mutants.isEmpty { result.append(analysis) }
        }
        return result
    }

    /// Whether a Swift file runs statements at top level (`main.swift`, scripts). Its globals are then
    /// initialised in order as the code runs, so the helpers appended at the end are not ready when the
    /// first statement calls them.
    static func hasTopLevelCode(_ source: String) -> Bool {
        Parser.parse(source: source).statements.contains { !$0.item.is(DeclSyntax.self) }
    }

    /// Rewrites [analysis] again without [excluded], keeping every id.
    static func reanalyze(_ analysis: FileAnalysis, root: String, options: Options, lines: Set<Int>?, excluded: Set<Int>) -> FileAnalysis {
        let source = (try? String(contentsOfFile: root + "/" + analysis.path, encoding: .utf8)) ?? ""
        return analyze(path: analysis.path, source: source, options: options, lines: lines, excluded: excluded,
                       firstMutant: analysis.firstMutant, firstSite: analysis.firstSite).0
    }
}
