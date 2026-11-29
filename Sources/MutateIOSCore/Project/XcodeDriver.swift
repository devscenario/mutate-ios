import Foundation

/// An Xcode project or workspace scheme on an iOS simulator: one `build-for-testing` of the schemata
/// copy, then `test-without-building` processes that each run one worker for the life of the run.
final class XcodeDriver: ProjectDriver {
    let root: String
    let container: String
    let scheme: String
    private(set) var destination: String
    private var simulatorId: String?
    private var appBundleIds: [String] = []

    init(root: String, container: String, scheme: String, destination: String?) {
        self.root = root
        self.container = container
        self.scheme = scheme
        self.destination = destination ?? ""
    }

    var name: String { scheme }

    private var containerFlag: [String] {
        [container.hasSuffix(".xcworkspace") ? "-workspace" : "-project", container]
    }

    func derivedData(_ workspace: Workspace) -> String { workspace.stateDir + "/DerivedData" }

    func prepare(console: Console) throws {
        if destination.isEmpty {
            let json = try Shell.run(["xcrun", "simctl", "list", "devices", "available", "-j"]).output
            guard let data = json.data(using: .utf8),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let runtimes = root["devices"] as? [String: [[String: Any]]] else { throw MutateError.message("cannot list simulators") }
            let iPhones = runtimes.filter { $0.key.contains("iOS") }.sorted { $0.key > $1.key }.flatMap { $0.value }
                .filter { ($0["name"] as? String)?.hasPrefix("iPhone") == true }
            guard let device = iPhones.first(where: { $0["state"] as? String == "Booted" }) ?? iPhones.first,
                  let udid = device["udid"] as? String else { throw MutateError.message("no iPhone simulator available; pass --destination") }
            simulatorId = udid
            destination = "platform=iOS Simulator,id=\(udid)"
            console.info("Simulator: \(device["name"] as? String ?? udid)")
        } else if let range = destination.range(of: "id=") {
            simulatorId = String(destination[range.upperBound...].prefix { $0 != "," })
        }
        if let simulatorId {
            _ = try? Shell.run(["xcrun", "simctl", "boot", simulatorId])
            _ = try? Shell.run(["xcrun", "simctl", "bootstatus", simulatorId, "-b"])
        }
    }

    func sourceFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root).filter { !ProjectFiles.isTestSource(ProjectFiles.read(root, $0)) }
    }

    func testFiles() throws -> [String] {
        ProjectFiles.swiftFiles(under: root).filter { ProjectFiles.isUnitTestFile(ProjectFiles.read(root, $0)) }
    }

    func build(workspace: Workspace, log: String) throws -> Shell.Result {
        let relativeContainer = container.relative(to: root)
        return try Shell.run(
            ["xcodebuild", "build-for-testing"] + [containerFlag[0], workspace.work(relativeContainer)] +
                ["-scheme", scheme, "-destination", destination, "-derivedDataPath", derivedData(workspace),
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
        appBundleIds = findAppBundleIds(workspace)
        // An instance left by an earlier run can be killed under a new test session while it bootstraps.
        if let simulatorId { for id in appBundleIds { _ = try? Shell.run(["xcrun", "simctl", "terminate", simulatorId, id]) } }
        return result.sorted { $0.name < $1.name }
    }

    private func xctestrun(_ workspace: Workspace) throws -> String {
        let products = derivedData(workspace) + "/Build/Products"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: products)) ?? []).filter { $0.hasSuffix(".xctestrun") }.sorted()
        guard let file = files.last else { throw MutateError.message("no .xctestrun in \(products)") }
        return products + "/" + file
    }

    func workerProcess(workspace: Workspace, bundle: TestBundle, environment: [String: String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcodebuild", "test-without-building", "-xctestrun", try xctestrun(workspace), "-destination", destination,
                             "-only-testing:\(bundle.name)/\(bundle.workerTest)", "-test-timeouts-enabled", "NO"]
        var env: [String: String] = [:]
        for (key, value) in environment { env["TEST_RUNNER_" + key] = value; env[key] = value }
        process.environment = Shell.mergedEnvironment(env)
        process.currentDirectoryURL = URL(fileURLWithPath: workspace.workRoot)
        return process
    }

    func cleanUpAfterKill(bundle: TestBundle) {
        guard let simulatorId else { return }
        for id in appBundleIds { _ = try? Shell.run(["xcrun", "simctl", "terminate", simulatorId, id]) }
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
