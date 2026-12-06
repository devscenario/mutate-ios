import XCTest
@testable import MutateIOSCore

/// The controller's side of the worker protocol, against a shell script that plays the worker.
final class WorkerClientTests: XCTestCase {
    /// Runs [script] as the worker: it gets the command directory as `$1`.
    private struct ScriptDriver: ProjectDriver {
        let root: String
        let script: String
        var name: String { "fake" }
        func sourceFiles() throws -> [String] { [] }
        func testFiles() throws -> [String] { [] }
        func build(workspace: Workspace, log: String) throws -> Shell.Result { fatalError("not used") }
        func bundles(workspace: Workspace, injected: [String: String]) throws -> [TestBundle] { [] }
        func workerProcess(workspace: Workspace, bundle: TestBundle, environment: [String: String], lane: Int, directory: String) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script, "worker", directory]
            return process
        }
    }

    /// Reports ready, then on the first command marks `A/fast` current, then `A/slow`, and hangs or exits.
    private func client(then ending: String) throws -> (WorkerClient, String) {
        let root = NSTemporaryDirectory() + "mutate-ios-worker-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        let script = """
        cd "$1"; printf '{"pid": %d, "tests": ["A/fast", "A/slow"]}' $$ > ready.json
        while [ ! -f in-0.json ]; do sleep 0.01; done
        printf 'A/fast' > current; sleep 0.2; printf 'A/slow' > current
        \(ending)
        """
        let driver = ScriptDriver(root: root, script: script)
        let client = try WorkerClient(driver: driver, workspace: Workspace(sourceRoot: root), bundle: TestBundle(name: "B", workerTest: "W/testWorker"),
                                      index: 0, environment: [:])
        XCTAssertTrue(client.waitReady(timeoutMs: 5000))
        return (client, client.dir)
    }

    func testAHungTestTimesOutOnItsOwnBudgetNotTheCommands() throws {
        let (client, dir) = try client(then: "exec sleep 60")
        let started = nowMs()
        let outcome = client.run(tests: ["A/fast", "A/slow"], active: 1, probes: false, stopAtFailure: true, timeoutMs: 60_000,
                                 testTimeoutMs: { $0 == "A/slow" ? 500 : 5000 })
        guard case .timedOut(let test) = outcome else { return XCTFail("expected a timeout, got \(outcome)") }
        XCTAssertEqual(test, "A/slow")
        XCTAssertLessThan(nowMs() - started, 5000, "the 60 s command budget was not waited out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir), "a killed worker's folder is removed")
    }

    /// The first process marks `a`, then `b`, and dies; the one that replaces it answers for the tests it is asked.
    func testABaselineCrashFailsOneTestAndRunsTheOthersAgain() throws {
        let root = NSTemporaryDirectory() + "mutate-ios-baseline-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        let script = """
        cd "$1"; flag="$1/../../crashed"
        printf '{"pid": %d, "tests": ["a", "b", "c"]}' $$ > .ready; mv .ready ready.json
        while [ ! -f in-0.json ]; do sleep 0.01; done
        if [ ! -f "$flag" ]; then touch "$flag"; printf 'a' > current; sleep 0.1; printf 'b' > current; exit 3; fi
        out=''
        for t in a b c; do
          if grep -q "\\"$t\\"" in-0.json; then out="$out${out:+,}{\\"id\\":\\"$t\\",\\"status\\":\\"PASSED\\",\\"ms\\":1,\\"hits\\":[0]}"; fi
        done
        printf '{"results":[%s]}' "$out" > .out; mv .out out-0.json
        while [ ! -f in-1.json ]; do sleep 0.05; done
        """
        let runner = MutantRunner(config: RunConfig(root: root), console: Console(color: false), driver: ScriptDriver(root: root, script: script),
                                  workspace: Workspace(sourceRoot: root), bundles: [TestBundle(name: "B", workerTest: "W/testWorker")], sites: 1, slots: 1)
        addTeardownBlock { runner.shutdown() }
        try runner.start()
        let outcomes = runner.baseline()
        XCTAssertEqual(outcomes.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(outcomes.map(\.status), [.passed, .failed, .passed], "only the test that crashed fails; `a` ran before it and is not lost")
        XCTAssertEqual(Set(runner.covering(site: 0)), ["a", "c"])
    }

    func testACrashNamesTheCurrentTestAndCleansUp() throws {
        let (client, dir) = try client(then: "exit 3")
        let outcome = client.run(tests: ["A/fast", "A/slow"], active: 1, probes: false, stopAtFailure: true, timeoutMs: 60_000)
        guard case .crashed(let test) = outcome else { return XCTFail("expected a crash, got \(outcome)") }
        XCTAssertEqual(test, "A/slow")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir), "a crashed worker is killed and its folder removed")
    }
}
