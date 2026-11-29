import Foundation

/// The copy the tool builds and tests: `<project>/.mutate-ios/work`. It persists between runs, so the
/// second build is incremental; the user's sources are never written.
struct Workspace {
    let sourceRoot: String
    let stateDir: String
    var workRoot: String { stateDir + "/work" }

    static let excludedDirectories = [".build", ".git", ".mutate-ios", "DerivedData", ".swiftpm/xcode", "xcuserdata", "build"]

    init(sourceRoot: String) {
        self.sourceRoot = sourceRoot
        self.stateDir = sourceRoot + "/.mutate-ios"
    }

    /// Mirrors the project into the work copy, then writes [overrides] (relative path → text) where the
    /// text differs, so unchanged files keep their timestamps and the build stays incremental.
    func sync(overrides: [String: String]) throws {
        try FileManager.default.createDirectory(atPath: workRoot, withIntermediateDirectories: true)
        let excludeFile = stateDir + "/sync-exclude.txt"
        let excludes = Self.excludedDirectories.map { "/\($0)" } + overrides.keys.sorted().map { "/\($0)" }
        try excludes.joined(separator: "\n").write(toFile: excludeFile, atomically: true, encoding: .utf8)
        let result = try Shell.run(["rsync", "-a", "--delete", "--exclude-from=\(excludeFile)", sourceRoot + "/", workRoot + "/"])
        guard result.succeeded else { throw MutateError.message("copying the project failed: \(result.output)") }
        for (path, text) in overrides {
            let target = workRoot + "/" + path
            if (try? String(contentsOfFile: target, encoding: .utf8)) == text { continue }
            try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: target, atomically: false, encoding: .utf8)
        }
    }

    /// The work-copy path of a project-relative path.
    func work(_ path: String) -> String { workRoot + "/" + path }
}

public enum MutateError: Error, CustomStringConvertible {
    case message(String)
    public var description: String {
        switch self { case .message(let text): return text }
    }
}
