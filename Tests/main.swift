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
/// Keeps this file synchronous while running a scan, which is async.
func scanSync(_ scanner: StorageScanner, roots: [String]) -> StorageReport {
    final class Box: @unchecked Sendable { var report: StorageReport? }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.report = await scanner.scan(roots: roots)
        done.signal()
    }
    done.wait()
    return box.report!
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
try? FileManager.default.removeItem(atPath: fixture)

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
print("PASS: \(checks) core checks (deterministic metric math + read-only live sampling).")
