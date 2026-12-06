import Foundation

/// One test result as the worker reports it.
struct WorkerTestResult {
    var id: String
    var status: TestStatus
    var ms: Double
    var message: String?
    var hits: [Int]
}

/// The controller's end of one worker: a test process that serves commands from a directory. Commands
/// are `in-<n>.json`, answers `out-<n>.json`, each written to a temporary name and renamed, so neither side
/// ever reads half a file. Files work the same for a host process and a simulator.
final class WorkerClient {
    enum Outcome {
        case results([WorkerTestResult])
        /// No answer within the budget; the process was killed. [test] is the one it was running, when known.
        case timedOut(test: String?)
        /// The process died; [test] is the one it was running, when known.
        case crashed(test: String?)
    }

    let bundle: TestBundle
    let dir: String
    private let process: Process
    private let driver: ProjectDriver
    private var seq = 0
    private let lane: Int
    private(set) var pid: Int32 = 0
    private(set) var tests: [String] = []
    /// Test classes this process has run, to know when a class pays its first-run cost.
    var warmClasses: Set<String> = []
    /// Keep the command directory and process log after a kill (`--verbose`), to see what the process did.
    var keepDirectory = false

    init(driver: ProjectDriver, workspace: Workspace, bundle: TestBundle, index: Int, environment: [String: String]) throws {
        self.driver = driver
        self.bundle = bundle
        let safeName = bundle.name.replacingOccurrences(of: "/", with: "_").suffix(40)
        dir = workspace.stateDir + "/workers/\(safeName)-\(index)-\(UUID().uuidString.prefix(8))"
        try? FileManager.default.removeItem(atPath: dir)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var env = environment
        env["MUTATE_IOS_WORKER"] = dir
        lane = index
        process = try driver.workerProcess(workspace: workspace, bundle: bundle, environment: env, lane: index, directory: dir)
        let log = FileManager.default.createFile(atPath: dir + "/process.log", contents: nil) ? FileHandle(forWritingAtPath: dir + "/process.log") : nil
        process.standardOutput = log ?? FileHandle.nullDevice
        process.standardError = log ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
    }

    /// Waits for the worker to list its tests.
    func waitReady(timeoutMs: Int) -> Bool {
        let deadline = nowMs() + timeoutMs
        while nowMs() < deadline {
            if let data = FileManager.default.contents(atPath: dir + "/ready.json"),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                pid = Int32(json["pid"] as? Int ?? 0)
                tests = json["tests"] as? [String] ?? []
                return true
            }
            if !process.isRunning { return false }
            usleep(2000)
        }
        return false
    }

    /// The launcher (`xcodebuild`) can outlive the test process it started, so the test process's own
    /// pid decides: a trap in the app under test is a crash at once, not a timeout.
    var isAlive: Bool {
        guard process.isRunning else { return false }
        return pid <= 0 || Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    var logTail: String {
        let text = (try? String(contentsOfFile: dir + "/process.log", encoding: .utf8)) ?? ""
        return String(text.suffix(2000))
    }

    /// Runs [tests]. [timeoutMs] caps the whole command; [testTimeoutMs], when given, caps each test from
    /// the moment the worker marks it current, so a hang in the first of many tests is seen in seconds.
    /// A dead process is killed here too: its launcher would otherwise linger on (an `xcodebuild` writing
    /// a crash report and relaunching the app) beside the worker that replaces it.
    func run(tests: [String], active: Int, probes: Bool, stopAtFailure: Bool, timeoutMs: Int,
             testTimeoutMs: ((String) -> Int)? = nil) -> Outcome {
        let command: [String: Any] = ["cmd": "run", "tests": tests, "active": active, "probes": probes, "stopAtFailure": stopAtFailure]
        guard let answer = send(command, timeoutMs: timeoutMs, testTimeoutMs: testTimeoutMs) else {
            if isAlive { let test = lastTest(of: tests); kill(); return .timedOut(test: test) }
            let test = lastTest(of: tests)
            kill()
            return .crashed(test: test)
        }
        let results = (answer["results"] as? [[String: Any]] ?? []).map { r in
            WorkerTestResult(id: r["id"] as? String ?? "", status: TestStatus(rawValue: r["status"] as? String ?? "") ?? .failed,
                             ms: r["ms"] as? Double ?? 0, message: r["message"] as? String, hits: r["hits"] as? [Int] ?? [])
        }
        for test in tests { warmClasses.insert(TestId.className(test)) }
        return .results(results)
    }

    /// The test a dead process was running, from the marker the worker writes before each test.
    private func lastTest(of tests: [String]) -> String? {
        let current = (try? String(contentsOfFile: dir + "/current", encoding: .utf8)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return current.flatMap { tests.contains($0) ? $0 : nil } ?? (tests.count == 1 ? tests[0] : nil)
    }

    private func send(_ command: [String: Any], timeoutMs: Int, testTimeoutMs: ((String) -> Int)? = nil) -> [String: Any]? {
        let n = seq
        seq += 1
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return nil }
        let tmp = dir + "/.in-\(n).json"
        FileManager.default.createFile(atPath: tmp, contents: data)
        rename(tmp, dir + "/in-\(n).json")
        let out = dir + "/out-\(n).json"
        let deadline = nowMs() + timeoutMs
        var spins = 0
        var watched: (test: String, deadline: Int)?
        var lastMark: Date?
        while nowMs() < deadline {
            if let data = FileManager.default.contents(atPath: out) {
                try? FileManager.default.removeItem(atPath: out)
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
            if !isAlive { return nil }
            spins += 1
            if let testTimeoutMs, spins % 20 == 0 {
                // The worker rewrites `current` before each test; a new date means a new test started.
                let mark = (try? FileManager.default.attributesOfItem(atPath: dir + "/current"))?[.modificationDate] as? Date
                // A marker read between its creation and its write is empty: it names no test, so it is read again.
                if let mark, mark != lastMark,
                   let test = (try? String(contentsOfFile: dir + "/current", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), !test.isEmpty {
                    lastMark = mark
                    watched = (test, nowMs() + testTimeoutMs(test))
                }
                if let watched, nowMs() > watched.deadline { return nil }
            }
            usleep(spins < 200 ? 100 : 1000)
        }
        return nil
    }

    func stop() {
        guard process.isRunning else { return }
        _ = send(["cmd": "exit"], timeoutMs: 3000)
        let deadline = nowMs() + 5000
        while process.isRunning && nowMs() < deadline { usleep(10_000) }
        if process.isRunning { kill() }
        try? FileManager.default.removeItem(atPath: dir)
    }

    func kill() {
        if pid > 0 { Darwin.kill(pid, SIGKILL) }
        if process.isRunning { process.terminate() }
        let deadline = nowMs() + 10_000
        while process.isRunning && nowMs() < deadline { usleep(10_000) }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        driver.cleanUpAfterKill(bundle: bundle, lane: lane)
        if !keepDirectory { try? FileManager.default.removeItem(atPath: dir) }
    }
}
