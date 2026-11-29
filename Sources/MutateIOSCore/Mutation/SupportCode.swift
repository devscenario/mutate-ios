import Foundation

/// Code appended to the copies the tool builds. Each file carries its own helpers, so nothing has to be
/// added to an Xcode target or a package manifest.
///
/// All copies in a process share one block of memory, found through `MUTATE_IOS_STATE` (`pid:address`;
/// the first file to run publishes it): `[active mutant: Int64][probe count: Int64][one byte per probe]`.
/// The worker writes the active mutant there and reads the probes back after each test.
enum SupportCode {
    static let marker = "// mutate-ios: schemata support"

    /// The helpers of one rewritten file. Their names carry [suffix] (unique per file) and they are
    /// `@usableFromInline internal`, so `@inlinable` code may call them and files never clash. The
    /// `#if compiler` split keeps `nonisolated` (needed under default main-actor isolation) away from
    /// compilers that reject it on global functions.
    static func schemata(suffix s: String) -> String {
        func helpers(_ iso: String) -> String {
            """
            @usableFromInline @inline(__always) \(iso)internal func __mutate_on_\(s)(_ site: Int, _ id: Int) -> Bool {
                let state = __mutate_state_\(s)
                if Int64(site) < state[1] { (UnsafeMutableRawPointer(state) + 16 + site).storeBytes(of: 1, as: UInt8.self) }
                return state.pointee == Int64(id)
            }
            @usableFromInline @inline(__always) \(iso)internal func __mutate_is_\(s)(_ id: Int) -> Bool { __mutate_state_\(s).pointee == Int64(id) }
            \(attach(prefix: iso, name: "__mutate_attach_\(s)", access: "internal"))
            """
        }
        return """

        \(marker) (generated in a temporary copy; never in your sources)
        import Darwin
        @usableFromInline nonisolated(unsafe) internal let __mutate_state_\(s): UnsafeMutablePointer<Int64> = __mutate_attach_\(s)()
        #if compiler(>=6.2)
        \(helpers("nonisolated "))
        #else
        \(helpers(""))
        #endif
        """
    }

    /// Finds or creates the shared block. Shared by the schemata and the worker code.
    static func attach(prefix: String, name: String = "__mutate_attach_shared", access: String = "fileprivate") -> String {
        """
    \(prefix)\(access) func \(name)() -> UnsafeMutablePointer<Int64> {
        func lookup() -> UnsafeMutablePointer<Int64>? {
            guard let raw = getenv("MUTATE_IOS_STATE") else { return nil }
            let parts = String(cString: raw).split(separator: ":")
            guard parts.count == 2, Int32(parts[0]) == getpid(), let address = UInt(parts[1]) else { return nil }
            return UnsafeMutablePointer<Int64>(bitPattern: address)
        }
        if let found = lookup() { return found }
        let probes = getenv("MUTATE_IOS_SITES").flatMap { Int(String(cString: $0)) } ?? 65536
        let block = UnsafeMutableRawPointer.allocate(byteCount: 16 + probes, alignment: 8)
        block.initializeMemory(as: UInt8.self, repeating: 0, count: 16 + probes)
        let state = block.assumingMemoryBound(to: Int64.self)
        state[0] = getenv("MUTATE_IOS_ACTIVE").flatMap { Int64(String(cString: $0)) } ?? 0
        state[1] = Int64(probes)
        setenv("MUTATE_IOS_STATE", "\\(getpid()):\\(UInt(bitPattern: block))", 1)
        return lookup() ?? state
    }
    """
    }

    /// The C helpers prepended to a rewritten Objective-C or C file: the same shared block and the same
    /// `pid:address` handshake as the Swift helpers, so both languages switch together.
    static func cSchemata(suffix s: String) -> String {
        """
        \(marker) (generated in a temporary copy; never in your sources)
        #include <stdint.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <unistd.h>
        static int64_t *__mutate_state_\(s);
        __attribute__((unused)) static int64_t *__mutate_attach_\(s)(void) {
            const char *raw = getenv("MUTATE_IOS_STATE");
            int pid = 0; unsigned long address = 0;
            if (raw && sscanf(raw, "%d:%lu", &pid, &address) == 2 && pid == getpid() && address) return (int64_t *)address;
            const char *sites = getenv("MUTATE_IOS_SITES");
            long probes = sites ? atol(sites) : 65536;
            int64_t *state = calloc(1, 16 + (size_t)probes);
            const char *active = getenv("MUTATE_IOS_ACTIVE");
            state[0] = active ? atoll(active) : 0;
            state[1] = probes;
            char value[64];
            snprintf(value, sizeof value, "%d:%lu", getpid(), (unsigned long)state);
            setenv("MUTATE_IOS_STATE", value, 1);
            return state;
        }
        __attribute__((unused)) static inline int __mutate_on_\(s)(long site, long id) {
            if (!__mutate_state_\(s)) __mutate_state_\(s) = __mutate_attach_\(s)();
            if (site < __mutate_state_\(s)[1]) ((unsigned char *)__mutate_state_\(s))[16 + site] = 1;
            return __mutate_state_\(s)[0] == id;
        }
        __attribute__((unused)) static inline int __mutate_is_\(s)(long id) {
            if (!__mutate_state_\(s)) __mutate_state_\(s) = __mutate_attach_\(s)();
            return __mutate_state_\(s)[0] == id;
        }
        #line 1

        """
    }

    static let workerClassPrefix = "__MutateIOSWorker_"

    /// The worker: a test that, when `MUTATE_IOS_WORKER` names a directory, serves commands from it
    /// for the life of the process, running other tests of the bundle in place. Elsewhere it does nothing.
    static func worker(index: Int) -> String {
        """

        \(marker) (worker, generated in a temporary copy)
        import Foundation
        import XCTest

        final class \(workerClassPrefix)\(index): XCTestCase {
            func testWorker() throws {
                guard let dir = ProcessInfo.processInfo.environment["MUTATE_IOS_WORKER"] else { return }
                __MutateWorkerLoop(dir: dir).serve()
            }
        }

        fileprivate final class __MutateWarmUp: XCTestCase {
            func testFirstFailure() {
                if ProcessInfo.processInfo.environment["MUTATE_IOS_WORKER"] != nil { XCTFail("mutate-ios worker warm-up") }
            }
        }

        fileprivate final class __MutateWorkerLoop: NSObject, XCTestObservation {
            let dir: String
            var classes: [String: XCTestCase.Type] = [:]
            var ids: [String] = []
            var failure: String?
            let state = __mutate_attach_shared()

            init(dir: String) { self.dir = dir }

            /// Swift Testing in the same process, when the bundle has `@Test` functions.
            let swiftTesting = __MutateSwiftTesting()

            func serve() {
                index(XCTestSuite.default)
                if let swiftTesting {
                    swiftTesting.index()
                    ids += swiftTesting.order
                }
                XCTestObservationCenter.shared.addTestObserver(self)
                // The first failure in a process is slow (XCTest captures and symbolicates the call stack):
                // pay it here, not in the first mutant's time budget.
                for test in XCTestSuite(forTestCaseClass: __MutateWarmUp.self).tests { test.run() }
                write(["pid": Int(getpid()), "tests": ids], to: "ready.json")
                var seq = 0
                var idle = 0
                while true {
                    let path = dir + "/in-\\(seq).json"
                    guard let data = FileManager.default.contents(atPath: path),
                          let cmd = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        usleep(300)
                        idle += 1
                        if idle > 2_000_000 || !FileManager.default.fileExists(atPath: dir) { return }
                        continue
                    }
                    idle = 0
                    try? FileManager.default.removeItem(atPath: path)
                    if cmd["cmd"] as? String == "exit" { write(["ok": true], to: "out-\\(seq).json"); return }
                    write(["results": run(cmd)], to: "out-\\(seq).json")
                    seq += 1
                }
            }

            func run(_ cmd: [String: Any]) -> [[String: Any]] {
                let tests = cmd["tests"] as? [String] ?? []
                let probes = cmd["probes"] as? Bool ?? false
                let stop = cmd["stopAtFailure"] as? Bool ?? true
                state[0] = Int64(cmd["active"] as? Int ?? 0)
                defer { state[0] = 0 }
                let count = Int(state[1])
                let bytes = UnsafeMutableRawPointer(state) + 16
                var results: [[String: Any]] = []
                for id in tests {
                    if probes { bytes.initializeMemory(as: UInt8.self, repeating: 0, count: count) }
                    // Read by the controller only when this process dies mid-test (a trap is a kill).
                    FileManager.default.createFile(atPath: dir + "/current", contents: Data(id.utf8))
                    let started = DispatchTime.now().uptimeNanoseconds
                    let (status, message) = runTest(id)
                    var result: [String: Any] = ["id": id, "status": status, "ms": Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6]
                    if let message { result["message"] = message }
                    if probes {
                        var hits: [Int] = []
                        for site in 0..<count where bytes.load(fromByteOffset: site, as: UInt8.self) != 0 { hits.append(site) }
                        result["hits"] = hits
                    }
                    results.append(result)
                    if stop && status == "FAILED" { break }
                }
                return results
            }

            func runTest(_ id: String) -> (String, String?) {
                if let swiftTesting, swiftTesting.ids[id] != nil { return swiftTesting.run(id) }
                let parts = id.split(separator: "/")
                guard parts.count == 2, let cls = classes[String(parts[0])] else { return ("FAILED", "unknown test \\(id)") }
                let suite = XCTestSuite(forTestCaseClass: cls)
                guard let test = suite.tests.first(where: { Self.method(of: $0) == String(parts[1]) }) else { return ("FAILED", "unknown test \\(id)") }
                failure = nil
                test.run()
                guard let run = test.testRun else { return ("FAILED", "did not run") }
                if run.hasBeenSkipped { return ("SKIPPED", nil) }
                return run.hasSucceeded ? ("PASSED", nil) : ("FAILED", failure ?? "failed")
            }

            func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) {
                if failure == nil { failure = issue.compactDescription }
            }

            func index(_ test: XCTest) {
                if let suite = test as? XCTestSuite { suite.tests.forEach(index); return }
                guard let testCase = test as? XCTestCase else { return }
                let cls = type(of: testCase)
                let name = String(describing: cls)
                if name.hasPrefix("__Mutate") { return }
                classes[name] = cls
                ids.append("\\(name)/\\(Self.method(of: test))")
            }

            static func method(of test: XCTest) -> String {
                // "-[Class method]" on Apple platforms.
                let name = test.name
                guard let space = name.lastIndex(of: " ") else { return name }
                return String(name[name.index(after: space)...].dropLast(name.hasSuffix("]") ? 1 : 0))
            }

            func write(_ object: [String: Any], to name: String) {
                guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
                let tmp = dir + "/." + name
                FileManager.default.createFile(atPath: tmp, contents: data)
                rename(tmp, dir + "/" + name)
            }
        }
        \(swiftTestingRunner)
        #if compiler(>=6.2)
        \(attach(prefix: "nonisolated "))
        #else
        \(attach(prefix: ""))
        #endif
        """
    }

    /// Runs Swift Testing (`@Test`) functions in the worker's process through the library's JSON ABI
    /// entry point (`swt_abiv0_getEntryPoint`), found with `dlsym`, so the file never imports `Testing`.
    /// One test per call, serially, while this thread spins its run loop so main-actor tests can run.
    static let swiftTestingRunner = """
    fileprivate final class __MutateSwiftTesting: @unchecked Sendable {
        typealias EntryPoint = @convention(thin) @Sendable (UnsafeRawBufferPointer?, @escaping @Sendable (UnsafeRawBufferPointer) -> Void) async throws -> Bool
        let entry: EntryPoint
        /// mutate-ios test id (`Module.Suite/name()`) → Swift Testing test id.
        var ids: [String: String] = [:]
        var order: [String] = []

        init?() {
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swt_abiv0_getEntryPoint") else { return nil }
            let get = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeRawPointer).self)
            entry = unsafeBitCast(get(), to: EntryPoint.self)
        }

        func call(_ configuration: [String: Any]) -> [[String: Any]] {
            final class Sink: @unchecked Sendable {
                let lock = NSLock()
                var records: [[String: Any]] = []
                var done = false
            }
            let sink = Sink()
            let data = (try? JSONSerialization.data(withJSONObject: configuration)) ?? Data("{}".utf8)
            let entry = self.entry
            Task.detached {
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: data.count, alignment: 1)
                data.copyBytes(to: buffer)
                defer { buffer.deallocate() }
                _ = try? await entry(UnsafeRawBufferPointer(buffer)) { record in
                    guard let object = try? JSONSerialization.jsonObject(with: Data(record)) as? [String: Any] else { return }
                    sink.lock.withLock { sink.records.append(object) }
                }
                sink.lock.withLock { sink.done = true }
            }
            while true {
                if sink.lock.withLock({ sink.done }) { return sink.lock.withLock { sink.records } }
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
            }
        }

        func index() {
            for record in call(["listTests": true]) {
                guard record["kind"] as? String == "test", let payload = record["payload"] as? [String: Any],
                      payload["kind"] as? String == "function", let id = payload["id"] as? String else { continue }
                var short = Self.shortId(id)
                if ids[short] != nil { short += "@" + (id.split(separator: "/").last.map(String.init) ?? id) }
                ids[short] = id
                order.append(short)
            }
        }

        /// `Module.Suite/name()/File.swift:3:4` → `Module.Suite/name()`; `Module.name()/…` → `Module/name()`.
        static func shortId(_ id: String) -> String {
            var parts = id.split(separator: "/").map(String.init)
            if parts.count > 1, parts.last!.contains(".swift:") { parts.removeLast() }
            if parts.count == 1, let paren = parts[0].firstIndex(of: "("), let dot = parts[0][..<paren].lastIndex(of: ".") {
                return String(parts[0][..<dot]) + "/" + String(parts[0][parts[0].index(after: dot)...])
            }
            return parts.joined(separator: "/")
        }

        func run(_ short: String) -> (String, String?) {
            guard let id = ids[short] else { return ("FAILED", "unknown test \\(short)") }
            var status = "FAILED", message: String? = "did not run"
            var failed = false
            for record in call(["filter": [NSRegularExpression.escapedPattern(for: id)], "parallel": false]) {
                guard record["kind"] as? String == "event", let event = record["payload"] as? [String: Any] else { continue }
                switch event["kind"] as? String {
                case "issueRecorded":
                    let issue = event["issue"] as? [String: Any] ?? [:]
                    if issue["isFailure"] as? Bool ?? true, !(issue["isKnown"] as? Bool ?? false), !failed {
                        failed = true
                        message = (event["messages"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.first ?? "issue recorded"
                    }
                case "testSkipped" where event["testID"] as? String == id:
                    return ("SKIPPED", nil)
                case "testEnded" where event["testID"] as? String == id:
                    status = failed ? "FAILED" : "PASSED"
                    if !failed { message = nil }
                default:
                    break
                }
            }
            return (status, message)
        }
    }
    """
}
