import Foundation
import Darwin

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}
func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
/// Keeps this file synchronous while running async work.
final class SyncBox<T>: @unchecked Sendable { var value: T? }
func runSync<T>(_ operation: @escaping @Sendable () async -> T) -> T {
    let box = SyncBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await operation()
        done.signal()
    }
    done.wait()
    return box.value!
}
func scanSync(_ scanner: StorageScanner, roots: [String]) -> StorageReport {
    runSync { await scanner.scan(roots: roots) }
}

let before = CPUCounters(user: 100, system: 20, idle: 200, nice: 0)
let after = CPUCounters(user: 130, system: 30, idle: 250, nice: 10)
let cpu = after.reading(since: before)!
check(close(cpu.total, 50), "aggregate CPU uses deltas, including nice time")
check(close(cpu.user, 40) && close(cpu.system, 10) && close(cpu.idle, 50), "CPU breakdown sums to 100")
check(before.reading(since: before) == nil, "zero interval has no invented CPU reading")
let wrapped = CPUCounters(user: 5, system: 0, idle: 6, nice: 0)
let wrapBefore = CPUCounters(user: UInt32.max - 4, system: 0, idle: 0, nice: 0)
check(close(wrapped.reading(since: wrapBefore)!.total, 62.5), "kernel tick rollover")

let memory = MemoryReading.fromPages(total: 1000, pageSize: 10, internalPages: 40,
    purgeable: 5, wired: 10, compressed: 5, external: 20, pressure: .normal)
check(memory.app == 350 && memory.wired == 100 && memory.compressed == 50, "page size and purgeable exclusion")
check(memory.used == 500 && memory.available == 500 && close(memory.percent, 50), "memory totals")
check(memory.cached == 250, "file cache remains separate from memory used")
let racing = MemoryReading.fromPages(total: 100, pageSize: 1, internalPages: 2,
    purgeable: 3, wired: 0, compressed: 0, external: 0, pressure: .unknown)
check(racing.app == 0, "non-atomic VM counters cannot underflow")
check(ProcessSampler.cpuPercent(current: 0, previous: 1, elapsed: 1) == nil, "process CPU reset rejected")
check(ProcessSampler.cpuPercent(current: 1, previous: 0, elapsed: 0) == nil, "zero process interval rejected")
check(close(ProcessSampler.cpuPercent(current: 4_000_000_000, previous: 0, elapsed: 2)!, 200), "multicore process may exceed 100%")
check(close(ProcessSampler.cpuPercent(current: 24_000_000, previous: 0, elapsed: 1,
    nanosecondsPerTick: 125.0 / 3)!, 100), "Apple silicon Mach timebase conversion")

func process(_ pid: Int32, started: UInt64 = 1, cpu: Double?, parent: Int32 = 1,
             app: ProcessApp? = nil) -> ProcessReading {
    ProcessReading(id: ProcessIdentity(pid: pid, started: started), name: "Process \(pid)",
                   cpu: cpu, memory: UInt64(pid), parentPID: parent, executablePath: nil, app: app)
}

let idleReadings = (2...7).map { process(Int32($0), cpu: 0) }
let busy = process(7, cpu: 80)
let busyReadings = Array(idleReadings.dropLast()) + [busy]
let initialRanking = ProcessRanking().updated(with: idleReadings, order: .cpu, at: 0)
check(initialRanking.rises.isEmpty, "initial rankings do not flash")
let ranked = initialRanking.updated(with: busyReadings, order: .cpu, at: 1)
check(ranked.readings.first?.id == busy.id && ranked.rises[busy.id]?.places == 5,
      "a CPU rise from outside the top five reports the full rank gain")
let steadyRanking = ranked.updated(with: busyReadings, order: .cpu, at: 2)
check(steadyRanking.rises[busy.id] == ranked.rises[busy.id], "steady rank does not restart the fade")
check(steadyRanking.updated(with: busyReadings, order: .cpu, at: 3).rises.isEmpty, "old rises expire")
let reused = process(7, started: 2, cpu: 80)
let reusedRanking = initialRanking.updated(with: Array(idleReadings.dropLast()) + [reused], order: .cpu, at: 1)
check(reusedRanking.rises[reused.id] != nil && reusedRanking.rises[reused.id]?.places == nil,
      "reused PIDs do not inherit a previous process rank")
let noCPU = ProcessRanking().updated(with: [process(2, cpu: nil)], order: .cpu, at: 0)
check(noCPU.updated(with: [process(2, cpu: 10)], order: .cpu, at: 1).rises.isEmpty,
      "first measurable CPU sample establishes the ranking baseline")
let initialMemory = ProcessRanking().updated(with: idleReadings, order: .memory, at: 0)
check(initialMemory.updated(with: busyReadings, order: .memory, at: 1).rises.isEmpty,
      "CPU activity by itself does not trigger a memory rise")

let app = ProcessApp(name: "Example", bundlePath: "/Applications/Example.app", source: .executable)
var processTree = [process(10, cpu: 1, app: app), process(11, cpu: 1, parent: 10),
                   process(12, cpu: 1, parent: 11), process(13, started: 0, cpu: 1, parent: 10)]
ProcessSampler.attributeApps(in: &processTree)
check(processTree[2].app?.name == app.name && processTree[2].app?.source == .ancestor
      && processTree[2].parentName == "Process 11", "app attribution walks through intermediate helpers")
check(processTree[0].app?.source == .executable && processTree[3].app == nil,
      "direct bundle attribution is preserved and a newer PID cannot be a process's parent")

let launchSession = BackgroundAudit.parseSession("""
PID\tStatus\tLabel
273\t0\tlocal.worker
-\t0\tlocal.timer
402\t0\tlocal.extension
23\t0\tcom.apple.example
24\t0\tapplication.example
""")
let launchFile = URL(fileURLWithPath: "/fixture.plist")
let worker = LaunchAgentConfiguration(file: launchFile, propertyList: [
    "Label": "local.worker", "ProgramArguments": ["/bin/python3.14", "-X", "dev", "-m", "example.worker", "--token", "private"],
    "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]
])!
let timer = LaunchAgentConfiguration(file: launchFile, propertyList: ["Label": "local.timer", "StartInterval": 120])!
let fileOnly = LaunchAgentConfiguration(file: launchFile, propertyList: ["Label": "local.fileOnly"])!
let jobs = BackgroundAudit.merge([worker, timer, fileOnly], session: launchSession)
let jobsByLabel = Dictionary(uniqueKeysWithValues: jobs.map { ($0.label, $0) })
check(jobsByLabel["local.worker"]?.state == .running(273) && jobsByLabel["local.timer"]?.state == .waiting
      && jobsByLabel["local.fileOnly"]?.state == .plistOnly, "launchctl PID and plist presence define distinct job states")
check(jobs.count == 4 && jobsByLabel["local.extension"]?.configurations.isEmpty == true,
      "report session-only services and omit unrelated Apple and app launch rows")
check(BackgroundAudit.parseSession("launchctl: unavailable") == nil
      && BackgroundAudit.merge([worker], session: nil).first?.state == .unavailable,
      "a failed session read does not report an agent as unloaded")
check(worker.pythonTarget == "example.worker" && worker.triggers.count == 2 && timer.triggers == ["Every 120 seconds"],
      "plist shows Python target and configured launch triggers")
check(jobsByLabel["local.worker"]?.matches("example.worker") == true
      && jobsByLabel["local.worker"]?.matches("private") == false, "search matches the target and excludes arbitrary arguments")
check(PythonInvocation.target(executable: "Python", arguments: ["--", "-job.py"]) == "-job.py"
      && PythonInvocation.target(executable: "python3", arguments: ["-c", "private"]) == "Inline Python code"
      && !PythonInvocation.isInterpreter("python3-config"), "Python targets preserve a script path and hide inline code")
var argc: Int32 = 3
let header = withUnsafeBytes(of: &argc) { Array($0) }
let argv = header + Array("/bin/python3\0\0python3\0-m\0example.job\0SECRET=fixture\0".utf8)
check(PythonInvocation.decodeTarget(argv[...], executable: "python3") == "example.job",
      "process argument decoding skips executable padding and trailing environment")
argc = 2
let missingModule = withUnsafeBytes(of: &argc) { Array($0) } + Array("python3\0\0python3\0-m\0SECRET=fixture\0".utf8)
check(PythonInvocation.decodeTarget(missingModule[...], executable: "python3") == nil,
      "argument count prevents an environment value from being interpreted as the Python target")

func snapshot(pressure: MemoryPressure, cpu: Double) -> SystemSnapshot {
    SystemSnapshot(date: Date(), cpu: CPUReading(user: cpu, system: 0),
        memory: MemoryReading(total: 100, app: 90, wired: 0, compressed: 0, cached: 0, pressure: pressure),
        swapUsed: 0, disk: nil, uptime: 0, thermal: "Nominal", warnings: [])
}
check(snapshot(pressure: .normal, cpu: 5).headline.contains("room to breathe"), "high RAM alone is not an alarm")
check(snapshot(pressure: .warning, cpu: 95).headline.contains("Memory"), "memory pressure takes priority over CPU")
check(snapshot(pressure: .critical, cpu: 5).headline.contains("short on memory"), "critical pressure guidance")

func alertSnapshot(cpu: Double? = 5, pressure: MemoryPressure = .normal, thermal: String = "Nominal",
                   free: UInt64 = 100_000_000_000) -> SystemSnapshot {
    SystemSnapshot(date: Date(), cpu: cpu.map { CPUReading(user: $0, system: 0) },
        memory: MemoryReading(total: 100, app: 50, wired: 0, compressed: 0, cached: 0, pressure: pressure),
        swapUsed: 0, disk: DiskReading(total: 500_000_000_000, available: free), uptime: 0, thermal: thermal, warnings: [])
}
/// Feeds samples every `step` seconds from `start` through `end` and returns all announcements.
func feed(_ monitor: inout AlertMonitor, _ snapshot: SystemSnapshot, from start: Double, to end: Double,
          step: Double = 2) -> [SystemAlert] {
    stride(from: start, through: end, by: step).flatMap { monitor.update(with: snapshot, at: $0, cpuThreshold: 85) }
}
var calm = AlertMonitor()
check(feed(&calm, alertSnapshot(), from: 0, to: 120).isEmpty && calm.alerts.isEmpty, "a calm Mac raises no alerts")
var spike = AlertMonitor()
_ = feed(&spike, alertSnapshot(), from: 0, to: 50)
check(feed(&spike, alertSnapshot(cpu: 100), from: 52, to: 60).isEmpty, "a brief CPU spike is ignored")
var busyCPU = AlertMonitor()
check(feed(&busyCPU, alertSnapshot(cpu: 95), from: 0, to: 40).isEmpty, "CPU alerts wait for most of a minute")
let busyAnnounced = feed(&busyCPU, alertSnapshot(cpu: 95), from: 42, to: 120)
check(busyAnnounced.map(\.kind) == [.cpu] && busyCPU.alerts.first?.shortText == "CPU 95%",
      "sustained CPU raises one announcement and shows the live value")
_ = feed(&busyCPU, alertSnapshot(cpu: 80), from: 122, to: 200)
check(busyCPU.alerts.map(\.kind) == [.cpu], "CPU just under the threshold keeps an active alert (hysteresis)")
_ = feed(&busyCPU, alertSnapshot(cpu: 10), from: 202, to: 300)
check(busyCPU.alerts.isEmpty, "CPU alert clears once activity settles")
check(feed(&busyCPU, alertSnapshot(cpu: 95), from: 302, to: 420).isEmpty && busyCPU.alerts.map(\.kind) == [.cpu],
      "a recurring alert shows in the menu bar but does not re-notify within the cooldown")
var pressured = AlertMonitor()
check(feed(&pressured, alertSnapshot(pressure: .warning), from: 0, to: 20).isEmpty, "elevated pressure must persist")
check(feed(&pressured, alertSnapshot(pressure: .warning), from: 22, to: 40).map(\.kind) == [.memory],
      "persistent elevated pressure raises a memory alert")
check(feed(&pressured, alertSnapshot(pressure: .critical), from: 42, to: 44).first?.isCritical == true,
      "escalation to critical is announced despite the cooldown")
_ = feed(&pressured, alertSnapshot(pressure: .unknown), from: 46, to: 120)
check(pressured.alerts.map(\.kind) == [.memory], "an unavailable reading neither raises nor clears an alert")
_ = feed(&pressured, alertSnapshot(pressure: .normal), from: 122, to: 140)
check(!pressured.alerts.isEmpty, "alerts wait to settle before clearing")
_ = feed(&pressured, alertSnapshot(pressure: .normal), from: 142, to: 160)
check(pressured.alerts.isEmpty, "settled pressure clears the alert")
var hot = AlertMonitor()
check(hot.update(with: alertSnapshot(thermal: "Serious"), at: 0, cpuThreshold: 85).map(\.kind) == [.thermal],
      "serious thermal state alerts immediately")
var several = AlertMonitor()
_ = feed(&several, alertSnapshot(cpu: 99, pressure: .critical, thermal: "Critical", free: 1_000_000_000), from: 0, to: 60)
check(several.alerts.map(\.kind) == [.memory, .thermal, .cpu, .storage] && several.alerts.last?.isCritical == true,
      "alerts are ordered by priority and very low storage is critical")
several.reset()
check(several.alerts.isEmpty, "pausing clears stale alerts")
check(!MenuBarMode.alerts.isInserted(hasAlerts: false) && MenuBarMode.alerts.isInserted(hasAlerts: true)
      && MenuBarMode.always.isInserted(hasAlerts: false) && !MenuBarMode.never.isInserted(hasAlerts: true),
      "menu bar visibility follows the chosen mode")

var roomy = AlertMonitor()
let purgeableDisk = SystemSnapshot(date: Date(), cpu: CPUReading(user: 5, system: 0),
    memory: MemoryReading(total: 100, app: 50, wired: 0, compressed: 0, cached: 0, pressure: .normal), swapUsed: 0,
    disk: DiskReading(total: 500_000_000_000, available: 4_000_000_000, purgeable: 30_000_000_000),
    uptime: 0, thermal: "Nominal", warnings: [])
check(roomy.update(with: purgeableDisk, at: 0, cpuThreshold: 85).isEmpty,
      "purgeable space counts as available, so little free space alone does not alert")
check(roomy.update(with: purgeableDisk, at: 2, cpuThreshold: 85, storageThreshold: 50_000_000_000).map(\.kind) == [.storage]
      && roomy.alerts.first?.isCritical == false, "a higher storage threshold alerts sooner")
_ = roomy.update(with: alertSnapshot(free: 60_000_000_000), at: 4, cpuThreshold: 85, storageThreshold: 50_000_000_000)
check(roomy.alerts.map(\.kind) == [.storage], "storage alert clears only above 1.5x the threshold")
_ = roomy.update(with: alertSnapshot(free: 80_000_000_000), at: 6, cpuThreshold: 85, storageThreshold: 50_000_000_000)
check(roomy.alerts.isEmpty, "storage alert clears once space is recovered")

// Storage: project folder detection, parsers, and advice on a synthetic report.
let hasFile: (String) -> Bool = { ["/p/app/Package.swift", "/p/app/.venv/pyvenv.cfg", "/p/rs/Cargo.toml"].contains($0) }
check(StorageScanner.artifactKind(name: ".build", path: "/p/app/.build", parent: "/p/app", exists: hasFile) == .swiftBuild
      && StorageScanner.artifactKind(name: ".venv", path: "/p/app/.venv", parent: "/p/app", exists: hasFile) == .pythonEnvironment
      && StorageScanner.artifactKind(name: "target", path: "/p/rs/target", parent: "/p/rs", exists: hasFile) == .rustTarget
      && StorageScanner.artifactKind(name: "target", path: "/p/x/target", parent: "/p/x", exists: hasFile) == nil
      && StorageScanner.artifactKind(name: "DerivedData-mac", path: "/p/b/DerivedData-mac", parent: "/p/b", exists: hasFile) == .xcodeBuild,
      "rebuildable project folders need their project marker; generic names alone are not flagged")
let runtimes = StorageInventory.parseRuntimes(Data("""
{"A": {"identifier": "A", "platformIdentifier": "com.apple.platform.iphonesimulator", "version": "26.5", "sizeBytes": 8000000000,
       "lastUsedAt": "2026-11-24T01:14:04Z", "deletable": true},
 "B": {"identifier": "B", "platformIdentifier": "com.apple.platform.iphonesimulator", "version": "18.4", "sizeBytes": 7000000000,
       "deletable": true}}
""".utf8))
check(runtimes.count == 2 && runtimes[0].name == "iOS 26.5" && runtimes[0].lastUsed != nil, "simulator runtime JSON")
let devices = StorageInventory.parseDevices(Data("""
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-18-4": [{"udid": "U1", "name": "Old Phone", "isAvailable": false,
  "dataPathSize": 3000000000, "logPathSize": 1000}]}}
""".utf8))
check(devices.first?.runtime == "iOS 18 4" && devices.first?.size == 3_000_001_000 && devices.first?.isAvailable == false,
      "simulator device JSON with data and log sizes")
check(StorageInventory.parseSnapshotCount("Snapshots for disk /:\ncom.apple.TimeMachine.2026-11-24-120000.local\n") == 1
      && StorageInventory.parseSnapshotCount("Snapshots for disk /:\n") == 0, "Time Machine snapshot listing")

let gb: UInt64 = 1_000_000_000
let now = Date()
func dir(_ path: String, _ size: UInt64, days: Double = 1, _ children: [StorageEntry] = []) -> StorageEntry {
    StorageEntry(path: path, isDirectory: true, size: size, modified: now.addingTimeInterval(-days * 86_400),
                 fileCount: 10, children: children)
}
let fakeHome = "/Users/test"
let xcode = fakeHome + "/Library/Developer/Xcode"
let library = dir(fakeHome + "/Library", 30 * gb, [
    dir(fakeHome + "/Library/Developer", 25 * gb, [dir(xcode, 25 * gb, [
        dir(xcode + "/DerivedData", 12 * gb, [dir(xcode + "/DerivedData/App-abcdefghijklmnopqrstuvwxyz", 12 * gb, days: 40)]),
        dir(xcode + "/iOS DeviceSupport", 13 * gb, [dir(xcode + "/iOS DeviceSupport/26.1", 4 * gb, days: 2),
                                                     dir(xcode + "/iOS DeviceSupport/18.0", 9 * gb, days: 400)]),
    ])]),
    dir(fakeHome + "/Library/Caches", 5 * gb, [dir(fakeHome + "/Library/Caches/Homebrew", 3 * gb),
                                               dir(fakeHome + "/Library/Caches/com.example.big", 2 * gb)]),
])
let downloads = dir(fakeHome + "/Downloads", 3 * gb, [dir(fakeHome + "/Downloads/old-project", 3 * gb, days: 400)])
let fakeReport = StorageReport(date: now, duration: 1, home: fakeHome,
    roots: [dir(fakeHome, 33 * gb, [library, downloads])], largeFiles: [], installers: [], duplicateCandidates: [],
    artifacts: [ProjectArtifact(path: fakeHome + "/Code/site/node_modules", kind: .nodeModules, size: gb,
                                modified: now.addingTimeInterval(-90 * 86_400))],
    protectedPaths: [fakeHome + "/Library/Mail"], fileCount: 100)
var fakeInventory = StorageInventory()
fakeInventory.runtimes = runtimes
fakeInventory.devices = devices
let advice = StorageAdvisor(report: fakeReport, inventory: fakeInventory, duplicates: [], disk: nil, now: now).suggestions()
let adviceByID = Dictionary(uniqueKeysWithValues: advice.map { ($0.id, $0) })
check(adviceByID["derivedData"]?.reclaimable == 12 * gb && adviceByID["derivedData"]?.safety == .safe
      && adviceByID["derivedData"]?.items.first?.title == "App", "DerivedData is safe to clear and named by project")
check(adviceByID["deviceSupport"]?.reclaimable == 9 * gb, "device support keeps the most recent version per platform")
check(StorageAdvisor.deviceModel("iPhone17,2 27.2.1 (24B156)") == "iPhone17,2" && StorageAdvisor.deviceModel("17.0 (21A329)") == ""
      && StorageAdvisor.deviceModel("iPad13,10 27.0.1 (24A446)") == "iPad13,10", "device support folders group by device model")
check(adviceByID["packageCaches"]?.items.first?.command == "brew cleanup --prune=all"
      && adviceByID["appCaches"]?.reclaimable == 2 * gb, "tool caches use their own cleanup command and are not double counted")
check(adviceByID["unavailableSimulators"]?.actions == [.copy("xcrun simctl delete unavailable")]
      && adviceByID["runtimes"]?.items.map(\.title) == ["iOS 18.4"], "simulator cleanup targets unavailable devices and superseded runtimes")
check(adviceByID["dependencies"]?.reclaimable == gb && adviceByID["oldDownloads"]?.safety == .personal,
      "idle dependencies and old downloads are suggested with the right care level")
check(advice.map(\.safety) == advice.map(\.safety).sorted() && fakeReport.isProtected(fakeHome + "/Library/Mail/V10"),
      "suggestions are ordered safest first and protected folders are tracked")
check(StorageAdvisor(report: fakeReport, inventory: fakeInventory, duplicates: [], disk: nil, now: now).areas().first?.id == "developer",
      "breakdown separates developer data from other Library data")

// Storage scanner on a disposable fixture (created in the temporary folder and removed afterwards).
let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseStorageCheck-\(getpid())").path
try? FileManager.default.removeItem(atPath: fixture)
func makeFile(_ relative: String, megabytes: Int, seed: UInt8) {
    let path = fixture + "/" + relative
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    var bytes = [UInt8](repeating: 0, count: megabytes << 20)
    var state = UInt32(seed) &+ 1
    for index in bytes.indices { state = state &* 1_664_525 &+ 1_013_904_223; bytes[index] = UInt8(truncatingIfNeeded: state >> 24) }
    FileManager.default.createFile(atPath: path, contents: Data(bytes))
}
makeFile("Documents/movie.mov", megabytes: 21, seed: 1)
makeFile("Downloads/movie copy.mov", megabytes: 21, seed: 1)
makeFile("Downloads/Setup.dmg", megabytes: 6, seed: 2)
makeFile("Code/site/node_modules/lib/index.js", megabytes: 2, seed: 3)
makeFile("Library/Caches/cache.bin", megabytes: 21, seed: 1)
check(link(fixture + "/Documents/movie.mov", fixture + "/Documents/hardlink.mov") == 0, "fixture hard link")
check(clonefile(fixture + "/Downloads/Setup.dmg", fixture + "/Documents/Setup clone.dmg", 0) == 0, "fixture APFS clone")
let fixtureReport = scanSync(StorageScanner(home: fixture), roots: [fixture])
let fixtureRoot = fixtureReport.entry(at: fixture)
let expectedBytes: UInt64 = (21 * 3 + 6 * 2 + 2) << 20
check(fixtureRoot.map { $0.size >= expectedBytes && $0.size < expectedBytes + 2_000_000 } == true,
      "allocated size counts a hard-linked file once")
check(fixtureReport.artifacts.map(\.kind) == [.nodeModules] && fixtureReport.artifacts.first?.project == fixture + "/Code/site",
      "node_modules is found inside a project")
check(ProjectArtifact(path: "/p/App/build/DerivedData-mac", kind: .xcodeBuild, size: 0, modified: nil).project == "/p/App"
      && fixtureReport.isUserFile(fixture + "/Documents/movie.mov") && !fixtureReport.isUserFile(fixture + "/Code/.git/pack")
      && !fixtureReport.isUserFile(fixture + "/Library/Caches/cache.bin"), "project names skip build folders; hidden and Library files are not user files")
check(Set(fixtureReport.installers.map(\.name)) == ["Setup.dmg", "Setup clone.dmg"], "installers in user folders are listed")
check(fixtureReport.entry(at: fixture + "/Library/Caches")?.size ?? 0 >= 21 << 20,
      "nested folders are retained and looked up by path")
let fixtureDuplicates = DuplicateFinder.find(fixtureReport.duplicateCandidates)
check(fixtureDuplicates.count == 1 && fixtureDuplicates[0].files.count == 2
      && fixtureDuplicates[0].reclaimable >= 21 << 20,
      "duplicates in user folders are confirmed by content; Library copies and hard links are excluded")
let clonePrivate = DuplicateFinder.privateSize(fixture + "/Documents/Setup clone.dmg")
check(clonePrivate != nil && clonePrivate! < 1 << 20, "an APFS clone reports almost no private storage")

// Duplicate checking must not hold the blocks it reads. Sparse files: 20 MB long, almost nothing on disk.
func footprint() -> UInt64 {
    var usage = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return usage.ri_lifetime_max_phys_footprint
}
func sparseFile(_ name: String, length: UInt64, marks: [UInt64: UInt8]) -> StorageFile {
    let path = fixture + "/Sparse/" + name
    try! FileManager.default.createDirectory(atPath: fixture + "/Sparse", withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: nil)
    let handle = FileHandle(forWritingAtPath: path)!
    try! handle.truncate(atOffset: length)
    for (offset, byte) in marks { try! handle.seek(toOffset: offset); handle.write(Data([byte])) }
    try! handle.close()
    var st = stat()
    lstat(path, &st)
    return StorageFile(path: path, size: length, length: length, modified: Date(), device: st.st_dev, inode: st.st_ino)
}
let sparse = (0..<250).map { sparseFile("s\($0)", length: 20 << 20, marks: [0: UInt8($0 % 250), 9: UInt8($0 / 125 + 1)]) }
let footprintBefore = footprint()
check(DuplicateFinder.find(sparse).isEmpty, "files of the same size with different contents are not duplicates")
check(footprint() < footprintBefore + 60_000_000,
      "duplicate checking releases each block it reads (peak rose \((footprint() - footprintBefore) / 1_000_000) MB over 250 files)")
let lateDifference = [sparseFile("late1", length: 30 << 20, marks: [25 << 20: 1]), sparseFile("late2", length: 30 << 20, marks: [25 << 20: 2])]
check(DuplicateFinder.find(lateDifference).isEmpty, "a difference after the first block is found")
let unreadablePair = [sparseFile("u1", length: 31 << 20, marks: [:]), sparseFile("u2", length: 31 << 20, marks: [:])]
chmod(unreadablePair[1].path, 0)
check(DuplicateFinder.find(unreadablePair).isEmpty, "a file that can't be read is never called a duplicate")
let huge = [sparseFile("h1", length: 2_100_000_000, marks: [:]), sparseFile("h2", length: 2_100_000_000, marks: [:])]
check(DuplicateFinder.find(huge).first?.sampled == true, "very large matches are labelled as sampled, not fully compared")
try? FileManager.default.removeItem(atPath: fixture)

// Cleanup planning: only allowlisted, regenerable locations; personal data never becomes a candidate.
let planned = CleanupPlanner.candidates(report: fakeReport, inventory: fakeInventory, now: now)
let plannedGroups = Set(planned.map(\.group))
check(plannedGroups.isSubset(of: ["derivedData", "testDevices", "projectBuilds", "deviceSupport", "simulatorCaches",
                                  "unavailableSimulators", "packageCaches", "appCaches", "logs"]),
      "cleanup candidates come only from regenerable groups (no downloads, duplicates, models, or app data)")
check(planned.contains { $0.group == "derivedData" && $0.title == "App" && $0.method == .trash }
      && planned.filter { $0.group == "deviceSupport" }.map { ($0.path as NSString).lastPathComponent } == ["18.0"]
      && planned.contains { $0.method == .command(.homebrewCleanup) }
      && planned.contains { $0.method == .command(.deleteUnavailableSimulators) },
      "planner offers DerivedData, superseded device symbols, and official commands")
let shownCandidates = CleanupPlanner.shown(planned, suggestions: advice)
check(shownCandidates.contains { $0.group == "derivedData" }
      && shownCandidates.allSatisfy { candidate in advice.contains { $0.id == candidate.group } }
      && CleanupPlanner.shown(planned, suggestions: []).isEmpty,
      "cleanup is offered only for groups whose suggestion is shown")
let appCache = planned.filter { $0.group == "appCaches" }
check(appCache.count == 1 && appCache[0].title == "com.example.big" && !appCache[0].selectedByDefault
      && appCache[0].blockers.first?.isRunning(in: RunningSet(bundleIDs: ["com.example.big"])) == true
      && CleanupPlanner.isBundleIdentifier("com.example.App")
      && !CleanupPlanner.isBundleIdentifier("Homebrew") && !CleanupPlanner.isBundleIdentifier("a..b"),
      "app caches need a bundle-identifier folder name (so the owning app can be checked)")
check(CleanupCommand.allCases.allSatisfy { !$0.arguments.contains { $0.contains("/") } },
      "cleanup commands take only constant arguments, never paths")
// Permanent commands are never ticked for the user: not in a bulk review, and not when reviewed alone.
let allowedCheck = CleanupCheck(size: 90 * gb, modified: nil, itemCount: 5, refusal: nil)
let allAllowed = Dictionary(uniqueKeysWithValues: planned.map { ($0.id, allowedCheck) })
let permanentPlanned = planned.filter { !$0.method.isRecoverable }
let bulkSelection = CleanupPlanner.initialSelection(planned, checks: allAllowed)
check(!permanentPlanned.isEmpty && !bulkSelection.isEmpty && permanentPlanned.allSatisfy { !$0.selectedByDefault && !bulkSelection.contains($0.id) },
      "a bulk review never preselects permanent commands")
check(permanentPlanned.allSatisfy { CleanupPlanner.initialSelection([$0], checks: allAllowed).isEmpty }
      && CleanupPlanner.initialSelection([appCache[0]], checks: allAllowed) == [appCache[0].id],
      "a permanent command reviewed alone still has to be ticked; a single Trash item does not")
check(CleanupPlanner.initialSelection([appCache[0]], checks: [appCache[0].id: CleanupCheck(size: 1, modified: nil, itemCount: 1, refusal: "no")]).isEmpty,
      "refused items are never preselected")
let buildReport = StorageReport(date: now, duration: 1, home: fakeHome, roots: fakeReport.roots, largeFiles: [], installers: [], duplicateCandidates: [],
    artifacts: [ProjectArtifact(path: fakeHome + "/Code/App/build/DerivedData-mac", kind: .xcodeBuild, size: gb, modified: now.addingTimeInterval(-90 * 86_400)),
                ProjectArtifact(path: fakeHome + "/Code/Droid/app/build", kind: .gradleBuild, size: gb, modified: now.addingTimeInterval(-90 * 86_400))],
    protectedPaths: [], fileCount: 1)
let buildPlan = CleanupPlanner.candidates(report: buildReport, inventory: fakeInventory, now: now)
let buildSelection = CleanupPlanner.initialSelection(buildPlan, checks: Dictionary(uniqueKeysWithValues: buildPlan.map { ($0.id, allowedCheck) }))
let preselected = buildPlan.filter { buildSelection.contains($0.id) }
check(buildPlan.filter { $0.group == "projectBuilds" }.count == 2 && buildPlan.contains { $0.group == "deviceSupport" } && !preselected.isEmpty
      && Set(preselected.map(\.group)).isSubset(of: ["derivedData", "simulatorCaches", "packageCaches"]),
      "only tool-owned folders start ticked; build folders in your projects, device symbols, logs and app caches do not (\(Set(preselected.map(\.group))))")
let unavailableSims = planned.first { $0.method == .command(.deleteUnavailableSimulators) }!
check(unavailableSims.reviewSize(allowedCheck) == unavailableSims.estimatedSize && unavailableSims.estimatedSize < 90 * gb
      && appCache[0].reviewSize(allowedCheck) == 90 * gb,
      "a command's estimate isn't inflated to the whole folder; Trash items use the size measured now")
let spliced = fakeReport.updating(rescanned: [], removed: [xcode + "/DerivedData/App-abcdefghijklmnopqrstuvwxyz"])
check(spliced.size(at: fakeHome) == 21 * gb && spliced.size(at: xcode + "/DerivedData") == 0
      && spliced.artifacts.count == 1, "removing a cleaned folder updates every ancestor size")
check(CommandResolver.isTrustedExecutable("/bin/sleep") && !CommandResolver.isTrustedExecutable("/etc/hosts"),
      "only regular executables owned by root or you, not writable by others, can run")

// Cleanup execution on a disposable fixture. A fake Trash inside the fixture is used for all but one item.
let cleanHome = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseCleanupCheck-\(getpid())").path
try? FileManager.default.removeItem(atPath: cleanHome)
let fakeTrash = cleanHome + "/.FakeTrash"
let derived = cleanHome + "/Library/Developer/Xcode/DerivedData"
func put(_ relative: String, kilobytes: Int = 64, daysOld: Double = 3) {
    let path = cleanHome + "/" + relative
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(repeating: 7, count: kilobytes * 1024))
    let old = Date().addingTimeInterval(-daysOld * 86_400)
    try! FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path)
}
for name in ["Old-a", "Old-b", "Old-c", "Gone-x", "Changes-x", "FailMe-x", "Blocked-x"] { put("Library/Developer/Xcode/DerivedData/\(name)/f.bin") }
put("Library/Developer/Xcode/DerivedData/Active-x/f.bin", daysOld: 0)
put("Library/Developer/Xcode/DerivedData/Kept-x/f.bin")
put("Library/Developer/Xcode/DerivedData/Kept-x/KEEP", kilobytes: 0)
put("Library/Developer/Xcode/DerivedData/NestedKeep-x/Evidence/f.bin")
put("Library/Developer/Xcode/DerivedData/NestedKeep-x/Evidence/KEEP", kilobytes: 0)
put("Library/Developer/Xcode/DerivedData/Unreadable-x/f.bin")
put("Library/Developer/Xcode/DerivedData/Unreadable-x/hidden/new.bin", daysOld: 0)
put("Important/notes.txt")
try! FileManager.default.createSymbolicLink(atPath: derived + "/Linked-x", withDestinationPath: cleanHome + "/Important")
put("Locked/Item/f.bin")
put("RealTrash/f.bin", kilobytes: 4)
chmod(cleanHome + "/Locked", 0o555)
try! FileManager.default.createDirectory(atPath: fakeTrash, withIntermediateDirectories: true)

func derivedCandidate(_ name: String, idle: TimeInterval = 86_400, blockers: [ProcessBlocker] = [.xcode],
                      parent: String = derived) -> CleanupCandidate {
    CleanupCandidate(group: "derivedData", title: name, detail: "", method: .trash, path: parent + "/" + name,
                     allowedParent: parent, estimatedSize: 65_536, modified: nil, minimumIdle: idle, consequence: "",
                     blockers: blockers, selectedByDefault: true)
}
let fakeTrasher: @Sendable (URL) throws -> URL? = { url in
    if url.lastPathComponent == "FailMe-x" { throw CocoaError(.fileWriteNoPermission) }
    let destination = URL(fileURLWithPath: fakeTrash).appendingPathComponent(url.lastPathComponent + "-" + UUID().uuidString)
    try FileManager.default.moveItem(at: url, to: destination)
    return destination
}
let cleanupGuard = CleanupGuard(home: cleanHome)
let idle = RunningSet()
func guardCheck(_ candidate: CleanupCandidate, running: RunningSet = RunningSet(), previous: CleanupCheck? = nil) -> CleanupCheck {
    runSync { await cleanupGuard.check(candidate, running: running, now: Date(), previous: previous) }
}
check(guardCheck(derivedCandidate("Old-a")).isAllowed && guardCheck(derivedCandidate("Old-a")).size >= 65_536,
      "an idle regenerable folder is allowed and measured now")
check(guardCheck(derivedCandidate("Active-x")).refusal?.contains("in use") == true, "recently changed folders are protected as in use")
check(guardCheck(derivedCandidate("Linked-x")).refusal?.contains("symbolic link") == true, "symbolic links are never followed or moved")
check(guardCheck(derivedCandidate("Kept-x")).refusal?.contains("KEEP") == true, "a KEEP file protects a folder")
check(guardCheck(derivedCandidate("NestedKeep-x")).refusal?.contains("KEEP") == true, "a KEEP file deeper inside protects the whole item")
chmod(derived + "/Unreadable-x/hidden", 0)
check(guardCheck(derivedCandidate("Unreadable-x")).refusal?.contains("can't be read") == true, "an item that can't be fully read is refused")
chmod(derived + "/Unreadable-x/hidden", 0o755)
check(guardCheck(derivedCandidate("Item", idle: 0, blockers: [], parent: cleanHome + "/Locked")).refusal?.contains("permission") == true,
      "missing write permission is reported before trying")
check(guardCheck(derivedCandidate("Blocked-x"), running: RunningSet(names: ["xcodebuild"])).refusal == "Quit Xcode first.",
      "a running related tool blocks cleanup")
check(guardCheck(CleanupCandidate(group: "x", title: "", detail: "", method: .trash, path: derived + "/../../Important",
                                  allowedParent: derived, estimatedSize: 0, modified: nil, minimumIdle: 0, consequence: "",
                                  blockers: [], selectedByDefault: true)).refusal?.contains("standard form") == true
      && guardCheck(derivedCandidate("notes.txt", idle: 0, parent: "/private/etc")).refusal != nil,
      "paths outside the covered folder or the home folder are refused")

// Important folders are refused by the guard itself, even if a list ever named them.
func anyCandidate(_ relative: String, parent: String) -> CleanupCandidate {
    CleanupCandidate(group: "derivedData", title: relative, detail: "", method: .trash, path: cleanHome + "/" + relative,
                     allowedParent: parent, estimatedSize: 0, modified: nil, minimumIdle: 0, consequence: "",
                     blockers: [], selectedByDefault: true)
}
let importantFolders = ["Documents", "Desktop", "Downloads", "Pictures", ".ssh", "Library", "Library/Caches", "Library/Developer",
                        "Library/Keychains/login.keychain-db", "Library/Mail/V10", "Library/Messages/chat.db",
                        "Library/Application Support/App", "Library/Containers/App", "Library/Group Containers/App",
                        "Library/Mobile Documents/iCloud", "Library/Preferences/a.plist", "library/mail/V10"]
for folder in importantFolders where !folder.hasPrefix("library") { put(folder + "/keep.txt", kilobytes: 1) }
check(importantFolders.allSatisfy { folder in
    [cleanHome, cleanHome + "/" + (folder as NSString).deletingLastPathComponent].allSatisfy {
        guardCheck(anyCandidate(folder, parent: $0)).refusal?.contains("important folder") == true
    }
}, "important folders are refused whatever a cleanup list says")
put("Library/Developer/Xcode/DerivedData/LockedItem-x/f.bin")
chflags(derived + "/LockedItem-x", UInt32(UF_IMMUTABLE))
check(guardCheck(derivedCandidate("LockedItem-x")).refusal?.contains("locked") == true, "an item locked in Finder is refused")
chflags(derived + "/LockedItem-x", 0)
try! FileManager.default.removeItem(atPath: derived + "/LockedItem-x")

// Preview, then change the world before running: one item vanishes, one changes, one fails to move.
let batch = ["Old-a", "Old-b", "Gone-x", "Changes-x", "FailMe-x"].map { derivedCandidate($0, idle: 0) }
let previews = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, guardCheck($0)) })
try! FileManager.default.removeItem(atPath: derived + "/Gone-x")
FileManager.default.createFile(atPath: derived + "/Changes-x/new.bin", contents: Data(repeating: 1, count: 4096))
let executor = CleanupExecutor(home: cleanHome, running: { RunningSet() }, trash: fakeTrasher,
                               resolve: { _ in nil }, freeSpace: { 1_000 })
let batchRun = runSync { await executor.run(batch, previews: previews) }
let outcomes = batchRun.items.map(\.outcome)
check(outcomes == [.movedToTrash, .movedToTrash, .skipped, .skipped, .failed]
      && !FileManager.default.fileExists(atPath: derived + "/Old-a") && FileManager.default.fileExists(atPath: derived + "/Changes-x")
      && FileManager.default.fileExists(atPath: derived + "/FailMe-x"),
      "revalidation skips vanished and changed items; a failure doesn't stop the rest (\(outcomes))")
check(batchRun.items[2].message?.contains("no longer exists") == true && batchRun.items[3].message?.contains("changed since") == true
      && batchRun.movedToTrash >= 2 * 65_536 && batchRun.reclaimed == 0,
      "results explain skips and count Trash moves separately from reclaimed space")

// Cancelling stops before the next item.
put("Library/Developer/Xcode/DerivedData/C1-x/f.bin"); put("Library/Developer/Xcode/DerivedData/C2-x/f.bin")
put("Library/Developer/Xcode/DerivedData/C3-x/f.bin")
let cancelItems = ["C1-x", "C2-x", "C3-x"].map { derivedCandidate($0, idle: 0) }
let cancelled = runSync { () -> CleanupRun in
    let task = Task { await executor.run(cancelItems, previews: [:]) { index, _ in
        if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
    } }
    return await task.value
}
check(cancelled.items.map(\.outcome) == [.movedToTrash, .movedToTrash, .cancelled]
      && FileManager.default.fileExists(atPath: derived + "/C3-x"), "cancelling leaves remaining items untouched")

// The world changes between review and cleanup: links swapped in, a KEEP file added, a tool opened mid-batch.
for name in ["Swap", "Marked", "M1", "M2", "Lie"] { put("Library/Developer/Xcode/DerivedData/\(name)/f.bin") }
put("Outside/Item/f.bin"); put("Linkable/Item/f.bin")
let changing = [derivedCandidate("Swap", idle: 0), derivedCandidate("Marked", idle: 0),
                derivedCandidate("Item", idle: 0, parent: cleanHome + "/Linkable")]
let changingPreviews = Dictionary(uniqueKeysWithValues: changing.map { ($0.id, guardCheck($0)) })
check(changingPreviews.values.allSatisfy(\.isAllowed), "all three were allowed when reviewed")
try! FileManager.default.removeItem(atPath: derived + "/Swap")
try! FileManager.default.createSymbolicLink(atPath: derived + "/Swap", withDestinationPath: cleanHome + "/Important")
FileManager.default.createFile(atPath: derived + "/Marked/KEEP", contents: nil)
try! FileManager.default.removeItem(atPath: cleanHome + "/Linkable")
try! FileManager.default.createSymbolicLink(atPath: cleanHome + "/Linkable", withDestinationPath: cleanHome + "/Outside")
let changedRun = runSync { await executor.run(changing, previews: changingPreviews) }
check(changedRun.items.allSatisfy { $0.outcome == .skipped } && changedRun.movedToTrash == 0
      && FileManager.default.fileExists(atPath: cleanHome + "/Important/notes.txt")
      && FileManager.default.fileExists(atPath: cleanHome + "/Outside/Item/f.bin")
      && FileManager.default.fileExists(atPath: derived + "/Marked/f.bin"),
      "links swapped in and KEEP files added after the review are caught; their targets are untouched")
final class CallCounter: @unchecked Sendable { var count = 0 }
let calls = CallCounter()
let midBatch = CleanupExecutor(home: cleanHome, running: { calls.count += 1; return RunningSet(names: calls.count > 1 ? ["Xcode"] : []) },
                               trash: fakeTrasher, resolve: { _ in nil }, freeSpace: { nil })
check(runSync { await midBatch.run([derivedCandidate("M1", idle: 0), derivedCandidate("M2", idle: 0)], previews: [:]) }.items.map(\.outcome)
      == [.movedToTrash, .skipped], "opening Xcode during a cleanup protects the remaining items")
let lying = CleanupExecutor(home: cleanHome, running: { RunningSet() }, trash: { $0 }, resolve: { _ in nil }, freeSpace: { nil })
let lyingRun = runSync { await lying.run([derivedCandidate("Lie", idle: 0)], previews: [:]) }
check(lyingRun.items[0].outcome == .failed && lyingRun.movedToTrash == 0, "a move that didn't happen is reported as failed, with no savings")

// Release files: never preselected (even alone), named in the review, and compared again just before moving.
let releaseNames = ["app-release.apk", "app-release.aab", "bundle.apks", "App.ipa", "App.xcarchive/Info.plist", "App-1.0.dmg", "Setup.pkg",
                    "Setup.mpkg", "Tool.xip", "Setup.msi", "App.msix", "Setup.exe", "tool.deb", "tool.rpm", "Tool.AppImage", "upload.jks",
                    "release.keystore", "Certificates.p12", "AuthKey.p8", "MacPulse-1.0.2.ZIP", "release.tar.gz"]
for (index, name) in releaseNames.enumerated() {
    let folder = "Rel\(index)-x"
    put("Library/Developer/Xcode/DerivedData/\(folder)/Build/deep/outputs/\(name)")
    let item = derivedCandidate(folder), result = guardCheck(item)
    check(result.isAllowed && result.releaseFiles == [name.split(separator: "/").map(String.init)[0]]
          && CleanupPlanner.initialSelection([item], checks: [item.id: result]).isEmpty
          && CleanupPlanner.initialSelection([item, derivedCandidate("Old-c")], checks: [item.id: result, derived + "/Old-c": guardCheck(derivedCandidate("Old-c"))]) == [derived + "/Old-c"],
          "a folder holding \(name) is never preselected")
}
put("Library/Developer/Xcode/DerivedData/Plain-x/Build/app.o")
check(guardCheck(derivedCandidate("Plain-x")).releaseFiles.isEmpty, "ordinary build output has no release files")
put("Library/Caches/Yarn/v6/left-pad.zip")
let yarnItem = CleanupCandidate(group: "packageCaches", title: "Yarn cache", detail: "", method: .trash, path: cleanHome + "/Library/Caches/Yarn",
    allowedParent: cleanHome + "/Library/Caches", estimatedSize: 1, modified: nil, minimumIdle: 0, consequence: "", blockers: [], selectedByDefault: true)
check(guardCheck(yarnItem).releaseFiles.isEmpty, "compressed downloads in a package cache are normal")
put("Library/Caches/Yarn/v6/installer.dmg")
check(guardCheck(yarnItem).releaseFiles == ["installer.dmg"], "an installer in a package cache still counts")
let lateItem = derivedCandidate("Plain-x"), latePreview = guardCheck(lateItem)
put("Library/Developer/Xcode/DerivedData/Plain-x/Build/app-release.aab", kilobytes: 1, daysOld: 30)
let lateRun = runSync { await executor.run([lateItem], previews: [lateItem.id: latePreview]) }
check(lateRun.items[0].outcome == .skipped && lateRun.items[0].message?.contains("Release files were added") == true
      && FileManager.default.fileExists(atPath: derived + "/Plain-x/Build/app-release.aab"),
      "a release file with an old date added after the review stops that item")

// Permanent deletion needs its own confirmation in the engine, whatever the window does.
put("Unconfirmed/a.bin")
let unconfirmedItem = CleanupCandidate(group: "packageCaches", title: "", detail: "", method: .command(.uvCacheClean), path: cleanHome + "/Unconfirmed",
    allowedParent: cleanHome + "/Unconfirmed", estimatedSize: 1, modified: nil, minimumIdle: 0, consequence: "", blockers: [], selectedByDefault: true)
let deleting = CleanupExecutor(home: cleanHome, running: { RunningSet() }, trash: fakeTrasher,
    resolve: { _ in ResolvedCommand(executable: "/bin/rm", arguments: [cleanHome + "/Unconfirmed/a.bin"], environment: [:]) }, freeSpace: { nil })
let unconfirmedRun = runSync { await deleting.run([unconfirmedItem], previews: [:]) }
check(unconfirmedRun.items[0].outcome == .skipped && unconfirmedRun.items[0].message?.contains("wasn't confirmed") == true
      && FileManager.default.fileExists(atPath: cleanHome + "/Unconfirmed/a.bin"), "an unconfirmed permanent command never runs")
let confirmedRun = runSync { await deleting.run([unconfirmedItem], previews: [:], confirmedPermanent: [unconfirmedItem.id]) }
check(confirmedRun.items[0].outcome == .reclaimed && !FileManager.default.fileExists(atPath: cleanHome + "/Unconfirmed/a.bin"),
      "the same command runs once confirmed")

// Script-based tools appear to the kernel as their interpreter, so their arguments identify them.
check(RunningSet.scriptTool(["npm install left-pad"]) == "npm" && RunningSet.scriptTool(["node", "/opt/homebrew/bin/npm", "ci"]) == "npm"
      && RunningSet.scriptTool(["node", "--no-warnings", "/x/npm/bin/npx-cli.js"]) == "npm"
      && RunningSet.scriptTool(["python3", "-m", "pip", "install"]) == "pip" && RunningSet.scriptTool(["Python", "/x/bin/pip3.15"]) == "pip"
      && RunningSet.scriptTool(["/bin/bash", "-p", "/opt/homebrew/Library/Homebrew/brew.sh", "install"]) == "brew"
      && RunningSet.scriptTool(["ruby", "/x/bin/pod", "install"]) == "pod" && RunningSet.scriptTool(["node", "/x/yarn.js"]) == "yarn",
      "npm, pip, Homebrew, CocoaPods and Yarn are recognized inside their interpreters")
check(RunningSet.scriptTool(["node", "/p/app/.yarn/releases/yarn-1.22.19.cjs", "install"]) == "yarn"
      && RunningSet.scriptTool(["node", "/p/yarn-helper.js"]) == "yarn-helper", "a project's own versioned copy of Yarn is recognized")
check(RunningSet.scriptTool(["zsh", "-c", "npm install"]) == nil && RunningSet.scriptTool(["node", "server.js", "npm"]) == "server"
      && RunningSet.scriptTool([]) == nil, "inline code and later arguments don't count as a running tool")
try! "sleep 20\n".write(toFile: cleanHome + "/brew.sh", atomically: true, encoding: .utf8)
let fakeTool = Process()
fakeTool.executableURL = URL(fileURLWithPath: "/bin/bash")
fakeTool.arguments = [cleanHome + "/brew.sh"]
try! fakeTool.run()
usleep(300_000)
check(ProcessBlocker.tool("Homebrew", ["brew"]).isRunning(in: RunningSet.current()), "a live script-based tool blocks its cleanup")
fakeTool.terminate()

// Commands: interruption, timeout, failure, and a missing tool.
func commandCandidate(_ command: CleanupCommand) -> CleanupCandidate {
    CleanupCandidate(group: "packageCaches", title: command.display, detail: "", method: .command(command), path: cleanHome + "/Important",
                     allowedParent: cleanHome + "/Important", estimatedSize: 0, modified: nil, minimumIdle: 0, consequence: "",
                     blockers: command.blockers, selectedByDefault: true)
}
func commandExecutor(_ executable: String, _ arguments: [String], timeout: TimeInterval = 60) -> CleanupExecutor {
    CleanupExecutor(home: cleanHome, running: { RunningSet() }, trash: fakeTrasher,
                    resolve: { _ in ResolvedCommand(executable: executable, arguments: arguments, environment: [:]) },
                    freeSpace: { nil }, commandTimeout: timeout)
}
let started = Date()
let interrupted = runSync { () -> CleanupRun in
    let task = Task { await commandExecutor("/bin/sleep", ["30"]).run([commandCandidate(.npmCacheClean)], previews: [:], confirmedPermanent: ["command:npmCacheClean"]) }
    try? await Task.sleep(for: .milliseconds(500))
    task.cancel()
    return await task.value
}
check(interrupted.items.first?.outcome == .interrupted && Date().timeIntervalSince(started) < 10, "stopping terminates a running command")
let preStarted = Date()
let preCancelled = runSync { () -> (CommandRunner.Status, String) in
    let task = Task { () -> (CommandRunner.Status, String) in
        withUnsafeCurrentTask { $0?.cancel() }
        let result = await CommandRunner.run(ResolvedCommand(executable: "/bin/sleep", arguments: ["30"], environment: [:]), timeout: 60)
        return (result.status, result.output)
    }
    return await task.value
}
check(preCancelled.0 == .interrupted && Date().timeIntervalSince(preStarted) < 10,
      "a stop that arrives just before a command launches still terminates it")
let timedOut = runSync { await commandExecutor("/bin/sleep", ["30"], timeout: 0.5).run([commandCandidate(.uvCacheClean)], previews: [:], confirmedPermanent: ["command:uvCacheClean"]) }
check(timedOut.items.first?.outcome == .interrupted && timedOut.items.first?.message?.contains("Stopped after") == true,
      "a command that runs too long is stopped")
let failedCommand = runSync { await commandExecutor("/usr/bin/false", []).run([commandCandidate(.goCleanCache)], previews: [:], confirmedPermanent: ["command:goCleanCache"]) }
let missingTool = runSync { await executor.run([commandCandidate(.homebrewCleanup)], previews: [:], confirmedPermanent: ["command:homebrewCleanup"]) }
check(failedCommand.items.first?.outcome == .failed && missingTool.items.first?.outcome == .skipped
      && missingTool.items.first?.message?.contains("brew cleanup --prune=all") == true,
      "failed commands and missing tools are reported, with the command to run by hand")

// A command that removes part of its folder and then fails, with a wildly wrong estimate.
put("Partial/a.bin", kilobytes: 512); put("Partial/b.bin", kilobytes: 512)
let partialItem = CleanupCandidate(group: "packageCaches", title: "partial", detail: "", method: .command(.uvCacheClean), path: cleanHome + "/Partial",
    allowedParent: cleanHome + "/Partial", estimatedSize: 900 << 30, modified: nil, minimumIdle: 0, consequence: "", blockers: [], selectedByDefault: false)
let partialRun = runSync { await commandExecutor("/bin/rm", [cleanHome + "/Partial/a.bin", cleanHome + "/Partial/missing.bin"])
    .run([partialItem], previews: [:], confirmedPermanent: [partialItem.id]) }
check(partialRun.items[0].outcome == .failed && partialRun.items[0].bytes >= 500_000 && partialRun.items[0].bytes < 600_000
      && partialRun.reclaimed == partialRun.items[0].bytes && partialRun.problems.count == 1
      && FileManager.default.fileExists(atPath: cleanHome + "/Partial/b.bin"),
      "a partly failed command reports what it really removed, not the estimate")
// A batch where the middle item loses permission after the preview: the rest still completes.
for name in ["P1", "P2", "P3"] { put("Perm/\(name)/x/f.bin") }
let permItems = ["P1", "P2", "P3"].map { derivedCandidate("x", idle: 0, blockers: [], parent: cleanHome + "/Perm/\($0)") }
let permPreviews = Dictionary(uniqueKeysWithValues: permItems.map { ($0.id, guardCheck($0)) })
chmod(cleanHome + "/Perm/P2", 0o555)
let permRun = runSync { await executor.run(permItems, previews: permPreviews) }
check(permRun.items.map(\.outcome) == [.movedToTrash, .skipped, .movedToTrash]
      && permRun.items[1].message?.contains("permission") == true
      && FileManager.default.fileExists(atPath: cleanHome + "/Perm/P2/x/f.bin"),
      "losing permission after the review skips only that item")
chmod(cleanHome + "/Perm/P2", 0o755)
// A scan estimate that is far off: results report the measured size.
put("Wrong/x/f.bin", kilobytes: 256)
let wrongItem = CleanupCandidate(group: "derivedData", title: "wrong", detail: "", method: .trash, path: cleanHome + "/Wrong/x",
    allowedParent: cleanHome + "/Wrong", estimatedSize: 50 << 30, modified: nil, minimumIdle: 0, consequence: "", blockers: [], selectedByDefault: true)
let wrongRun = runSync { await executor.run([wrongItem], previews: [wrongItem.id: guardCheck(wrongItem)]) }
check(wrongRun.movedToTrash >= 256 * 1024 && wrongRun.movedToTrash < 1 << 20, "a wrong estimate never becomes the reported result")

// One real Move to Trash of a 4 KB fixture, then that exact Trash item is removed again.
let realExecutor = CleanupExecutor(home: cleanHome, running: { RunningSet() }, freeSpace: { nil })
let realRun = runSync { await realExecutor.run([derivedCandidate("f.bin", idle: 0, blockers: [], parent: cleanHome + "/RealTrash")], previews: [:]) }
let trashed = realRun.items.first?.trashPath
check(realRun.items.first?.outcome == .movedToTrash && trashed?.contains("/.Trash/") == true
      && trashed.map { FileManager.default.fileExists(atPath: $0) } == true, "a real Move to Trash lands in your Trash")
if let trashed, trashed.contains("/.Trash/"), (trashed as NSString).lastPathComponent.hasPrefix("f") {
    try? FileManager.default.removeItem(atPath: trashed)
}
chmod(cleanHome + "/Locked", 0o755)
try? FileManager.default.removeItem(atPath: cleanHome)

// History: hourly disk samples, growth detection, persistence.
var trend = StorageHistoryData()
let t0 = Date(timeIntervalSince1970: 2_000_000_000)
check(StorageTrends.record(DiskReading(total: 100, available: 50), into: &trend, now: t0)
      && !StorageTrends.record(DiskReading(total: 100, available: 49), into: &trend, now: t0.addingTimeInterval(600))
      && StorageTrends.record(DiskReading(total: 100, available: 48), into: &trend, now: t0.addingTimeInterval(3700)),
      "disk samples are recorded at most hourly")
let growing = [LocationSample(date: t0, source: .check, sizes: ["/a": 10 * gb, "/a/b": 2 * gb, "/steady": 5 * gb]),
               LocationSample(date: t0.addingTimeInterval(2 * 86_400), source: .check,
                              sizes: ["/a": 14 * gb, "/a/b": 6 * gb, "/steady": 5 * gb])]
let findings = StorageTrends.growth(growing, now: t0.addingTimeInterval(2 * 86_400))
check(findings.map(\.key) == ["/a/b"] && StorageTrends.change(of: "/a", in: growing, over: 86_400) == Int64(4 * gb),
      "fast growth is flagged at the most specific folder; steady folders are not")
let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseHistoryCheck-\(getpid()).json")
let historyFile = JSONFileStore<StorageHistoryData>(url: storeURL)
trend.cleanups = [batchRun]
try! historyFile.save(trend)
let reloaded = historyFile.load()
let permissions = (try? FileManager.default.attributesOfItem(atPath: storeURL.path)[.posixPermissions] as? Int) ?? 0
check(reloaded?.disk.count == 2 && reloaded?.cleanups.first?.items.count == 5 && permissions == 0o600,
      "history and the cleanup log persist privately (0600)")
try? FileManager.default.removeItem(at: storeURL)
let cost = runSync { () -> MeasurementCost? in
    let start = MeasurementCost.Usage.now()
    _ = await StorageScanner().scan(roots: [NSHomeDirectory() + "/Library/Logs"])
    return MeasurementCost.between(start, MeasurementCost.Usage.now())
}
check(cost.map { $0.cpuSeconds >= 0 && $0.wallSeconds > 0 && $0.peakMemory > 0 } == true, "measurement cost is readable")

// Live read-only scan of a small real folder, compared with du.
let logs = NSHomeDirectory() + "/Library/Logs"
let liveScan = scanSync(StorageScanner(), roots: [logs])
let du = Process()
let duPipe = Pipe()
du.executableURL = URL(fileURLWithPath: "/usr/bin/du")
du.arguments = ["-sk", logs]
du.standardOutput = duPipe
du.standardError = FileHandle.nullDevice
try! du.run()
let duOutput = String(decoding: duPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
du.waitUntilExit()
let duBytes = Double(duOutput.split(separator: "\t").first.flatMap { Double($0) } ?? 0) * 1024
let scanned = Double(liveScan.roots.first?.size ?? 0)
check(duBytes > 0 && abs(scanned - duBytes) <= max(duBytes * 0.05, 4_000_000),
      "live scan of ~/Library/Logs agrees with du (\(Int(scanned)) vs \(Int(duBytes)) bytes)")
check(SystemSampler.readDisk().map { $0.usable >= $0.available && $0.used <= $0.total } == true,
      "live disk reading includes purgeable space consistently")

// The whole path on a synthetic home folder: scan, plan, tick everything, confirm everything, run. Only listed items may move.
let wholeHome = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulseWholeHome-\(getpid())").resolvingSymlinksInPath().path
try? FileManager.default.removeItem(atPath: wholeHome)
func place(_ relative: String, megabytes: Int = 0, text: String = "x") {
    let path = wholeHome + "/" + relative
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let data = megabytes > 0 ? Data(repeating: 5, count: megabytes << 20) : Data(text.utf8)
    FileManager.default.createFile(atPath: path, contents: data)
    try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-9 * 86_400)], ofItemAtPath: path)
}
let rebuildable = ["Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyz", "Documents/Code/App/DerivedData",
                   "Documents/Code/Crate/target", "Library/Caches/Yarn"]
place(rebuildable[0] + "/Build/app.o", megabytes: 12)
place(rebuildable[1] + "/Build/app.o", megabytes: 12)
place("Documents/Code/Crate/Cargo.toml")
place(rebuildable[2] + "/debug/crate.o", megabytes: 12)
place(rebuildable[3] + "/v6/pad.tgz", megabytes: 52)
// Personal files, and folders that only look rebuildable.
place("Documents/report.pages", megabytes: 21)
place("Desktop/report copy.pages", megabytes: 21)
place("Documents/target/plan.txt", megabytes: 12)
place("Documents/build/plan.txt", megabytes: 12)
place("Pictures/Library.photoslibrary/originals/a.heic", megabytes: 12)
place("Downloads/Installer.dmg", megabytes: 12)
place("Library/Mail/V10/mail.mbox", megabytes: 12)
place("Library/Application Support/App/data.db", megabytes: 12)
place("Library/Caches/com.apple.Safari/cache.db", megabytes: 12)
place(".ssh/id_ed25519")
place("Documents/Code/App/Sources/main.swift")
place("Documents/Code/Shipped/DerivedData/App.ipa", megabytes: 12)
place("Documents/Code/Kept/DerivedData/app.o", megabytes: 12)
place("Documents/Code/Kept/DerivedData/KEEP")
// A link from build output to personal files must not carry them along.
try! FileManager.default.createSymbolicLink(atPath: wholeHome + "/" + rebuildable[1] + "/Docs", withDestinationPath: wholeHome + "/Desktop")
var linkTimes = [timeval(tv_sec: Int(Date().timeIntervalSince1970) - 9 * 86_400, tv_usec: 0), timeval(tv_sec: Int(Date().timeIntervalSince1970) - 9 * 86_400, tv_usec: 0)]
lutimes(wholeHome + "/" + rebuildable[1] + "/Docs", &linkTimes)
func inventory(_ root: String) -> [String: String] {
    var files: [String: String] = [:]
    let walker = FileManager.default.enumerator(atPath: root)!
    while let item = walker.nextObject() as? String {
        guard walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
        let data = FileManager.default.contents(atPath: root + "/" + item) ?? Data()
        files[item] = "\(data.count) \(data.hashValue)"
    }
    return files
}
let wholeBefore = inventory(wholeHome)
let wholeReport = scanSync(StorageScanner(home: wholeHome), roots: [wholeHome])
let wholePlan = CleanupPlanner.candidates(report: wholeReport, inventory: StorageInventory(), now: Date())
let wholeGuard = CleanupGuard(home: wholeHome)
let wholeChecks = Dictionary(uniqueKeysWithValues: wholePlan.map { candidate in
    (candidate.id, runSync { await wholeGuard.check(candidate, running: RunningSet(), now: Date()) })
})
let wholeDefaults = CleanupPlanner.initialSelection(wholePlan, checks: wholeChecks)
check(wholeDefaults == Set([rebuildable[0], rebuildable[3]].map { wholeHome + "/" + $0 }),
      "on a synthetic home, only tool-owned folders start ticked")
let wholeTrash = wholeHome + "-Trash"
try! FileManager.default.createDirectory(atPath: wholeTrash, withIntermediateDirectories: true)
let wholeExecutor = CleanupExecutor(home: wholeHome, running: { RunningSet() }, trash: { url in
    let destination = URL(fileURLWithPath: wholeTrash).appendingPathComponent(UUID().uuidString)
    try FileManager.default.moveItem(at: url, to: destination)
    return destination
}, resolve: { _ in nil }, freeSpace: { 1 })
let wholeRun = runSync { await wholeExecutor.run(wholePlan, previews: wholeChecks, confirmedPermanent: Set(wholePlan.map(\.id))) }
let moved = Set(wholeRun.items.filter { $0.outcome == .movedToTrash }.map(\.path))
// The shipped build is flagged and starts unticked, but it is still your choice, so ticking everything moves it.
let expectedMoves = Set((rebuildable + ["Documents/Code/Shipped/DerivedData"]).map { wholeHome + "/" + $0 })
check(moved == expectedMoves, "ticking everything moves only listed rebuildable folders (\(moved.symmetricDifference(expectedMoves)))")
check(wholeChecks[wholeHome + "/Documents/Code/Shipped/DerivedData"]?.releaseFiles == ["App.ipa"], "the shipped app package is named in the review")
let wholeAfter = inventory(wholeHome)
let untouched = wholeBefore.filter { file, _ in !expectedMoves.contains { (wholeHome + "/" + file).hasPrefix($0 + "/") } }
check(wholeAfter == untouched && untouched.count >= 14, "every other file is still there, unchanged (\(untouched.count) files)")
try? FileManager.default.removeItem(atPath: wholeHome)
try? FileManager.default.removeItem(atPath: wholeTrash)

// Processes are listed only as often as something on screen needs them.
check(ProcessCadence.needed(dashboardVisible: true, pageShowsProcesses: true, panelVisible: false, alertsNeedProcesses: false) == .live
      && ProcessCadence.needed(dashboardVisible: false, pageShowsProcesses: true, panelVisible: true, alertsNeedProcesses: true) == .live,
      "processes on screen are listed with every reading")
check(ProcessCadence.needed(dashboardVisible: true, pageShowsProcesses: false, panelVisible: false, alertsNeedProcesses: false) == .background
      && ProcessCadence.needed(dashboardVisible: false, pageShowsProcesses: true, panelVisible: false, alertsNeedProcesses: true) == .background,
      "other pages and hidden alerts keep a slower process list")
check(ProcessCadence.needed(dashboardVisible: false, pageShowsProcesses: true, panelVisible: false, alertsNeedProcesses: false) == .off
      && ProcessCadence.needed(dashboardVisible: false, pageShowsProcesses: true, panelVisible: true, alertsNeedProcesses: false) == .off,
      "with nothing to show, processes are not listed")
check(!ProcessCadence.off.isDue(at: 100, last: nil) && ProcessCadence.live.isDue(at: 100, last: 99)
      && ProcessCadence.background.isDue(at: 100, last: nil) && !ProcessCadence.background.isDue(at: 100, last: 92)
      && ProcessCadence.background.isDue(at: 100, last: 90), "a background list is refreshed about every 10 seconds")
let schedule = ProcessSchedule()
check(schedule.sampleIfDue() == nil, "a schedule that is off never lists processes")
schedule.setCadence(.background)
check(schedule.sampleIfDue() != nil && schedule.sampleIfDue() == nil, "a background schedule lists once, then waits")
schedule.setCadence(.live)
check(schedule.sampleIfDue()?.readings.contains { $0.cpu != nil } == true, "opening a process page has CPU readings at once")
let memoryAlert = SystemAlert(kind: .memory, isCritical: false, title: "Memory is under pressure", message: "a", shortText: "Memory")
let sameAlert = SystemAlert(kind: .memory, isCritical: false, title: "Memory is under pressure", message: "b", shortText: "Memory")
check(MenuBarItem(alerts: [memoryAlert], isPaused: false, cpu: 10) == MenuBarItem(alerts: [sameAlert], isPaused: false, cpu: 60),
      "a menu bar item showing an alert doesn't change with each reading")
check(MenuBarItem(alerts: [memoryAlert, sameAlert], isPaused: false, cpu: 1).text == "Memory +1"
      && MenuBarItem(alerts: [], isPaused: true, cpu: 1).text == "Paused"
      && MenuBarItem(alerts: [], isPaused: false, cpu: 12).text == "CPU 12%", "menu bar text")

// Read-only smoke checks on the real Mac. No process names or readings are persisted.
let system = SystemSampler()
let processes = ProcessSampler()
let first = system.sample()
check(first.cpu == nil, "initial CPU sample waits for a baseline")
_ = processes.sample()
Thread.sleep(forTimeInterval: 0.3)
let live = system.sample()
let liveProcesses = processes.sample()
check(live.cpu != nil && (0...100).contains(live.cpu!.total), "live CPU counters are readable")
check(live.memory != nil && live.memory!.used <= live.memory!.total && live.memory!.total > 0, "live VM statistics are readable")
check(live.swapUsed != nil, "swap sysctl is readable")
check(live.disk != nil && live.disk!.total > 0, "home volume capacity is readable")
var boot = timeval()
var bootSize = MemoryLayout<timeval>.size
sysctlbyname("kern.boottime", &boot, &bootSize, nil, 0)
check(abs(live.uptime - (Date().timeIntervalSince1970 - Double(boot.tv_sec))) < 60, "uptime counts time asleep")
check(!liveProcesses.enumerationFailed, "process enumeration succeeds")
check(liveProcesses.readings.contains { $0.pid == getpid() && $0.cpu != nil }, "own process CPU and memory are readable")
check(liveProcesses.readings.first { $0.pid == getpid() }?.executablePath?.hasSuffix("/CoreChecks") == true,
      "own executable path is readable")

// Compare against an independent OS CPU clock after a short, bounded amount of real work.
func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
let spinSampler = ProcessSampler()
_ = spinSampler.sample()
let wallStart = ProcessInfo.processInfo.systemUptime
let cpuStart = cpuSeconds()
var spinValue = 0.0
while ProcessInfo.processInfo.systemUptime - wallStart < 0.2 { spinValue += sin(spinValue + 0.1) }
let cpuElapsed = cpuSeconds() - cpuStart
let wallElapsed = ProcessInfo.processInfo.systemUptime - wallStart
let measured = spinSampler.sample().readings.first { $0.pid == getpid() }?.cpu ?? 0
let expected = cpuElapsed / wallElapsed * 100
check(expected > 10 && measured > expected * 0.5 && measured < expected * 1.5,
      "process CPU agrees with getrusage across the native Mach timebase")
check(spinValue.isFinite, "bounded live CPU work completed")
system.reset()
check(system.sample().cpu == nil, "resume resets the CPU baseline")
let costSampler = SystemSampler()
_ = costSampler.sample()
let repeatStart = cpuSeconds()
for _ in 0..<20 { _ = costSampler.sample() }
check(cpuSeconds() - repeatStart < 0.02, "repeated samples don't re-read purgeable storage")
print("PASS: \(checks) core checks (deterministic metric math + read-only live sampling).")
