import Foundation

/// The workers of a run. One slot per parallel lane; a slot holds one warm worker per test bundle,
/// started on first use and replaced after a hang, a crash or a tainted kill.
final class MutantRunner {
    final class Slot {
        let index: Int
        var clients: [String: WorkerClient] = [:]
        init(index: Int) { self.index = index }
    }

    let config: RunConfig
    let console: Console
    let driver: ProjectDriver
    let workspace: Workspace
    let bundles: [TestBundle]
    let sites: Int
    /// Whether any test file imports `Testing`; when none does, workers skip Swift Testing altogether.
    var swiftTesting = true
    private let slots: [Slot]
    private let lock = NSLock()

    private(set) var allTests: [String] = []
    private var bundleOfTest: [String: TestBundle] = [:]
    private var durations: [String: Double] = [:]
    private var passing: Set<String> = []
    private var coveringBySite: [Int: [String]] = [:]
    /// Tests that killed a mutant in a file: tried first for the file's next mutants.
    private var killersByFile: [String: [String]] = [:]
    /// Every probe site of each file, to find the tests that exercise a file.
    private var sitesByFile: [String: Set<Int>] = [:]

    init(config: RunConfig, console: Console, driver: ProjectDriver, workspace: Workspace, bundles: [TestBundle], sites: Int, slots: Int) {
        self.config = config
        self.console = console
        self.driver = driver
        self.workspace = workspace
        self.bundles = bundles
        self.sites = sites
        self.slots = (0..<max(1, slots)).map(Slot.init)
    }

    var slotCount: Int { slots.count }

    private var readyTimeoutMs: Int { config.isXcode ? 600_000 : 120_000 }
    /// A baseline test's limit: no earlier timing exists yet to scale from.
    static let baselineTestTimeoutMs = 60_000

    func start() throws {
        // Folders of workers from an earlier run that was stopped: their result bundles add up to gigabytes.
        if !config.verbose { try? FileManager.default.removeItem(atPath: workspace.stateDir + "/workers") }
        var errors: [Error] = []
        DispatchQueue.concurrentPerform(iterations: slots.count) { i in
            for bundle in bundles {
                do { _ = try client(slots[i], bundle) } catch { lock.lock(); errors.append(error); lock.unlock() }
            }
        }
        if let error = errors.first { throw error }
        for bundle in bundles {
            for test in slots[0].clients[bundle.name]?.tests ?? [] where bundleOfTest[test] == nil {
                bundleOfTest[test] = bundle
                allTests.append(test)
            }
        }
    }

    private func client(_ slot: Slot, _ bundle: TestBundle, active: Int? = nil) throws -> WorkerClient {
        if active == nil, let existing = slot.clients[bundle.name], existing.isAlive { return existing }
        do { return try startClient(slot, bundle, active: active) } catch {
            // A test session can fail to bootstrap for reasons of its own (a simulator still settling): once more.
            console.debug("worker start failed, retrying: \(error)")
            return try startClient(slot, bundle, active: active)
        }
    }

    private func startClient(_ slot: Slot, _ bundle: TestBundle, active: Int?) throws -> WorkerClient {
        var env = ["MUTATE_IOS_SITES": String(sites), "MUTATE_IOS_SWIFT_TESTING": swiftTesting ? "1" : "0"]
        if let active { env["MUTATE_IOS_ACTIVE"] = String(active) }
        let client = try WorkerClient(driver: driver, workspace: workspace, bundle: bundle, index: slot.index, environment: env)
        client.keepDirectory = config.verbose
        guard client.waitReady(timeoutMs: readyTimeoutMs) else {
            let tail = client.logTail
            client.kill()
            throw MutateError.message("the worker for \(bundle.name) did not start:\n\(tail)")
        }
        if active == nil { slot.clients[bundle.name] = client }
        return client
    }

    func shutdown() {
        for slot in slots { for client in slot.clients.values { client.stop() } }
    }

    // MARK: - Baseline

    /// Runs every test once with probes on, split by class across the slots.
    func baseline() -> [TestOutcome] {
        var outcomes: [TestOutcome] = []
        var shares = Array(repeating: [String](), count: slots.count)
        let classes = Dictionary(grouping: allTests, by: TestId.className)
        for (i, cls) in classes.keys.sorted().enumerated() { shares[i % slots.count] += classes[cls]! }
        DispatchQueue.concurrentPerform(iterations: slots.count) { i in
            let results = baselineShare(slots[i], shares[i])
            lock.lock()
            outcomes += results.map { TestOutcome(id: $0.id, status: $0.status, durationMs: $0.ms, message: $0.message) }
            for r in results {
                durations[r.id] = r.ms
                if r.status == .passed {
                    passing.insert(r.id)
                    for site in r.hits { coveringBySite[site, default: []].append(r.id) }
                }
            }
            lock.unlock()
        }
        return outcomes.sorted { $0.id < $1.id }
    }

    private func baselineShare(_ slot: Slot, _ tests: [String]) -> [WorkerTestResult] {
        var results: [WorkerTestResult] = []
        var remaining = tests
        for bundle in bundles {
            var queue = remaining.filter { bundleOfTest[$0] == bundle }
            remaining.removeAll { bundleOfTest[$0] == bundle }
            while !queue.isEmpty {
                guard let worker = try? client(slot, bundle) else {
                    results += queue.map { WorkerTestResult(id: $0, status: .failed, ms: 0, message: "worker did not start", hits: []) }
                    break
                }
                // A test that hangs in the baseline (a deadlock, a wait that never ends) fails on its own and the
                // rest go on in a fresh process; the whole share once waited 30 minutes and failed with it.
                switch worker.run(tests: queue, active: 0, probes: true, stopAtFailure: false, timeoutMs: 1_800_000,
                                  testTimeoutMs: { _ in Self.baselineTestTimeoutMs }) {
                case .results(let done):
                    results += done
                    queue.removeFirst(min(done.count, queue.count))
                    if done.isEmpty { queue.removeAll() }
                case .crashed(let test):
                    // Results reach the controller only when a command ends, so the tests that ran before
                    // the one that crashed have none yet: only that one leaves the queue, the rest run again.
                    let index = test.flatMap { queue.firstIndex(of: $0) } ?? 0
                    results.append(WorkerTestResult(id: queue[index], status: .failed, ms: 0, message: "the test process crashed", hits: []))
                    queue.remove(at: index)
                case .timedOut(let test):
                    guard let index = test.flatMap({ queue.firstIndex(of: $0) }) else {
                        results += queue.map { WorkerTestResult(id: $0, status: .failed, ms: 0, message: "baseline timed out", hits: []) }
                        queue.removeAll()
                        break
                    }
                    results.append(WorkerTestResult(id: queue[index], status: .failed, ms: 0,
                                                    message: "still running after \(Format.duration(Self.baselineTestTimeoutMs))", hits: []))
                    queue.remove(at: index)
                }
            }
        }
        return results
    }

    func covering(site: Int) -> [String] { coveringBySite[site] ?? [] }

    func register(_ mutants: [Mutant]) {
        for mutant in mutants { sitesByFile[mutant.file, default: []].insert(mutant.site) }
    }

    /// The passing tests that reach any site of [file].
    private func testsReaching(_ file: String) -> [String] {
        var tests = Set<String>()
        for site in sitesByFile[file] ?? [] { tests.formUnion(coveringBySite[site] ?? []) }
        return tests.sorted()
    }

    // MARK: - Mutants

    func runMutants(_ results: inout [MutantResult], indices: [Int]) {
        var next = 0
        var done = 0
        var lastReport = nowMs()
        let started = nowMs()
        var shared = results
        DispatchQueue.concurrentPerform(iterations: slots.count) { s in
            while true {
                lock.lock()
                guard next < indices.count else { lock.unlock(); return }
                let index = indices[next]
                next += 1
                let input = shared[index]
                lock.unlock()
                let output = execute(input, slot: slots[s])
                lock.lock()
                shared[index] = output
                done += 1
                if output.status == .killed, let killer = output.killedBy.first, !(killersByFile[output.mutant.file]?.contains(killer) ?? false) {
                    killersByFile[output.mutant.file, default: []].append(killer)
                }
                if nowMs() - lastReport > 3000 || done == indices.count {
                    lastReport = nowMs()
                    let score = Score.of(indices.prefix(next).map { shared[$0] }.filter { $0.message != Planner.pending })
                    let elapsed = nowMs() - started
                    let eta = done > 0 ? elapsed * (indices.count - done) / done : 0
                    console.info("\(Format.bar(Double(done * 100 / max(1, indices.count)))) \(done)/\(indices.count)  " +
                        console.green("✓ \(score.killed + score.timeout)") + " " + console.red("✗ \(score.survived)") +
                        console.gray("  \(Format.duration(elapsed))" + (done < indices.count ? " · ~\(Format.duration(eta)) left" : "")))
                }
                lock.unlock()
            }
        }
        results = shared
    }

    /// Covering tests, previous killers in the same file first, then fastest first.
    private func ordered(_ tests: [String], file: String) -> [String] {
        lock.lock()
        let killers = killersByFile[file] ?? []
        lock.unlock()
        return tests.sorted { a, b in
            let ka = killers.firstIndex(of: a) ?? Int.max, kb = killers.firstIndex(of: b) ?? Int.max
            if ka != kb { return ka < kb }
            return (durations[a] ?? 0, a) < (durations[b] ?? 0, b)
        }
    }

    private func execute(_ input: MutantResult, slot: Slot) -> MutantResult {
        let started = nowMs()
        var result = judge(input, slot: slot)
        result.durationMs = nowMs() - started
        return result
    }

    private func judge(_ input: MutantResult, slot: Slot) -> MutantResult {
        var result = input
        result.message = nil
        let mutant = input.mutant
        var tests = ordered(input.coveredBy, file: mutant.file)
        if mutant.isStatic {
            // Evaluated once per process, so probes name only the first test that touched it: run, in a
            // process started with the mutant active, the tests that reach any code of the same file, or
            // every passing test when none does.
            let reaching = testsReaching(mutant.file)
            let extra = reaching.isEmpty ? passing.sorted() : reaching
            tests += ordered(extra.filter { !tests.contains($0) }, file: mutant.file)
        }
        let budget = Int(config.timeoutFactor * tests.reduce(0) { $0 + (durations[$1] ?? 0) }) + config.timeoutConstantMs
        for bundle in bundles {
            let group = tests.filter { bundleOfTest[$0] == bundle }
            guard !group.isEmpty else { continue }
            let verdict = mutant.isStatic ? runStatic(mutant, group, bundle, slot, budget) : runSwitched(mutant, group, bundle, slot, budget, retry: true)
            result.testsRun += verdict.testsRun
            result.status = verdict.status
            result.killedBy = verdict.killer.map { [$0] } ?? []
            result.message = verdict.message
            if verdict.status != .survived { return result }
        }
        return result
    }

    struct Verdict {
        var status: MutantStatus
        var killer: String?
        var message: String?
        var testsRun: Int
    }

    private func runSwitched(_ mutant: Mutant, _ tests: [String], _ bundle: TestBundle, _ slot: Slot, _ budget: Int, retry: Bool) -> Verdict {
        guard let worker = try? client(slot, bundle) else { return Verdict(status: .runError, message: "worker did not start", testsRun: 0) }
        // A process that has not run these classes yet pays their first-run costs inside the budget.
        let cold = tests.contains { !worker.warmClasses.contains(TestId.className($0)) }
        let budget = budget + (cold ? config.timeoutConstantMs : 0)
        let warm = worker.warmClasses
        let testBudget = { (test: String) in self.testBudgetMs(test, warm: warm) }
        switch worker.run(tests: tests, active: mutant.id, probes: false, stopAtFailure: true, timeoutMs: budget, testTimeoutMs: testBudget) {
        case .timedOut(let test):
            return Verdict(status: .timeout, killer: test, message: "\(test ?? "a test") ran past its time budget", testsRun: tests.count)
        case .crashed(let test):
            return Verdict(status: .killed, killer: test, message: "the test process crashed", testsRun: 1)
        case .results(let results):
            guard let failed = results.first(where: { $0.status == .failed }) else {
                return Verdict(status: .survived, testsRun: results.count)
            }
            guard config.confirmKills, retry else {
                return Verdict(status: .killed, killer: failed.id, message: failed.message, testsRun: results.count)
            }
            // A kill counts only if the test passes again without the mutant; otherwise the process was
            // left broken by an earlier mutant: replace it and judge again on a fresh one.
            if case .results(let check) = worker.run(tests: [failed.id], active: 0, probes: false, stopAtFailure: true, timeoutMs: budget),
               check.first?.status == .passed {
                return Verdict(status: .killed, killer: failed.id, message: failed.message, testsRun: results.count + 1)
            }
            console.debug("tainted worker after mutant \(mutant.id); retrying on a fresh one")
            worker.kill()
            return runSwitched(mutant, tests, bundle, slot, budget, retry: false)
        }
    }

    /// One test's budget: [RunConfig.timeoutFactor] × its baseline time + the constant, plus the constant
    /// again when the process has not run the test's class yet (first-run costs).
    private func testBudgetMs(_ test: String, warm: Set<String>) -> Int {
        lock.lock()
        let baseline = durations[test] ?? 0
        lock.unlock()
        let cold = !warm.contains(TestId.className(test))
        return Int(config.timeoutFactor * baseline) + config.timeoutConstantMs + (cold ? config.timeoutConstantMs : 0)
    }

    private func runStatic(_ mutant: Mutant, _ tests: [String], _ bundle: TestBundle, _ slot: Slot, _ budget: Int) -> Verdict {
        guard let worker = try? client(slot, bundle, active: mutant.id) else { return Verdict(status: .runError, message: "worker did not start", testsRun: 0) }
        defer { worker.kill() }
        switch worker.run(tests: tests, active: mutant.id, probes: false, stopAtFailure: true, timeoutMs: budget) {
        case .timedOut(let test): return Verdict(status: .timeout, killer: test, message: "no answer within \(Format.duration(budget))", testsRun: tests.count)
        case .crashed(let test): return Verdict(status: .killed, killer: test, message: "the test process crashed", testsRun: 1)
        case .results(let results):
            if let failed = results.first(where: { $0.status == .failed }) {
                return Verdict(status: .killed, killer: failed.id, message: failed.message, testsRun: results.count)
            }
            return Verdict(status: .survived, testsRun: results.count)
        }
    }
}
