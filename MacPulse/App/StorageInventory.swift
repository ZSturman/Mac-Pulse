import CoreServices
import CryptoKit
import Darwin
import Foundation

struct SimulatorRuntime: Sendable, Identifiable {
    let identifier: String
    let platform: String
    let version: String
    let size: UInt64
    let lastUsed: Date?
    let deletable: Bool
    var id: String { identifier }
    var name: String { "\(platform) \(version)" }
}

struct SimulatorDevice: Sendable, Identifiable {
    let udid: String
    let name: String
    let runtime: String
    let isAvailable: Bool
    let size: UInt64
    let lastUsed: Date?
    var id: String { udid }
}

struct InstalledApp: Sendable, Identifiable {
    let path: String
    let size: UInt64
    let lastUsed: Date?
    var id: String { path }
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
}

/// Read-only facts gathered from developer tools, Time Machine, and Spotlight.
struct StorageInventory: Sendable {
    var runtimes: [SimulatorRuntime] = []
    var devices: [SimulatorDevice] = []
    /// nil when Time Machine could not be asked.
    var localSnapshots: Int?
    var apps: [InstalledApp] = []
    /// Last-opened dates from Spotlight for large files.
    var lastOpened: [String: Date] = [:]

    static func gather(report: StorageReport) -> StorageInventory {
        var inventory = StorageInventory()
        if let simctl = simctlPath {
            if let data = run(simctl, ["runtime", "list", "-j"]) { inventory.runtimes = parseRuntimes(data) }
            if let data = run(simctl, ["list", "devices", "-j"]) { inventory.devices = parseDevices(data) }
        }
        if let data = run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) {
            inventory.localSnapshots = parseSnapshotCount(String(decoding: data, as: UTF8.self))
        }
        let appFolders = ["/Applications", report.home + "/Applications"]
        inventory.apps = appFolders.compactMap(report.entry(at:)).flatMap { folder in
            folder.children.filter { $0.isDirectory && $0.name.hasSuffix(".app") }.map {
                InstalledApp(path: $0.path, size: $0.size, lastUsed: lastUsedDate($0.path))
            }
        }.sorted { $0.size > $1.size }
        for file in report.largeFiles.prefix(400) {
            inventory.lastOpened[file.path] = lastUsedDate(file.path)
        }
        return inventory
    }

    /// simctl from the selected Xcode. Calling `xcrun` without Xcode would prompt to install tools, so it is avoided.
    static var simctlPath: String? {
        guard let data = run("/usr/bin/xcode-select", ["-p"]) else { return nil }
        let developer = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let path = developer + "/usr/bin/simctl"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Runs a read-only command and returns its output, or nil on failure or after `timeout` seconds.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { try? Date($0, strategy: .iso8601) }
    }

    static func parseRuntimes(_ data: Data) -> [SimulatorRuntime] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [] }
        return object.values.compactMap { runtime -> SimulatorRuntime? in
            guard let identifier = runtime["identifier"] as? String else { return nil }
            let platform = (runtime["platformIdentifier"] as? String ?? "")
                .replacingOccurrences(of: "com.apple.platform.", with: "")
            let names = ["iphonesimulator": "iOS", "watchsimulator": "watchOS", "appletvsimulator": "tvOS",
                         "xrsimulator": "visionOS"]
            return SimulatorRuntime(identifier: identifier, platform: names[platform] ?? platform,
                                    version: runtime["version"] as? String ?? "",
                                    size: (runtime["sizeBytes"] as? NSNumber)?.uint64Value ?? 0,
                                    lastUsed: date(runtime["lastUsedAt"]),
                                    deletable: runtime["deletable"] as? Bool ?? false)
        }.sorted { $0.size > $1.size }
    }

    static func parseDevices(_ data: Data) -> [SimulatorDevice] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = object["devices"] as? [String: [[String: Any]]] else { return [] }
        return groups.flatMap { runtime, devices in
            devices.compactMap { device -> SimulatorDevice? in
                guard let udid = device["udid"] as? String else { return nil }
                let runtimeName = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
                    .replacingOccurrences(of: "-", with: " ")
                let size = ((device["dataPathSize"] as? NSNumber)?.uint64Value ?? 0)
                    + ((device["logPathSize"] as? NSNumber)?.uint64Value ?? 0)
                return SimulatorDevice(udid: udid, name: device["name"] as? String ?? udid, runtime: runtimeName,
                                       isAvailable: device["isAvailable"] as? Bool ?? true, size: size,
                                       lastUsed: date(device["lastUsedAt"] ?? device["lastBootedAt"]))
            }
        }.sorted { $0.size > $1.size }
    }

    static func parseSnapshotCount(_ output: String) -> Int {
        output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("com.apple.") }.count
    }
}

struct DuplicateGroup: Sendable, Identifiable {
    let files: [StorageFile]
    /// Space freed by keeping one copy. APFS clones already share their blocks, so they free little.
    let reclaimable: UInt64
    /// True when large files were compared by sampled blocks instead of every byte.
    let sampled: Bool
    var id: String { files.map(\.path).joined(separator: "\n") }
    var length: UInt64 { files.first?.length ?? 0 }
}

/// Finds identical files by size, then by a hash of the first block, then by a full (or sampled) hash.
/// Reads file contents only; never changes them.
enum DuplicateFinder {
    static let fullHashLimit: UInt64 = 2_000_000_000

    static func find(_ candidates: [StorageFile], progress: @Sendable (Double) -> Void = { _ in }) -> [DuplicateGroup] {
        // Hard links are the same file, not copies.
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert("\($0.device):\($0.inode)").inserted }
        let sameSize = Dictionary(grouping: unique, by: \.length).values.filter { $0.count > 1 }
        var groups: [DuplicateGroup] = []
        for (index, files) in sameSize.enumerated() {
            if Task.isCancelled { break }
            progress(Double(index) / Double(max(1, sameSize.count)))
            let byPrefix = Dictionary(grouping: files) { hash($0.path, length: $0.length, prefixOnly: true) ?? $0.path }
            for prefixGroup in byPrefix.values where prefixGroup.count > 1 {
                let byContent = Dictionary(grouping: prefixGroup) { hash($0.path, length: $0.length, prefixOnly: false) ?? $0.path }
                for copies in byContent.values where copies.count > 1 {
                    let ordered = copies.sorted { $0.modified < $1.modified }
                    let privateSizes = ordered.map { privateSize($0.path) ?? $0.size }
                    let reclaimable = privateSizes.reduce(0, +) - (privateSizes.max() ?? 0)
                    groups.append(DuplicateGroup(files: ordered, reclaimable: reclaimable,
                                                 sampled: ordered[0].length > fullHashLimit))
                }
            }
        }
        progress(1)
        return groups.sorted { $0.reclaimable > $1.reclaimable }
    }

    private static func hash(_ path: String, length: UInt64, prefixOnly: Bool) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunk = 1 << 20
        // Each read is released promptly: this runs on a background thread without a run loop, so a scan would
        // otherwise hold every block it read (1 GB on a large home folder) until it finished.
        do {
            if prefixOnly {
                let found = try autoreleasepool { () -> Bool in
                    guard let data = try handle.read(upToCount: chunk) else { return false }
                    hasher.update(data: data)
                    return true
                }
                if !found { return nil }
            } else if length > fullHashLimit {
                // Sample eight evenly spaced 4 MB blocks of very large files.
                for index in 0..<8 {
                    let found = try autoreleasepool { () -> Bool in
                        try handle.seek(toOffset: length / 8 * UInt64(index))
                        guard let data = try handle.read(upToCount: 4 << 20) else { return false }
                        hasher.update(data: data)
                        return true
                    }
                    if !found { break }
                }
            } else {
                while true {
                    if Task.isCancelled { return nil }
                    let more = try autoreleasepool { () -> Bool in
                        guard let data = try handle.read(upToCount: chunk), !data.isEmpty else { return false }
                        hasher.update(data: data)
                        return true
                    }
                    if !more { break }
                }
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes that belong only to this file and are not shared with APFS clones.
    static func privateSize(_ path: String) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 64)
        let result = buffer.withUnsafeMutableBytes { raw in
            getattrlist(path, &request, raw.baseAddress, raw.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        }
        guard result == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> UInt64? in
            let returned = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            let value = raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<attribute_set_t>.size, as: Int64.self)
            return UInt64(max(0, value))
        }
    }
}
