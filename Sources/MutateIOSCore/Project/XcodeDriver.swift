import Foundation

/// An Xcode project or workspace scheme on an iOS simulator: one `build-for-testing` of the schemata
/// copy, then `test-without-building` processes that each run one worker for the life of the run.
final class XcodeDriver: ProjectDriver {
    let root: String
    let container: String
    let scheme: String
    private let requestedDestination: String?
    private let lanes: Int
    /// One simulator per worker lane.
    private var simulatorIds: [String] = []
    private var appBundleIds: [String] = []

    init(root: String, container: String, scheme: String, destination: String?, lanes: Int) {
        self.root = root
        self.container = container
        self.scheme = scheme
        self.requestedDestination = destination
        self.lanes = max(1, lanes)
    }

    var name: String { scheme }
    var maxWorkers: Int { max(1, simulatorIds.count) }

    private var containerFlag: [String] {
        [container.hasSuffix(".xcworkspace") ? "-workspace" : "-project", container]
    }

    func derivedData(_ workspace: Workspace) -> String { workspace.stateDir + "/DerivedData" }

    func destination(lane: Int) -> String {
        simulatorIds.isEmpty ? (requestedDestination ?? "") : "platform=iOS Simulator,id=\(simulatorIds[lane % simulatorIds.count])"
    }

    func prepare(console: Console) throws {
        let all = try Simulators.available()
        guard let primary = Simulators.primary(destination: requestedDestination, in: all) else {
            if requestedDestination != nil { return } // a destination that is not a simulator: used as given, one lane
            throw MutateError.message("no iPhone simulator available; pass --destination")
        }
        let used = try Simulators.lanes(lanes, primary: primary, all: all, console: console)
        simulatorIds = used.map(\.udid)
        console.info("Simulator\(used.count == 1 ? "" : "s"): " + used.map(\.name).joined(separator: ", ") + (used.count > 1 ? " (\(primary.name))" : ""))
    }

    func sourceFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root, includeObjC: true).filter { !ProjectFiles.isTestSource(ProjectFiles.read(root, $0)) }
    }

    func testFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root, includeObjC: true).filter { !$0.hasSuffix(".c") && ProjectFiles.isUnitTestFile(ProjectFiles.read(root, $0)) }
    }

    func build(workspace: Workspace, log: String) throws -> Shell.Result {
        let relativeContainer = container.relative(to: root)
        return try Shell.run(
            ["xcodebuild", "build-for-testing"] + [containerFlag[0], workspace.work(relativeContainer)] +
                ["-scheme", scheme, "-destination", destination(lane: 0), "-derivedDataPath", derivedData(workspace),
                 "-quiet", "COMPILER_INDEX_STORE_ENABLE=NO", "ONLY_ACTIVE_ARCH=YES"],
            in: workspace.workRoot, logFile: log
        )
    }

    /// Test targets from the build's `.SwiftFileList`s: the worker of each is the one injected into one of its files.
    func bundles(workspace: Workspace, injected: [String: String]) throws -> [TestBundle] {
        let intermediates = derivedData(workspace) + "/Build/Intermediates.noindex"
        var result: [TestBundle] = []
        guard let enumerator = FileManager.default.enumerator(atPath: intermediates) else { return [] }
        var seen: Set<String> = []
        while let path = enumerator.nextObject() as? String {
            guard path.hasSuffix(".SwiftFileList") else { continue }
            let target = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let files = ((try? String(contentsOfFile: intermediates + "/" + path, encoding: .utf8)) ?? "").split(separator: "\n")
            for file in files {
                let relative = String(file).relative(to: workspace.workRoot)
                if let worker = injected[relative], !seen.contains(target) {
                    seen.insert(target)
                    result.append(TestBundle(name: target, workerTest: "\(worker)/testWorker"))
                }
            }
        }
        // Objective-C test files are in no SwiftFileList: their object files name the target.
        let objc = injected.filter { Analyzer.isCFamily($0.key) }
        if !objc.isEmpty, let objects = FileManager.default.enumerator(atPath: intermediates) {
            let byBase = Dictionary(objc.map { ((($0.key as NSString).lastPathComponent as NSString).deletingPathExtension, $0.value) }, uniquingKeysWith: { a, _ in a })
            while let path = objects.nextObject() as? String {
                guard path.hasSuffix(".o"), path.contains("/Objects-normal/"),
                      let worker = byBase[((path as NSString).lastPathComponent as NSString).deletingPathExtension],
                      let targetDir = path.components(separatedBy: "/").last(where: { $0.hasSuffix(".build") && !$0.hasSuffix(".xcodeproj") }) else { continue }
                let target = (targetDir as NSString).deletingPathExtension
                if !seen.contains(target) {
                    seen.insert(target)
                    result.append(TestBundle(name: target, workerTest: "\(worker)/testWorker"))
                }
            }
        }
        appBundleIds = findAppBundleIds(workspace)
        // An instance left by an earlier run can be killed under a new test session while it bootstraps.
        for simulator in simulatorIds { for id in appBundleIds { _ = try? Shell.run(["xcrun", "simctl", "terminate", simulator, id]) } }
        return result.sorted { $0.name < $1.name }
    }

    private func xctestrun(_ workspace: Workspace) throws -> String {
        let products = derivedData(workspace) + "/Build/Products"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: products)) ?? []).filter { $0.hasSuffix(".xctestrun") }.sorted()
        guard let file = files.last else { throw MutateError.message("no .xctestrun in \(products)") }
        return products + "/" + file
    }

    func workerProcess(workspace: Workspace, bundle: TestBundle, environment: [String: String], lane: Int, directory: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        // Each worker keeps its own result bundle, so parallel test sessions never share one.
        process.arguments = ["xcodebuild", "test-without-building", "-xctestrun", try xctestrun(workspace), "-destination", destination(lane: lane),
                             "-only-testing:\(bundle.name)/\(bundle.workerTest)", "-test-timeouts-enabled", "NO",
                             "-resultBundlePath", directory + "/result.xcresult"]
        var env: [String: String] = [:]
        for (key, value) in environment { env["TEST_RUNNER_" + key] = value; env[key] = value }
        process.environment = Shell.mergedEnvironment(env)
        process.currentDirectoryURL = URL(fileURLWithPath: workspace.workRoot)
        return process
    }

    func cleanUpAfterKill(bundle: TestBundle, lane: Int) {
        guard !simulatorIds.isEmpty else { return }
        let simulator = simulatorIds[lane % simulatorIds.count]
        for id in appBundleIds { _ = try? Shell.run(["xcrun", "simctl", "terminate", simulator, id]) }
    }

    private func findAppBundleIds(_ workspace: Workspace) -> [String] {
        let products = derivedData(workspace) + "/Build/Products"
        var ids: [String] = []
        guard let enumerator = FileManager.default.enumerator(atPath: products) else { return [] }
        while let path = enumerator.nextObject() as? String {
            if path.hasSuffix(".app") {
                enumerator.skipDescendants()
                if let plist = NSDictionary(contentsOfFile: products + "/" + path + "/Info.plist"), let id = plist["CFBundleIdentifier"] as? String { ids.append(id) }
            }
        }
        return ids
    }
}
