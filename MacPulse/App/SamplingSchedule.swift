import Foundation

/// How often processes are listed. Listing them all is the most expensive reading, so it follows what is on screen.
enum ProcessCadence: Equatable, Sendable {
    /// Nothing shows processes.
    case off
    /// Kept warm, so an alert can name what is responsible and a page can show readings as soon as it opens.
    case background
    /// Shown on screen: listed with every reading.
    case live

    static let backgroundInterval: TimeInterval = 10

    static func needed(dashboardVisible: Bool, pageShowsProcesses: Bool, panelVisible: Bool,
                       alertsNeedProcesses: Bool) -> ProcessCadence {
        if (dashboardVisible && pageShowsProcesses) || (panelVisible && alertsNeedProcesses) { return .live }
        return dashboardVisible || alertsNeedProcesses ? .background : .off
    }

    func isDue(at time: TimeInterval, last: TimeInterval?) -> Bool {
        switch self {
        case .off: return false
        case .live: return true
        // Half a second of slack, so timer leeway doesn't delay a listing to the next reading.
        case .background: return last.map { time - $0 >= Self.backgroundInterval - 0.5 } ?? true
        }
    }
}

/// Confined to MonitorStore's serial sampling queue.
final class ProcessSchedule: @unchecked Sendable {
    private let sampler = ProcessSampler()
    private var cadence = ProcessCadence.off
    private var last: TimeInterval?

    func setCadence(_ next: ProcessCadence) {
        // Counters from before a gap would average CPU use over the whole gap.
        if cadence == .off { reset() }
        cadence = next
    }

    func reset() {
        sampler.reset()
        last = nil
    }

    func sampleIfDue() -> ProcessSample? {
        let now = ProcessInfo.processInfo.systemUptime
        guard cadence.isDue(at: now, last: last) else { return nil }
        last = now
        return sampler.sample()
    }
}

/// What the menu bar item shows. Compared before publishing, because macOS redraws the item for every display on each change.
struct MenuBarItem: Equatable {
    var hasAlerts = false
    var text = "CPU —"
    var accessibilityLabel = "Mac Pulse CPU —"

    init() {}

    init(alerts: [SystemAlert], isPaused: Bool, cpu: Double?) {
        if let alert = alerts.first {
            hasAlerts = true
            text = alerts.count > 1 ? "\(alert.shortText) +\(alerts.count - 1)" : alert.shortText
            accessibilityLabel = "Mac Pulse: \(alerts.map(\.title).joined(separator: ", "))"
        } else {
            text = isPaused ? "Paused" : "CPU \(MetricFormat.percent(cpu))"
            accessibilityLabel = isPaused ? "Mac Pulse paused" : "Mac Pulse CPU \(MetricFormat.percent(cpu))"
        }
    }
}
