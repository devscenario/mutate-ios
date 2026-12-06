import Foundation

/// A test bundle and the worker test that serves commands inside it.
struct TestBundle: Hashable {
    var name: String
    /// `Class/testWorker`, the worker compiled into this bundle.
    var workerTest: String
}

/// What differs between a Swift package and an Xcode project: where sources and tests are, how to build
/// the copy, and how to start a test process that runs the worker.
protocol ProjectDriver {
    var root: String { get }
    var name: String { get }
    /// Mutable source files, relative to [root].
    func sourceFiles() throws -> [String]
    /// Unit-test files (Swift, Objective-C), relative to [root].
    func testFiles() throws -> [String]
    func build(workspace: Workspace, log: String) throws -> Shell.Result
    /// The bundles of the built copy and their workers; [injected] maps a test file to its worker class.
    func bundles(workspace: Workspace, injected: [String: String]) throws -> [TestBundle]
    /// A process that runs [bundle]'s worker with [environment].
    /// [lane] is the worker's parallel lane (an Xcode run's simulator); [directory] its command directory.
    func workerProcess(workspace: Workspace, bundle: TestBundle, environment: [String: String], lane: Int, directory: String) throws -> Process
    /// Called when a worker is killed, to stop anything the process leaves behind.
    func cleanUpAfterKill(bundle: TestBundle, lane: Int)
    /// How many workers can run at once (an Xcode run: one per simulator).
    var maxWorkers: Int { get }
    /// Run once before the first build: boot a simulator, resolve a destination.
    func prepare(console: Console) throws
}

extension ProjectDriver {
    func cleanUpAfterKill(bundle: TestBundle, lane: Int) {}
    var maxWorkers: Int { Int.max }
    func prepare(console: Console) throws {}
}

enum ProjectFiles {
    static let skippedDirectories: Set<String> = [
        ".build", ".git", ".mutate-ios", "DerivedData", "Pods", "Carthage", "build", "vendor", "node_modules", ".swiftpm", "fastlane",
    ]

    /// Every `.swift` file below [root] (and `.m` and `.c` with [includeObjC]), skipping dependency and build
    /// directories and bundles.
    static func swiftFiles(under root: String, includeObjC: Bool = false) -> [String] {
        var result: [String] = []
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
        while let path = enumerator.nextObject() as? String {
            let name = (path as NSString).lastPathComponent
            if skippedDirectories.contains(name) || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") || name.hasSuffix(".playground") {
                enumerator.skipDescendants()
                continue
            }
            if path.hasSuffix(".swift"), name != "Package.swift" { result.append(path) }
            if includeObjC, Analyzer.isCFamily(path) { result.append(path) }
        }
        return result.sorted()
    }

    /// Manifests and project files: a change there can change every verdict.
    static func buildFiles(under root: String) -> [String] {
        var result: [String] = []
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
        while let path = enumerator.nextObject() as? String {
            let name = (path as NSString).lastPathComponent
            if skippedDirectories.contains(name) { enumerator.skipDescendants(); continue }
            if ["Package.swift", "Package.resolved", "project.pbxproj"].contains(name) || name.hasSuffix(".xcscheme") || name.hasSuffix(".xcconfig") { result.append(path) }
        }
        return result.sorted()
    }

    static func read(_ root: String, _ path: String) -> String { (try? String(contentsOfFile: root + "/" + path, encoding: .utf8)) ?? "" }

    /// A unit-test file (XCTest or Swift Testing); UI tests drive the app from outside and are skipped.
    static func isUnitTestFile(_ source: String) -> Bool {
        isTestSource(source) && !source.contains("XCUIApplication")
    }

    static func isTestSource(_ source: String) -> Bool {
        source.range(of: #"\bimport\s+XCTest\b"#, options: .regularExpression) != nil || source.contains("<XCTest/") || source.range(of: #"(?m)^\s*import Testing\b"#, options: .regularExpression) != nil
    }
}

/// `swift build --build-tests` and the package's one `.xctest` bundle, run through `xcrun xctest`.
struct SwiftPackageDriver: ProjectDriver {
    let root: String
    var name: String { (root as NSString).lastPathComponent }

    func sourceFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root, includeObjC: true).filter { path in
            !path.hasPrefix("Tests/") && !ProjectFiles.isTestSource(ProjectFiles.read(root, path)) && !path.hasPrefix("Plugins/")
        }
    }

    func testFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root, includeObjC: true).filter { !$0.hasSuffix(".c") && ProjectFiles.isUnitTestFile(ProjectFiles.read(root, $0)) }
    }

    func build(workspace: Workspace, log: String) throws -> Shell.Result {
        try Shell.run(["swift", "build", "--build-tests"], in: workspace.workRoot, logFile: log)
    }

    func bundles(workspace: Workspace, injected: [String: String]) throws -> [TestBundle] {
        // A Swift worker also runs Swift Testing; an Objective-C one only when the package has no Swift tests.
        guard let worker = injected.sorted(by: { (Analyzer.isCFamily($0.key) ? 1 : 0, $0.key) < (Analyzer.isCFamily($1.key) ? 1 : 0, $1.key) }).first?.value else { return [] }
        return [TestBundle(name: try bundlePath(workspace), workerTest: "\(worker)/testWorker")]
    }

    private func bundlePath(_ workspace: Workspace) throws -> String {
        let bin = try Shell.run(["swift", "build", "--show-bin-path"], in: workspace.workRoot).output
            .split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let bundles = ((try? FileManager.default.contentsOfDirectory(atPath: bin)) ?? []).filter { $0.hasSuffix(".xctest") }
        guard let bundle = bundles.first else { throw MutateError.message("no .xctest bundle in \(bin)") }
        return bin + "/" + bundle
    }

    func workerProcess(workspace: Workspace, bundle: TestBundle, environment: [String: String], lane: Int, directory: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest", bundle.workerTest, bundle.name]
        process.currentDirectoryURL = URL(fileURLWithPath: workspace.workRoot)
        process.environment = Shell.mergedEnvironment(environment)
        return process
    }
}
