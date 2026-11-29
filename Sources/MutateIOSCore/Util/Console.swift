import Foundation

/// Progress and summary output. Colour only on a terminal, never in CI logs that do not render it.
public final class Console: @unchecked Sendable {
    let color: Bool
    let verbose: Bool
    private let startedAt = nowMs()
    private let lock = NSLock()

    public init(color: Bool = isatty(STDOUT_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil, verbose: Bool = false) {
        self.color = color
        self.verbose = verbose
    }

    func print(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        FileHandle.standardOutput.write((text + "\n").data(using: .utf8)!)
    }

    func phase(_ name: String) { print(bold("▸ \(name)") + gray("  +\(Format.duration(nowMs() - startedAt))")) }
    func info(_ text: String) { print("  \(text)") }
    func warn(_ text: String) { print("  " + yellow("⚠ \(text)")) }
    func debug(_ text: String) { if verbose { print("  " + gray(text)) } }

    func paint(_ code: String, _ text: String) -> String { color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }
    func bold(_ t: String) -> String { paint("1", t) }
    func gray(_ t: String) -> String { paint("90", t) }
    func red(_ t: String) -> String { paint("31", t) }
    func green(_ t: String) -> String { paint("32", t) }
    func yellow(_ t: String) -> String { paint("33", t) }
    func blue(_ t: String) -> String { paint("34", t) }
    func magenta(_ t: String) -> String { paint("35", t) }
    func cyan(_ t: String) -> String { paint("36", t) }
}

enum Format {
    static func duration(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        let s = Double(ms) / 1000
        if s < 60 { return String(format: "%.1f s", s) }
        let m = Int(s) / 60
        return "\(m) min \(Int(s) % 60) s"
    }

    static func percent(_ p: Double?) -> String { p.map { String(format: "%.1f %%", $0) } ?? "n/a" }

    static func bar(_ p: Double?, width: Int = 20) -> String {
        let filled = Int(((p ?? 0) / 100 * Double(width)).rounded())
        return String(repeating: "█", count: filled) + String(repeating: "░", count: max(0, width - filled))
    }
}
