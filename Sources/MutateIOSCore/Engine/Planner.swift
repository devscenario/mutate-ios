import Foundation

/// Decides, before anything runs, what each mutant needs: nothing (ignored, does not compile, no test
/// reaches its file, reused from history), no coverage, or a run against the tests that reach its site.
struct Planner {
    static let pending = "\u{0}pending"
    static let untested = "no test reaches this file"

    let config: RunConfig
    let runner: MutantRunner
    let fileHashes: [String: String]
    let classHashes: [String: String]
    let history: History
    private(set) var reused = 0

    init(config: RunConfig, runner: MutantRunner, fileHashes: [String: String], classHashes: [String: String], history: History) {
        self.config = config
        self.runner = runner
        self.fileHashes = fileHashes
        self.classHashes = classHashes
        self.history = history
    }

    mutating func initialResults(mutants: [Mutant], compileErrors: [Int: String]) -> [MutantResult] {
        let reachedFiles = Set(mutants.filter { !runner.covering(site: $0.site).isEmpty }.map(\.file))
        return mutants.map { mutant in
            var result = MutantResult(mutant: mutant, status: .ignored)
            if let reason = mutant.ignoredReason {
                result.message = reason
                return result
            }
            if let error = compileErrors[mutant.id] {
                result.isCompileError = true
                result.message = "does not compile: \(error)"
                return result
            }
            let covering = runner.covering(site: mutant.site)
            result.coveredBy = covering
            if !config.countUntested && !reachedFiles.contains(mutant.file) {
                result.isUntestedFile = true
                result.message = Self.untested
                return result
            }
            if covering.isEmpty {
                result.status = .noCoverage
                return result
            }
            if let entry = history.reusable(mutant, fileHash: fileHashes[mutant.file] ?? "", covering: covering, classHashes: classHashes) {
                result.status = entry.status
                result.killedBy = entry.killedBy
                result.message = entry.message
                result.fromHistory = true
                reused += 1
                return result
            }
            result.status = .survived
            result.message = Self.pending
            return result
        }
    }
}
