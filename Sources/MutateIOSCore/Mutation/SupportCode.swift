import Foundation

/// Code appended to the copies the tool builds. Everything is `fileprivate`, so each file carries its
/// own copy and nothing has to be added to an Xcode target or a package manifest.
///
/// All copies in a process share one block of memory, found through `MUTATE_IOS_STATE` (`pid:address`;
/// the first file to run publishes it): `[active mutant: Int64][probe count: Int64][one byte per probe]`.
/// The worker writes the active mutant there and reads the probes back after each test.
enum SupportCode {
    static let marker = "// mutate-ios: schemata support"

    /// The `#if compiler` split keeps `nonisolated` (needed under default main-actor isolation) away
    /// from compilers that reject it on global functions.
    static let schemata = """

    \(marker) (generated in a temporary copy; never in your sources)
    import Darwin
    nonisolated(unsafe) fileprivate let __mutate_state: UnsafeMutablePointer<Int64> = __mutate_attach()
    #if compiler(>=6.2)
    @inline(__always) nonisolated fileprivate func __mutate_on(_ site: Int, _ id: Int) -> Bool {
        let state = __mutate_state
        if Int64(site) < state[1] { (UnsafeMutableRawPointer(state) + 16 + site).storeBytes(of: 1, as: UInt8.self) }
        return state.pointee == Int64(id)
    }
    @inline(__always) nonisolated fileprivate func __mutate_is(_ id: Int) -> Bool { __mutate_state.pointee == Int64(id) }
    nonisolated fileprivate func __mutate_attach() -> UnsafeMutablePointer<Int64> { __mutate_attach_shared() }
    \(attach(prefix: "nonisolated "))
    #else
    @inline(__always) fileprivate func __mutate_on(_ site: Int, _ id: Int) -> Bool {
        let state = __mutate_state
        if Int64(site) < state[1] { (UnsafeMutableRawPointer(state) + 16 + site).storeBytes(of: 1, as: UInt8.self) }
        return state.pointee == Int64(id)
    }
    @inline(__always) fileprivate func __mutate_is(_ id: Int) -> Bool { __mutate_state.pointee == Int64(id) }
    fileprivate func __mutate_attach() -> UnsafeMutablePointer<Int64> { __mutate_attach_shared() }
    \(attach(prefix: ""))
    #endif
    """

    /// Finds or creates the shared block. Shared by the schemata and the worker code.
    static func attach(prefix: String) -> String {
        """
    \(prefix)fileprivate func __mutate_attach_shared() -> UnsafeMutablePointer<Int64> {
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

        fileprivate final class __MutateWorkerLoop: NSObject, XCTestObservation {
            let dir: String
            var classes: [String: XCTestCase.Type] = [:]
            var ids: [String] = []
            var failure: String?
            let state = __mutate_attach_shared()

            init(dir: String) { self.dir = dir }

            func serve() {
                index(XCTestSuite.default)
                XCTestObservationCenter.shared.addTestObserver(self)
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
                if name.hasPrefix("\(workerClassPrefix)") { return }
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
        #if compiler(>=6.2)
        \(attach(prefix: "nonisolated "))
        #else
        \(attach(prefix: ""))
        #endif
        """
    }
}
