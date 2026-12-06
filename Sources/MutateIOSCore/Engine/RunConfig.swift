import Foundation

public struct RunConfig: Sendable {
    /// The package directory, or the directory of the Xcode project/workspace.
    public var root: String
    /// `.xcodeproj` / `.xcworkspace`; nil for a Swift package.
    public var container: String?
    public var scheme: String?
    public var destination: String?
    public var workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount / 2))
    /// `--workers` was given: an Xcode run then uses that many simulators (otherwise one).
    public var workersGiven = false
    public var operators: Set<MutationOperator> = Set(MutationOperator.allCases)
    public var ignoredCalls: Set<String> = []
    public var since: String?
    public var full = false
    /// Globs on project-relative paths; empty means every source file.
    public var include: [String] = []
    public var exclude: [String] = []
    public var output: String?
    public var timeoutFactor = 1.5
    public var timeoutConstantMs = 5000
    public var countUntested = false
    public var confirmKills = true
    public var failBelow: Double?
    public var thresholdHigh = 80
    public var thresholdLow = 60
    public var baselineOnly = false
    public var verbose = false
    /// A safety limit: the build loop stops earlier when a round drops nothing.
    public var maxBuildRounds = 200
    public var review = false
    /// Print survivors as `path:line:col: warning:` lines for Xcode's issue navigator.
    public var xcodeWarnings = false
    public var dashboard = false
    public var dashboardProject: String?
    public var dashboardVersion: String?
    public var dashboardModule: String?
    public var dashboardUrl: String?

    public init(root: String) { self.root = root }

    var isXcode: Bool { container != nil }
}

enum Glob {
    /// `*` within a path segment, `**` across segments, `?` one character.
    static func matches(_ pattern: String, _ path: String) -> Bool {
        var regex = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    i += 1
                    // `**/` also matches no directory at all: `Sources/**/*.swift` covers `Sources/A.swift`.
                    if i + 1 < chars.count, chars[i + 1] == "/" { regex += "(?:.*/)?"; i += 1 } else { regex += ".*" }
                } else { regex += "[^/]*" }
            } else if c == "?" { regex += "[^/]" } else { regex += NSRegularExpression.escapedPattern(for: String(c)) }
            i += 1
        }
        regex += "$"
        return path.range(of: regex, options: .regularExpression) != nil || (!pattern.contains("/") && (path as NSString).lastPathComponent.range(of: regex, options: .regularExpression) != nil)
    }
}
