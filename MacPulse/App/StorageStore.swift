import Foundation

/// Runs storage scans off the main thread and keeps the latest results in memory only.
/// Nothing is written to disk and nothing is deleted.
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

    @Published private(set) var disk: DiskReading?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var progress = ScanProgress()
    @Published private(set) var report: StorageReport?
    @Published private(set) var inventory = StorageInventory()
    @Published private(set) var duplicates: [DuplicateGroup]?
    @Published private(set) var suggestions: [StorageSuggestion] = []
    @Published private(set) var areas: [StorageArea] = []

    private var task: Task<Void, Never>?

    init() { refreshDisk() }

    func refreshDisk() {
        disk = SystemSampler.readDisk()
    }

    /// Bytes physically in use (including purgeable), which scanning can account for.
    var usedOnDisk: UInt64? { disk.map { $0.total - min($0.total, $0.available) } }

    func scan() {
        task?.cancel()
        refreshDisk()
        phase = .measuring
        progress = ScanProgress()
        duplicates = nil
        // The store lives as long as the app, so tasks hold it strongly (a main-actor class is Sendable).
        let store = self
        task = Task {
            let scanner = StorageScanner { progress in
                Task { @MainActor in store.apply(progress) }
            }
            let report = await Self.background { await scanner.scan(roots: StorageScanner.defaultRoots()) }
            guard !Task.isCancelled else { return }
            self.phase = .inventory
            let inventory = await Self.background { StorageInventory.gather(report: report) }
            guard !Task.isCancelled else { return }
            self.report = report
            self.inventory = inventory
            self.refreshDisk()
            self.updateAdvice()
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

    /// Runs work at utility priority off the main actor, cancelling it when the calling task is cancelled.
    private static func background<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let inner = Task.detached(priority: .utility, operation: work)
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
    }
}
