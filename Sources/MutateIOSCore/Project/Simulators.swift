import Foundation

/// The simulators an Xcode run uses: the chosen one, plus, for `--workers N`, devices of the same type and
/// runtime named "mutate-ios worker 2…N". They are created on first use and kept for later runs (a booted
/// simulator cannot be cloned, and a fresh device boots in well under a minute); remove them with
/// `xcrun simctl delete "mutate-ios worker 2"`.
struct Simulator {
    var udid: String
    var name: String
    var runtime: String
    var deviceType: String
    var booted: Bool
}

enum Simulators {
    static let workerPrefix = "mutate-ios worker "

    static func available() throws -> [Simulator] {
        let json = try Shell.run(["xcrun", "simctl", "list", "devices", "available", "-j"]).output
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let runtimes = root["devices"] as? [String: [[String: Any]]] else { throw MutateError.message("cannot list simulators") }
        return runtimes.sorted { $0.key > $1.key }.flatMap { runtime, devices in
            devices.compactMap { d -> Simulator? in
                guard let udid = d["udid"] as? String, let name = d["name"] as? String else { return nil }
                return Simulator(udid: udid, name: name, runtime: runtime, deviceType: d["deviceTypeIdentifier"] as? String ?? "", booted: d["state"] as? String == "Booted")
            }
        }
    }

    /// The simulator a `-destination` names (`id=` or `name=`), or a booted iPhone, or the newest iPhone.
    static func primary(destination: String?, in all: [Simulator]) -> Simulator? {
        if let destination {
            if let id = value("id", in: destination) { return all.first { $0.udid == id } }
            if let name = value("name", in: destination) {
                let os = value("OS", in: destination)
                return all.first { $0.name == name && (os == nil || $0.runtime.contains(os!.replacingOccurrences(of: ".", with: "-"))) }
            }
            return nil
        }
        let iPhones = all.filter { $0.runtime.contains("iOS") && $0.name.hasPrefix("iPhone") && !$0.name.hasPrefix(workerPrefix) }
        return iPhones.first(where: \.booted) ?? iPhones.first
    }

    /// [primary] and [count] - 1 worker devices like it, all booted.
    static func lanes(_ count: Int, primary: Simulator, all: [Simulator], console: Console) throws -> [Simulator] {
        var lanes = [primary]
        for index in 2...max(2, count) where count >= 2 {
            let name = "\(workerPrefix)\(index)"
            if let existing = all.first(where: { $0.name == name && $0.runtime == primary.runtime && $0.deviceType == primary.deviceType }) {
                lanes.append(existing)
                continue
            }
            console.info("creating simulator \"\(name)\" (\(primary.deviceType.split(separator: ".").last ?? ""))")
            let created = try Shell.run(["xcrun", "simctl", "create", name, primary.deviceType, primary.runtime])
            guard created.succeeded else { throw MutateError.message("could not create a simulator for worker \(index): \(created.output)") }
            let udid = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            lanes.append(Simulator(udid: udid, name: name, runtime: primary.runtime, deviceType: primary.deviceType, booted: false))
        }
        DispatchQueue.concurrentPerform(iterations: lanes.count) { i in
            if !lanes[i].booted { _ = try? Shell.run(["xcrun", "simctl", "boot", lanes[i].udid]) }
            _ = try? Shell.run(["xcrun", "simctl", "bootstatus", lanes[i].udid, "-b"])
        }
        return lanes
    }

    private static func value(_ key: String, in destination: String) -> String? {
        for part in destination.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == key { return pair[1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}
