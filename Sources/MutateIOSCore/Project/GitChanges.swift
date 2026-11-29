import Foundation

/// `--since <ref>`: the lines a change touched, committed since the merge base plus the working tree.
enum GitChanges {
    /// Changed lines per path relative to [root]; a file git cannot diff (untracked) counts as wholly changed.
    static func changedLines(since ref: String, root: String) throws -> [String: Set<Int>] {
        let top = try git(["rev-parse", "--show-toplevel"], root).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = try git(["merge-base", ref, "HEAD"], root).trimmingCharacters(in: .whitespacesAndNewlines)
        let diff = try git(["diff", "-U0", "--no-color", "--no-ext-diff", base, "--", "."], root)
        var result = parse(diff: diff, gitTop: top, root: root)
        let untracked = try git(["ls-files", "--others", "--exclude-standard", "--full-name", "--", "."], root)
        for name in untracked.split(separator: "\n") where name.hasSuffix(".swift") {
            let absolute = top + "/" + name
            let count = ((try? String(contentsOfFile: absolute, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).count
            result[absolute.relative(to: root)] = Set(1...max(1, count))
        }
        return result
    }

    static func parse(diff: String, gitTop: String, root: String) -> [String: Set<Int>] {
        var result: [String: Set<Int>] = [:]
        var current: String?
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+++ ") {
                let name = line.dropFirst(4)
                current = name == "/dev/null" ? nil : (gitTop + "/" + name.dropFirst(2)).relative(to: root)
            } else if line.hasPrefix("@@"), let path = current {
                // @@ -a,b +c,d @@
                guard let plus = line.split(separator: " ").first(where: { $0.hasPrefix("+") }) else { continue }
                let parts = plus.dropFirst().split(separator: ",")
                let start = Int(parts[0]) ?? 0
                let count = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
                if count > 0 { result[path, default: []].formUnion(start..<(start + count)) } else { result[path, default: []].formUnion([]) }
            }
        }
        return result
    }

    private static func git(_ args: [String], _ dir: String) throws -> String {
        let result = try Shell.run(["git"] + args, in: dir)
        guard result.succeeded else { throw MutateError.message("git \(args.joined(separator: " ")) failed: \(result.output)") }
        return result.output
    }
}
