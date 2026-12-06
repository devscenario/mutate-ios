import Foundation

public enum CLI {
    static let usage = """
    mutate-ios: fast mutation testing for Swift packages and iOS apps

    Usage:
      mutate-ios [path] [options]          run in a Swift package (path defaults to .)
      mutate-ios --project App.xcodeproj --scheme App [options]
      mutate-ios --workspace App.xcworkspace --scheme App [options]
      mutate-ios schemata <file.swift>     print a file's schemata form and its mutants

    Options:
      --scheme NAME             Xcode scheme to test
      --destination SPEC        xcodebuild destination (default: an iPhone simulator)
      --workers N               parallel workers (default for a package: half the cores, max 8; for an
                                Xcode project 1: N > 1 runs on N simulators, creating "mutate-ios worker k")
      --operators A,B           only these operators (\(MutationOperator.allCases.map(\.rawValue).joined(separator: ", ")))
      --since REF               only lines changed since the merge base with REF (pull requests);
                                `auto` takes the pull request's base branch from the CI environment
      --review                  comment and line annotations on the pull request (GitHub, GitLab,
                                Bitbucket, Azure DevOps); review.md/.json and gl-code-quality.json always
      --xcode-warnings          print survivors as warnings Xcode shows inline (from a Run Script phase)
      --dashboard               upload report.json to the Stryker dashboard (STRYKER_DASHBOARD_API_KEY)
      --dashboard-project P, --dashboard-version V, --dashboard-module M, --dashboard-url U
      --files GLOB,...          only these source files (project-relative globs)
      --exclude GLOB,...        skip these source files
      --ignore-calls a,b        also treat these calls as logging: no mutants in them or their removal
      --full                    ignore the previous run's results (history)
      --output DIR              report directory (default: .mutate-ios/report)
      --timeout-factor X        mutant budget = X × covering tests' baseline + constant (default 1.5)
      --timeout-constant SEC    (default 5)
      --count-untested          score files no test reaches instead of ignoring them
      --no-confirm              do not re-run a killing test without the mutant
      --fail-below PERCENT      exit 1 when the score is below PERCENT
      --threshold-high N, --threshold-low N   report colours (default 80, 60)
      --baseline-only           build and run the tests once with probes; no mutants
      --verbose
    """

    public static func main(_ arguments: [String]) -> Int32 {
        var args = Array(arguments.dropFirst())
        if args.first == "schemata" {
            guard args.count == 2 else { FileHandle.standardError.write(Data("usage: mutate-ios schemata <file.swift>\n".utf8)); return 2 }
            return printSchemata(args[1])
        }
        if args.contains("--help") || args.contains("-h") { print(usage); return 0 }
        if args.contains("--version") { print(Version.current); return 0 }
        do {
            let config = try parse(&args)
            let console = Console(verbose: config.verbose)
            let engine = Engine(config: config, console: console)
            let run = try engine.run()
            let output = config.output ?? config.root + "/.mutate-ios/report"
            _ = try Reports.write(run, to: output, console: console)
            Reports.publish(run, config: config, reportDir: output, console: console)
            if let minimum = config.failBelow, let percent = run.score.percent, percent < minimum {
                console.print(console.red("Score \(Format.percent(percent)) is below \(Format.percent(minimum))"))
                return 1
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("mutate-ios: \(error)\n".utf8))
            return 2
        }
    }

    static func parse(_ args: inout [String]) throws -> RunConfig {
        var path = FileManager.default.currentDirectoryPath
        var explicitPath = false
        var options: [String: String] = [:]
        var flags: Set<String> = []
        let valued: Set<String> = ["--scheme", "--project", "--workspace", "--destination", "--workers", "--operators", "--since", "--files", "--exclude",
                                   "--ignore-calls", "--output", "--dashboard-project", "--dashboard-version", "--dashboard-module", "--dashboard-url", "--timeout-factor", "--timeout-constant", "--fail-below", "--threshold-high", "--threshold-low"]
        let boolean: Set<String> = ["--full", "--count-untested", "--no-confirm", "--baseline-only", "--verbose", "--review", "--dashboard", "--xcode-warnings"]
        var i = 0
        while i < args.count {
            var arg = args[i]
            var value: String?
            if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") { value = String(arg[arg.index(after: eq)...]); arg = String(arg[..<eq]) }
            if valued.contains(arg) {
                if value == nil { i += 1; guard i < args.count else { throw MutateError.message("\(arg) needs a value") }; value = args[i] }
                options[arg] = value
            } else if boolean.contains(arg) {
                flags.insert(arg)
            } else if !arg.hasPrefix("-") {
                path = arg
                explicitPath = true
            } else {
                throw MutateError.message("unknown option \(arg)\n\n\(usage)")
            }
            i += 1
        }
        path = absolute(path)
        var config = RunConfig(root: path)
        if let container = options["--workspace"] ?? options["--project"] {
            let absoluteContainer = absolute(container)
            config.container = absoluteContainer
            // The copy covers the container's directory unless a wider root is named (local packages beside it).
            if !explicitPath { config.root = (absoluteContainer as NSString).deletingLastPathComponent }
            guard let scheme = options["--scheme"] else { throw MutateError.message("--scheme is needed with an Xcode project") }
            config.scheme = scheme
        } else if !FileManager.default.fileExists(atPath: path + "/Package.swift") {
            throw MutateError.message("no Package.swift in \(path); pass --project or --workspace with --scheme for an Xcode project")
        }
        config.destination = options["--destination"]
        if let n: Int = try number(options, "--workers") { config.workers = max(1, n); config.workersGiven = true }
        if let ops = options["--operators"] {
            config.operators = Set(try ops.split(separator: ",").map { name in
                guard let op = MutationOperator(rawValue: name.trimmingCharacters(in: .whitespaces).uppercased()) else { throw MutateError.message("unknown operator \(name)") }
                return op
            })
        }
        config.since = options["--since"]
        if config.since == "auto" {
            config.since = ReviewHosts.baseRef(ProcessInfo.processInfo.environment)
            if config.since == nil { FileHandle.standardError.write(Data("mutate-ios: --since auto: not a pull request build of a CI this version knows; mutating everything\n".utf8)) }
        }
        config.review = flags.contains("--review")
        config.xcodeWarnings = flags.contains("--xcode-warnings")
        config.dashboard = flags.contains("--dashboard")
        config.dashboardProject = options["--dashboard-project"]
        config.dashboardVersion = options["--dashboard-version"]
        config.dashboardModule = options["--dashboard-module"]
        config.dashboardUrl = options["--dashboard-url"]
        config.include = list(options["--files"])
        config.exclude = list(options["--exclude"])
        config.ignoredCalls = Set(list(options["--ignore-calls"]))
        config.output = options["--output"].map(absolute)
        if let x: Double = try number(options, "--timeout-factor") { config.timeoutFactor = max(0, x) }
        if let x: Double = try number(options, "--timeout-constant") { config.timeoutConstantMs = Int(max(0, min(x, 86_400)) * 1000) }
        config.failBelow = try number(options, "--fail-below")
        if let x: Int = try number(options, "--threshold-high") { config.thresholdHigh = x }
        if let x: Int = try number(options, "--threshold-low") { config.thresholdLow = x }
        config.full = flags.contains("--full")
        config.countUntested = flags.contains("--count-untested")
        config.confirmKills = !flags.contains("--no-confirm")
        config.baselineOnly = flags.contains("--baseline-only")
        config.verbose = flags.contains("--verbose")
        return config
    }

    /// The numeric value of [name], or nil when the option was not given. A value that is not a number is an
    /// error: ignored, `--fail-below 8O` would switch the gate off without a word.
    private static func number<T: LosslessStringConvertible>(_ options: [String: String], _ name: String) throws -> T? {
        guard let text = options[name] else { return nil }
        guard let value = T(text.trimmingCharacters(in: .whitespaces)), (value as? Double)?.isFinite ?? true else {
            throw MutateError.message("\(name) needs a number, not \"\(text)\"")
        }
        return value
    }

    private static func list(_ value: String?) -> [String] {
        value?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
    }

    private static func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        return URL(fileURLWithPath: full).standardizedFileURL.path
    }

    static func printSchemata(_ path: String) -> Int32 {
        guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { print("cannot read \(path)"); return 2 }
        let (analysis, _, _) = Analyzer.analyze(path: path, source: source, options: .init(), firstMutant: 1, firstSite: 0)
        print(analysis.schemata ?? source)
        for m in analysis.mutants {
            print("#\(m.id) site \(m.site) \(m.line):\(m.column) \(m.mutationOperator.rawValue) \(m.reportDescription)" +
                  (m.isStatic ? " [static]" : "") + (m.ignoredReason.map { " [ignored: \($0)]" } ?? ""))
        }
        return 0
    }
}
