import Darwin
import Foundation

/// What a measurement cost this process: CPU time, bytes read from disk, and energy (Apple silicon reports it).
struct MeasurementCost: Codable, Sendable {
    let wallSeconds: Double
    let cpuSeconds: Double
    let diskReadBytes: UInt64
    let energyJoules: Double?
    let peakMemory: UInt64

    struct Usage {
        let date = Date()
        let cpuNanoseconds: UInt64
        let diskRead: UInt64
        let energyNanojoules: UInt64
        let peakMemory: UInt64

        static func now() -> Usage? {
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
            }
            guard result == 0 else { return nil }
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            let ticks = info.ri_user_time + info.ri_system_time
            let nanoseconds = timebase.denom > 0 ? ticks / UInt64(timebase.denom) * UInt64(timebase.numer)
                + ticks % UInt64(timebase.denom) * UInt64(timebase.numer) / UInt64(timebase.denom) : ticks
            return Usage(cpuNanoseconds: nanoseconds, diskRead: info.ri_diskio_bytesread,
                         energyNanojoules: info.ri_energy_nj, peakMemory: info.ri_lifetime_max_phys_footprint)
        }
    }

    /// The whole app's usage between two points, so concurrent sampling is included; it is an upper bound.
    static func between(_ start: Usage?, _ end: Usage?) -> MeasurementCost? {
        guard let start, let end else { return nil }
        let energy = end.energyNanojoules >= start.energyNanojoules && end.energyNanojoules > 0
            ? Double(end.energyNanojoules - start.energyNanojoules) / 1e9 : nil
        return MeasurementCost(wallSeconds: end.date.timeIntervalSince(start.date),
                               cpuSeconds: Double(end.cpuNanoseconds &- start.cpuNanoseconds) / 1e9,
                               diskReadBytes: end.diskRead &- start.diskRead, energyJoules: energy,
                               peakMemory: end.peakMemory)
    }
}

struct DiskSample: Codable, Sendable, Identifiable {
    let date: Date
    let total: UInt64
    let available: UInt64
    let purgeable: UInt64
    var usable: UInt64 { min(total, available + purgeable) }
    var id: Date { date }
}

struct LocationSample: Codable, Sendable {
    enum Source: String, Codable, Sendable { case scan, check }
    let date: Date
    let source: Source
    /// Folder path (or "area:<id>") → allocated bytes.
    let sizes: [String: UInt64]
    var cost: MeasurementCost?
}

struct GrowthFinding: Sendable, Identifiable {
    let key: String
    let from: UInt64
    let to: UInt64
    let days: Double
    var growth: UInt64 { to - from }
    var perDay: Double { Double(growth) / max(days, 0.5) }
    var id: String { key }
}

struct StorageHistoryData: Codable, Sendable {
    var disk: [DiskSample] = []
    var locations: [LocationSample] = []
    var cleanups: [CleanupRun] = []
}

enum StorageTrends {
    static let diskInterval: TimeInterval = 3600
    static let checkInterval: TimeInterval = 86_400
    static let retention: TimeInterval = 90 * 86_400

    /// Growth-prone folders measured once a day without a full scan. None of them triggers a macOS privacy
    /// prompt (Desktop, Documents, Downloads, other apps' containers, and the Trash are left to full scans).
    static func trackedLocations(home: String = NSHomeDirectory()) -> [String] {
        ["Library/Developer/Xcode/DerivedData", "Library/Developer/XCTestDevices", "Library/Developer/CoreSimulator/Devices",
         "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/Archives", "Library/Caches", "Library/Logs",
         "Library/Application Support", ".cache", ".npm", ".gradle", ".lmstudio", ".ollama", "Library/Android"]
            .map { home + "/" + $0 } + ["/private/var/vm"]
    }

    /// Adds a disk sample when the last one is at least an hour old. Returns whether it was added.
    @discardableResult
    static func record(_ disk: DiskReading, into history: inout StorageHistoryData, now: Date) -> Bool {
        if let last = history.disk.last, now.timeIntervalSince(last.date) < diskInterval { return false }
        history.disk.append(DiskSample(date: now, total: disk.total, available: disk.available, purgeable: disk.purgeable))
        prune(&history, now: now)
        return true
    }

    static func record(_ sample: LocationSample, into history: inout StorageHistoryData, now: Date) {
        history.locations.append(sample)
        prune(&history, now: now)
    }

    static func prune(_ history: inout StorageHistoryData, now: Date) {
        history.disk.removeAll { now.timeIntervalSince($0.date) > retention }
        history.locations.removeAll { now.timeIntervalSince($0.date) > retention }
        if history.disk.count > 2400 { history.disk.removeFirst(history.disk.count - 2400) }
        if history.locations.count > 200 { history.locations.removeFirst(history.locations.count - 200) }
        if history.cleanups.count > 100 { history.cleanups.removeFirst(history.cleanups.count - 100) }
    }

    static func isCheckDue(_ history: StorageHistoryData, now: Date) -> Bool {
        guard let last = history.locations.last else { return true }
        return now.timeIntervalSince(last.date) >= checkInterval
    }

    /// Sizes for a scan snapshot: tracked folders, the largest folders found, and area totals.
    static func sizes(report: StorageReport, areas: [StorageArea]) -> [String: UInt64] {
        var sizes: [String: UInt64] = [:]
        for path in trackedLocations(home: report.home) {
            if let entry = report.entry(at: path) { sizes[path] = entry.size }
        }
        var large: [StorageEntry] = []
        func collect(_ entry: StorageEntry, depth: Int) {
            for child in entry.children where child.isDirectory && child.size >= 1_000_000_000 {
                large.append(child)
                if depth < 3 { collect(child, depth: depth + 1) }
            }
        }
        report.roots.forEach { collect($0, depth: 1) }
        for entry in large.sorted(by: { $0.size > $1.size }).prefix(40) { sizes[entry.path] = entry.size }
        for area in areas { sizes["area:" + area.id] = area.size }
        return sizes
    }

    /// Folders and areas that grew by at least 1 GB a day, or 5 GB in total, over the past week.
    static func growth(_ samples: [LocationSample], now: Date) -> [GrowthFinding] {
        guard let latest = samples.last else { return [] }
        let window = samples.filter { now.timeIntervalSince($0.date) <= 7 * 86_400 && latest.date.timeIntervalSince($0.date) >= 12 * 3600 }
        var findings: [GrowthFinding] = []
        for (key, size) in latest.sizes {
            guard let earlier = window.first(where: { $0.sizes[key] != nil }), let from = earlier.sizes[key], size > from else { continue }
            let finding = GrowthFinding(key: key, from: from, to: size, days: latest.date.timeIntervalSince(earlier.date) / 86_400)
            if finding.perDay >= 1_000_000_000 || finding.growth >= 5_000_000_000 { findings.append(finding) }
        }
        // A folder inside another growing folder repeats the same growth; keep the most specific.
        let keys = Set(findings.map(\.key))
        return findings.filter { finding in
            !keys.contains { $0 != finding.key && $0.hasPrefix(finding.key + "/") }
        }.sorted { $0.growth > $1.growth }
    }

    /// Size change of `key` between the latest sample and the latest one at least `interval` older.
    static func change(of key: String, in samples: [LocationSample], over interval: TimeInterval) -> Int64? {
        guard let latest = samples.last(where: { $0.sizes[key] != nil }), let size = latest.sizes[key],
              let earlier = samples.last(where: { $0.sizes[key] != nil && latest.date.timeIntervalSince($0.date) >= interval * 0.9 }),
              let before = earlier.sizes[key] else { return nil }
        return Int64(clamping: size) - Int64(clamping: before)
    }

    /// Measures the tracked folders, reporting what it cost.
    static func measureTracked(home: String = NSHomeDirectory()) async -> LocationSample {
        let start = MeasurementCost.Usage.now()
        let roots = trackedLocations(home: home).filter { FileManager.default.fileExists(atPath: $0) }
        let report = await StorageScanner(home: home, parallel: false).scan(roots: roots)
        var sizes: [String: UInt64] = [:]
        for root in report.roots { sizes[root.path] = root.size }
        return LocationSample(date: Date(), source: .check, sizes: sizes,
                              cost: MeasurementCost.between(start, MeasurementCost.Usage.now()))
    }
}
