import Foundation
import Darwin

/// Callers serialize all access on their sampling queue, including reset and destruction.
/// Both targets compile this directly; no IPC or App Group is required.
final class SystemSampler: @unchecked Sendable {
    private let host = mach_host_self()
    private var previousCPU: CPUCounters?
    private var cachedDisk: (reading: DiskReading?, time: TimeInterval)?
    /// Reading purgeable space costs tens of milliseconds of CPU, and storage changes slowly.
    static let diskInterval: TimeInterval = 30

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func reset() {
        previousCPU = nil
        cachedDisk = nil
    }

    func sample(includeDisk: Bool = true) -> SystemSnapshot {
        var warnings: [String] = []
        let counters = readCPU()
        let cpu = counters.flatMap { current in previousCPU.flatMap { current.reading(since: $0) } }
        previousCPU = counters
        if counters == nil { warnings.append("CPU activity is unavailable.") }
        let memory = readMemory()
        if memory == nil { warnings.append("Memory statistics are unavailable.") }
        return SystemSnapshot(date: Date(), cpu: cpu, memory: memory, swapUsed: readSwap(),
                              disk: includeDisk ? currentDisk() : nil,
                              uptime: Self.timeSinceBoot,
                              thermal: thermalState, warnings: warnings)
    }

    /// Seconds since startup, including sleep (ProcessInfo.systemUptime stops while the Mac sleeps).
    static var timeSinceBoot: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    private func currentDisk() -> DiskReading? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cachedDisk, now - cachedDisk.time < Self.diskInterval { return cachedDisk.reading }
        let reading = Self.readDisk()
        cachedDisk = (reading, now)
        return reading
    }

    private func readCPU() -> CPUCounters? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUCounters(user: info.cpu_ticks.0, system: info.cpu_ticks.1,
                           idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    private func readMemory() -> MemoryReading? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let pressureResult = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let pressure: MemoryPressure
        switch pressureResult == 0 ? level : 0 {
        case 1: pressure = .normal
        case 2: pressure = .warning
        case 4: pressure = .critical
        default: pressure = .unknown
        }
        return MemoryReading.fromPages(total: ProcessInfo.processInfo.physicalMemory,
            pageSize: UInt64(pageSize), internalPages: UInt64(info.internal_page_count),
            purgeable: UInt64(info.purgeable_count), wired: UInt64(info.wire_count),
            compressed: UInt64(info.compressor_page_count), external: UInt64(info.external_page_count),
            pressure: pressure)
    }

    private func readSwap() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    static func readDisk() -> DiskReading? {
        // The writable home volume is more useful than the sealed system volume on APFS.
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
              total > 0, free >= 0 else { return nil }
        // Important-usage capacity adds purgeable space. Each read is expensive; see diskInterval.
        let important = values.volumeAvailableCapacityForImportantUsage ?? Int64(free)
        return DiskReading(total: UInt64(total), available: UInt64(free),
                           purgeable: UInt64(max(0, important - Int64(free))))
    }

    private var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Warm"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
