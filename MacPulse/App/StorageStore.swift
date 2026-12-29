import Foundation
import OSLog

/// Where storage work happens. Debug builds can point it at a disposable fixture for UI tests
/// (`-MacPulseStorageFixture <folder>`): then only that folder is scanned and cleaned, the Trash is a folder
/// inside it, no commands run, and no simulator or Time Machine information is gathered. The running-process
/// check uses a simulated list (`-MacPulseFixtureRunning name,name`, default none) so the test harness itself
/// (xcodebuild) doesn't block the fixture cleanup, and blocking can be tested deterministically.
struct StorageEnvironment: Sendable {
    var home = NSHomeDirectory()
    var roots: [String]?
    var historyStore = JSONFileStore<StorageHistoryData>.applicationSupport("storage-history.json")
    var isFixture = false
    var running: @Sendable () -> RunningSet = { RunningSet.current() }

    static var current: StorageEnvironment {
        #if DEBUG
        if let fixture = UserDefaults.standard.string(forKey: "MacPulseStorageFixture"), fixture.hasPrefix("/") {
            let names = (UserDefaults.standard.string(forKey: "MacPulseFixtureRunning") ?? "")
                .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let simulated = RunningSet(names: Set(names), bundleIDs: [])
            return StorageEnvironment(home: fixture, roots: [fixture],
                                      historyStore: JSONFileStore(url: URL(fileURLWithPath: fixture + "/.MacPulseHistory.json")),
                                      isFixture: true, running: { simulated })
        }
        #endif
        return StorageEnvironment()
    }

    func makeExecutor() -> CleanupExecutor {
        guard isFixture else { return CleanupExecutor(home: home, running: running) }
        let trash = home + "/.FakeTrash"
        return CleanupExecutor(home: home, running: running, trash: { url in
            try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
            let destination = URL(fileURLWithPath: trash).appendingPathComponent(url.lastPathComponent + "-" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }, resolve: { _ in nil })
    }
}

/// Runs storage scans and cleanups off the main thread. Scan results stay in memory; storage history and the
/// cleanup log are kept in a small local file in Application Support.
@MainActor
final class StorageStore: ObservableObject {
    enum Phase: Equatable {
        case idle, measuring, inventory, duplicates(Double), done, cancelled
        var isRunning: Bool {
            switch self {
            case .measuring, .inventory, .duplicates: return true
            default: return false
            }
        }
    }

    /// One cleanup from review to result.
    struct CleanupSession: Identifiable {
        enum Stage {
            case checking, reviewing, running(index: Int, title: String), finished(CleanupRun)
        }
        let id = UUID()
        let candidates: [CleanupCandidate]
        var checks: [String: CleanupCheck] = [:]
        var selected: Set<String> = []
        var stage = Stage.checking

        var selectedCandidates: [CleanupCandidate] { candidates.filter { selected.contains($0.id) } }
        var isBusy: Bool {
            switch stage {
            case .checking, .running: return true
            default: return false
            }
        }
    }

    @Published private(set) var disk: DiskReading?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var progress = ScanProgress()
    @Published private(set) var report: StorageReport?
    @Published private(set) var inventory = StorageInventory()
    @Published private(set) var duplicates: [DuplicateGroup]?
    @Published private(set) var suggestions: [StorageSuggestion] = []
    @Published private(set) var areas: [StorageArea] = []
    @Published private(set) var candidates: [CleanupCandidate] = []
    @Published var cleanup: CleanupSession?
    @Published private(set) var history = StorageHistoryData()
    @Published private(set) var isCheckingLocations = false

    private static let log = Logger(subsystem: "com.local.MacPulse", category: "storage")
    private let historyStore: JSONFileStore<StorageHistoryData>
    let environment: StorageEnvironment
    private var task: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    private var timer: Timer?

    init(environment: StorageEnvironment = .current) {
        self.environment = environment
        historyStore = environment.historyStore
        history = historyStore.load() ?? StorageHistoryData()
        refreshDisk()
        guard !environment.isFixture else { return }
        // Cheap: one capacity read every 30 minutes, a sample at most hourly, tracked folders at most daily.
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicCheck() }
        }
        timer?.tolerance = 5 * 60
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            self?.periodicCheck()
        }
    }

    func refreshDisk() {
        disk = SystemSampler.readDisk()
        if let disk, StorageTrends.record(disk, into: &history, now: Date()) { saveHistory() }
    }

    /// Bytes physically in use (including purgeable), which scanning can account for.
    var usedOnDisk: UInt64? { disk.map { $0.total - min($0.total, $0.available) } }

    var growth: [GrowthFinding] { StorageTrends.growth(history.locations, now: Date()) }

    // MARK: Scanning

    func scan() {
        task?.cancel()
        refreshDisk()
        phase = .measuring
        progress = ScanProgress()
        duplicates = nil
        // The store lives as long as the app, so tasks hold it strongly (a main-actor class is Sendable).
        let store = self
        task = Task {
            let scanner = StorageScanner(home: store.environment.home) { progress in
                Task { @MainActor in store.apply(progress) }
            }
            let start = MeasurementCost.Usage.now()
            let roots = environment.roots ?? StorageScanner.defaultRoots()
            let report = await Self.background { await scanner.scan(roots: roots) }
            guard !Task.isCancelled else { return }
            self.phase = .inventory
            let isFixture = environment.isFixture
            let inventory = await Self.background { isFixture ? StorageInventory() : StorageInventory.gather(report: report) }
            guard !Task.isCancelled else { return }
            self.report = report
            self.inventory = inventory
            self.refreshDisk()
            self.updateAdvice()
            var sample = LocationSample(date: Date(), source: .scan, sizes: StorageTrends.sizes(report: report, areas: self.areas))
            sample.cost = MeasurementCost.between(start, MeasurementCost.Usage.now())
            StorageTrends.record(sample, into: &self.history, now: Date())
            self.saveHistory()
            self.phase = .duplicates(0)
            let candidates = report.duplicateCandidates
            let groups = await Self.background {
                DuplicateFinder.find(candidates) { fraction in
                    Task { @MainActor in
                        if case .duplicates = store.phase { store.phase = .duplicates(fraction) }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            self.duplicates = groups
            self.updateAdvice()
            self.phase = .done
        }
    }

    /// Runs work off the main actor, cancelling it when the calling task is cancelled.
    private static func background<T: Sendable>(priority: TaskPriority = .utility,
                                                _ work: @escaping @Sendable () async -> T) async -> T {
        let inner = Task.detached(priority: priority, operation: work)
        return await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
    }

    private func apply(_ progress: ScanProgress) {
        guard phase == .measuring, progress.files >= self.progress.files else { return }
        self.progress = progress
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = report == nil ? .cancelled : .done
    }

    private func updateAdvice() {
        guard let report else { return }
        let advisor = StorageAdvisor(report: report, inventory: inventory, duplicates: duplicates, disk: disk, now: Date())
        suggestions = advisor.suggestions()
        areas = advisor.areas()
        candidates = CleanupPlanner.shown(CleanupPlanner.candidates(report: report, inventory: inventory, now: Date()),
                                          suggestions: suggestions)
    }

    // MARK: Trends

    private func periodicCheck() {
        refreshDisk()
        // Skip in Low Power Mode; the daily check reads about a gigabyte of folder metadata.
        guard StorageTrends.isCheckDue(history, now: Date()), !phase.isRunning, !isCheckingLocations, cleanup == nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        measureTrackedLocations()
    }

    /// Measures the tracked growth-prone folders at background priority (no full scan).
    func measureTrackedLocations() {
        guard !isCheckingLocations else { return }
        isCheckingLocations = true
        Task {
            let home = environment.home
            let sample = await Self.background(priority: .background) { await StorageTrends.measureTracked(home: home) }
            StorageTrends.record(sample, into: &history, now: Date())
            saveHistory()
            isCheckingLocations = false
            if let cost = sample.cost {
                Self.log.notice("Tracked folders measured: \(cost.wallSeconds, format: .fixed(precision: 1), privacy: .public) s wall, \(cost.cpuSeconds, format: .fixed(precision: 2), privacy: .public) s CPU, \(cost.diskReadBytes, privacy: .public) bytes read")
            }
        }
    }

    private func saveHistory() {
        do { try historyStore.save(history) } catch {
            Self.log.error("Could not save storage history: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Cleanup

    func candidates(for group: String) -> [CleanupCandidate] { candidates.filter { $0.group == group } }

    func candidate(at path: String) -> CleanupCandidate? { candidates.first { $0.path == path && $0.method == .trash } }

    /// Opens a review of `items`. Each is checked now; only allowed items can be selected.
    func reviewCleanup(_ items: [CleanupCandidate]) {
        guard cleanup?.isBusy != true, !items.isEmpty else { return }
        let session = CleanupSession(candidates: items)
        let id = session.id
        cleanup = session
        let cleanupGuard = CleanupGuard(home: environment.home)
        let currentRunning = environment.running
        Task {
            let checks = await Self.background {
                let running = currentRunning()
                var checks: [String: CleanupCheck] = [:]
                for item in items {
                    checks[item.id] = await cleanupGuard.check(item, running: running, now: Date())
                }
                return checks
            }
            guard var current = cleanup, current.id == id else { return }
            current.checks = checks
            current.selected = CleanupPlanner.initialSelection(items, checks: checks)
            current.stage = .reviewing
            cleanup = current
        }
    }

    func setSelected(_ id: String, _ selected: Bool) {
        guard var current = cleanup, case .reviewing = current.stage, current.checks[id]?.isAllowed == true else { return }
        if selected { current.selected.insert(id) } else { current.selected.remove(id) }
        cleanup = current
    }

    /// Performs the selected items after the user confirmed them in the review. Permanent commands also need the
    /// second confirmation; without it they are skipped.
    func performCleanup(permanentConfirmed: Bool = false) {
        guard var session = cleanup, case .reviewing = session.stage else { return }
        let items = session.selectedCandidates
        guard !items.isEmpty else { return }
        let previews = session.checks
        let confirmed = permanentConfirmed ? Set(items.filter { !$0.method.isRecoverable }.map(\.id)) : []
        session.stage = .running(index: 0, title: items[0].title)
        cleanup = session
        let id = session.id
        let store = self
        cleanupTask = Task {
            let executor = environment.makeExecutor()
            let run = await Self.background {
                await executor.run(items, previews: previews, confirmedPermanent: confirmed) { index, candidate in
                    Task { @MainActor in
                        guard var current = store.cleanup, current.id == id, case .running = current.stage else { return }
                        current.stage = .running(index: index, title: candidate.title)
                        store.cleanup = current
                    }
                }
            }
            Self.log.notice("Cleanup finished: \(run.items.count, privacy: .public) items, \(run.problems.count, privacy: .public) not completed")
            history.cleanups.append(run)
            saveHistory()
            if var current = cleanup, current.id == id {
                current.stage = .finished(run)
                cleanup = current
            }
            await refreshAfterCleanup(items: items, run: run)
        }
    }

    /// Stops after the current item; a running command is terminated.
    func stopCleanup() { cleanupTask?.cancel() }

    func dismissCleanup() {
        guard cleanup?.isBusy != true else { return }
        cleanup = nil
    }

    /// Rescans only the folders a cleanup touched, then refreshes suggestions.
    private func refreshAfterCleanup(items: [CleanupCandidate], run: CleanupRun) async {
        refreshDisk()
        guard let report else { return }
        let done = Set(run.items.filter { [.movedToTrash, .reclaimed, .interrupted, .failed].contains($0.outcome) }.map(\.path))
        let touched = items.filter { done.contains($0.path) }
        guard !touched.isEmpty else { return }
        let removed = touched.filter { $0.method == .trash && !FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
        let folders = Array(Set(touched.map { $0.method == .trash ? $0.allowedParent : $0.path }))
        let home = report.home
        let rescanned = await Self.background {
            await StorageScanner(home: home).scan(roots: folders.filter { FileManager.default.fileExists(atPath: $0) }).roots
        }
        let updated = report.updating(rescanned: rescanned, removed: removed)
        if touched.contains(where: { $0.method != .trash }) && !environment.isFixture {
            inventory = await Self.background { StorageInventory.gather(report: updated) }
        }
        self.report = updated
        if let duplicates {
            self.duplicates = duplicates.filter { group in
                !group.files.contains { file in removed.contains { file.path == $0 || file.path.hasPrefix($0 + "/") } }
            }
        }
        updateAdvice()
    }
}
