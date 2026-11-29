import Foundation

/// Runs external tools (`swift`, `xcodebuild`, `git`, `xcrun`). Output goes to a log file when one is
/// given, so a long build never fills a pipe buffer, and is returned for error parsing.
public enum Shell {
    public struct Result {
        public var status: Int32
        public var output: String
        public var succeeded: Bool { status == 0 }
    }

    /// Runs [arguments] (the first is looked up on `PATH`) in [directory] and waits.
    @discardableResult
    public static func run(
        _ arguments: [String],
        in directory: String? = nil,
        environment: [String: String] = [:],
        logFile: String? = nil
    ) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.environment = mergedEnvironment(environment)
        let outputPath = logFile ?? NSTemporaryDirectory() + "mutate-ios-\(UUID().uuidString).log"
        FileManager.default.createFile(atPath: outputPath, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: outputPath))
        defer { try? handle.close(); if logFile == nil { try? FileManager.default.removeItem(atPath: outputPath) } }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let output = (try? String(contentsOfFile: outputPath, encoding: .utf8)) ?? ""
        return Result(status: process.terminationStatus, output: output)
    }

    /// The current environment without the variables that would make a child attach to this process's
    /// mutant state, plus [extra].
    static func mergedEnvironment(_ extra: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("MUTATE_IOS_") { env.removeValue(forKey: key) }
        for (key, value) in extra { env[key] = value }
        return env
    }
}

/// Monotonic milliseconds.
func nowMs() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

/// FNV-1a over the bytes: change detection for history, not security.
func contentHash(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    return String(hash, radix: 16)
}

extension String {
    /// `self` relative to [base], or `self` when it is not below it.
    func relative(to base: String) -> String {
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }
}
