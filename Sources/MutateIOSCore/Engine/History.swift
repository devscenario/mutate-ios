import Foundation

/// `.mutate-ios/history.json`: per mutant key, the last verdict with the hash of its file and of every
/// test class that covered it. A result is reused when the file is unchanged and the classes that cover
/// it now are unchanged and covered it before. Changes in a dependency are not tracked; `--full` reruns.
struct History: Codable {
    struct Entry: Codable {
        var status: MutantStatus
        var killedBy: [String]
        var coveredBy: [String]
        var fileHash: String
        var testHashes: [String: String]
        var message: String?
    }

    var version = 1
    var entries: [String: Entry] = [:]
    /// `file hash|mutant key` → compiler message, so a rerun leaves them out before the first build.
    var compileErrors: [String: String]? = [:]

    static func load(_ path: String) -> History {
        guard let data = FileManager.default.contents(atPath: path),
              let history = try? JSONDecoder().decode(History.self, from: data), history.version == 1 else { return History() }
        return history
    }

    func save(_ path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// The previous result for [mutant] when it still holds.
    func reusable(_ mutant: Mutant, fileHash: String, covering: [String], classHashes: [String: String]) -> Entry? {
        guard let entry = entries[mutant.key], entry.fileHash == fileHash, entry.status != .runError else { return nil }
        // The killer counts too: a static mutant's killer need not cover its site, and a killer whose class
        // was deleted or edited no longer vouches for the verdict.
        let classes = Set((covering + entry.killedBy).map(TestId.historyKey))
        for cls in classes {
            guard let previous = entry.testHashes[cls], previous == classHashes[cls] else { return nil }
        }
        if entry.status == .killed, entry.killedBy.isEmpty { return nil }
        return entry
    }

    /// Keeps entries of files not analysed this run, replaces those of analysed files.
    mutating func update(with results: [MutantResult], analysedFiles: Set<String>, fileHashes: [String: String], classHashes: [String: String]) {
        entries = entries.filter { key, _ in !analysedFiles.contains(String(key.split(separator: "|").first ?? "")) }
        for result in results where result.status != .ignored && result.status != .runError {
            let classes = Set((result.coveredBy + result.killedBy).map(TestId.historyKey))
            entries[result.mutant.key] = Entry(
                status: result.status, killedBy: result.killedBy, coveredBy: result.coveredBy,
                fileHash: fileHashes[result.mutant.file] ?? "", testHashes: classHashes.filter { classes.contains($0.key) }, message: result.message
            )
        }
    }
}

enum TestClasses {
    /// Test type name (XCTest class, Swift Testing suite) → hash of the file that declares it, and each
    /// test directory's name (a package's test module) → hash of all its files, for free `@Test` functions.
    static func hashes(root: String, testFiles: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var byDirectory: [String: [String]] = [:]
        let regex = try! NSRegularExpression(pattern: #"(?:class|struct|enum|actor|extension|@implementation)\s+(\w+)"#)
        for path in testFiles {
            let source = ProjectFiles.read(root, path)
            let hash = contentHash(source)
            let ns = source as NSString
            for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: match.range(at: 1))
                result[name] = result[name].map { contentHash($0 + hash) } ?? hash
            }
            let directory = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            byDirectory[directory, default: []].append(hash)
        }
        for (directory, hashes) in byDirectory where result[directory] == nil {
            result[directory] = contentHash(hashes.sorted().joined())
        }
        return result
    }
}

/// The previous run's results, returned as they are when nothing it depends on changed.
struct LastRun: Codable {
    var fingerprint: String
    var results: [MutantResult]
    var tests: [TestOutcome]
    var failures: [TestOutcome]

    static func load(_ path: String) -> LastRun? {
        FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(LastRun.self, from: $0) }
    }

    func save(_ path: String) throws {
        try JSONEncoder().encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
