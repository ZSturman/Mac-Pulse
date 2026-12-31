import AppKit
import Foundation
import Observation

/// Views redraw only for the properties they read, so each property is written only when something on screen needs it.
/// In particular, the menu bar item is drawn again for every display on each change, even to the same text.
@MainActor
@Observable
final class MonitorStore {
    /// The dashboard's reading. Not updated while its window is hidden.
    private(set) var snapshot: SystemSnapshot?
    /// The menu bar panel's reading. Not updated while the panel is closed.
    private(set) var panelSnapshot: SystemSnapshot?
    private(set) var menuBarItem = MenuBarItem()
    private(set) var hasAlerts = false
    private(set) var history: [HistoryPoint] = []
    private var processRankings: [ProcessOrder: ProcessRanking] = [:]
    private(set) var inaccessibleProcesses = 0
    private(set) var processEnumerationFailed = false
    private(set) var isPaused = false
    private(set) var interval: Double
    private(set) var alerts: [SystemAlert] = []
    /// A page the dashboard should show next, requested from the menu bar panel.
    var requestedPage: MonitorPage?

    @ObservationIgnored private let queue = DispatchQueue(label: "com.local.MacPulse.sampling", qos: .utility)
    @ObservationIgnored private let system = SystemSampler()
    @ObservationIgnored private let processSchedule = ProcessSchedule()
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var latest: SystemSnapshot?
    // History keeps accumulating while hidden; `history` is only republished for a visible dashboard.
    @ObservationIgnored private var recentHistory: [HistoryPoint] = []
    // Starts hidden: the dashboard reports itself once its window is actually on screen.
    @ObservationIgnored private var isDashboardVisible = false
    @ObservationIgnored private var isPanelVisible = false
    @ObservationIgnored private var pageShowsProcesses = true
    @ObservationIgnored private var alertMonitor = AlertMonitor()
    @ObservationIgnored private var processCadence = ProcessCadence.off
    // Rank changes across a gap in live readings would be misleading highlights.
    @ObservationIgnored private var skipsNextRises = true

    init() {
        let saved = AppSettings.defaults.double(forKey: "sampleInterval")
        interval = [1.0, 2.0, 5.0].contains(saved) ? saved : 2
        startSampling()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.startSampling() }
        }
    }

    deinit {
        timer?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func setInterval(_ seconds: Double) {
        guard [1.0, 2.0, 5.0].contains(seconds), seconds != interval else { return }
        interval = seconds
        AppSettings.defaults.set(seconds, forKey: "sampleInterval")
        startSampling()
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            // Paused readings cannot confirm a condition is still present.
            alertMonitor.reset()
            alerts = []
        }
        updateMenuBarItem()
        startSampling()
    }

    func clearHistory() {
        recentHistory.removeAll()
        history.removeAll()
    }

    func ranking(for order: ProcessOrder) -> ProcessRanking {
        processRankings[order] ?? ProcessRanking()
    }

    /// Called when the dashboard window becomes visible, or is closed, minimized, covered, or moved off screen.
    /// While hidden, the store skips process enumeration and stops republishing dashboard state,
    /// so the monitor does not spend CPU redrawing a window nobody can see.
    func setDashboardVisible(_ visible: Bool) {
        guard visible != isDashboardVisible else { return }
        isDashboardVisible = visible
        if visible {
            snapshot = latest
            history = recentHistory
        }
        startSampling(resetSystem: false)
    }

    /// Called when the menu bar panel opens or closes.
    func setPanelVisible(_ visible: Bool) {
        guard visible != isPanelVisible else { return }
        isPanelVisible = visible
        if visible { panelSnapshot = latest }
        updateProcessCadence()
    }

    /// Pages without process readings don't need them refreshed at the full rate.
    func setPageShowsProcesses(_ shows: Bool) {
        guard shows != pageShowsProcesses else { return }
        pageShowsProcesses = shows
        updateProcessCadence()
    }

    private func updateMenuBarItem() {
        let item = MenuBarItem(alerts: alerts, isPaused: isPaused, cpu: latest?.cpu?.total)
        if item != menuBarItem { menuBarItem = item }
        if item.hasAlerts != hasAlerts { hasAlerts = item.hasAlerts }
    }

    private var cpuAlertThreshold: Double {
        let saved = AppSettings.defaults.double(forKey: "cpuAlertThreshold")
        return saved > 0 ? saved : 85
    }

    private var storageAlertThreshold: UInt64 {
        let saved = AppSettings.defaults.double(forKey: "storageAlertThreshold")
        return saved > 0 ? UInt64(saved * 1_000_000_000) : AlertMonitor.storageLimit
    }

    /// While CPU, memory, or thermal alerts are active, process readings show what is responsible.
    private var alertsNeedProcesses: Bool { alerts.contains { $0.kind.involvesProcesses } }

    private func updateProcessCadence() {
        let cadence = ProcessCadence.needed(dashboardVisible: isDashboardVisible, pageShowsProcesses: pageShowsProcesses,
                                            panelVisible: isPanelVisible, alertsNeedProcesses: alertsNeedProcesses)
        guard cadence != processCadence else { return }
        if cadence == .off {
            processRankings = [:]
        } else {
            skipsNextRises = true
        }
        processCadence = cadence
        let schedule = processSchedule
        queue.async { schedule.setCadence(cadence) }
    }

    private func startSampling(resetSystem: Bool = true) {
        generation += 1
        let currentGeneration = generation
        timer?.cancel()
        timer = nil
        guard !isPaused else { return }
        let system = system
        let processSchedule = processSchedule
        updateProcessCadence()
        skipsNextRises = true
        queue.async {
            if resetSystem {
                system.reset()
                processSchedule.reset()
            }
        }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(150))
        source.setEventHandler { [weak self] in
            let snapshot = system.sample()
            let processes = processSchedule.sampleIfDue()
            let sampleTime = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration, !self.isPaused else { return }
                self.latest = snapshot
                self.recentHistory.append(HistoryPoint(date: snapshot.date, cpu: snapshot.cpu?.total,
                                                       memory: snapshot.memory?.percent))
                let cutoff = snapshot.date.addingTimeInterval(-300)
                self.recentHistory.removeAll { $0.date < cutoff }
                if self.recentHistory.count > 301 { self.recentHistory.removeFirst(self.recentHistory.count - 301) }
                let announced = self.alertMonitor.update(with: snapshot, at: sampleTime, cpuThreshold: self.cpuAlertThreshold,
                                                                storageThreshold: self.storageAlertThreshold)
                if self.alerts != self.alertMonitor.alerts { self.alerts = self.alertMonitor.alerts }
                AlertNotifier.shared.post(announced)
                self.updateMenuBarItem()
                if self.isDashboardVisible {
                    self.snapshot = snapshot
                    self.history = self.recentHistory
                }
                if self.isPanelVisible { self.panelSnapshot = snapshot }
                if let processes, self.processCadence != .off {
                    let skipsRises = self.skipsNextRises
                    self.skipsNextRises = false
                    self.processRankings = Dictionary(uniqueKeysWithValues: ProcessOrder.allCases.map { order in
                        let previous = skipsRises ? ProcessRanking() : self.ranking(for: order)
                        return (order, previous.updated(with: processes.readings, order: order, at: sampleTime))
                    })
                    if self.inaccessibleProcesses != processes.inaccessible { self.inaccessibleProcesses = processes.inaccessible }
                    if self.processEnumerationFailed != processes.enumerationFailed { self.processEnumerationFailed = processes.enumerationFailed }
                }
                self.updateProcessCadence()
            }
        }
        timer = source
        source.resume()
    }
}
