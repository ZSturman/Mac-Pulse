import AppKit
import SwiftUI

struct BackgroundTasksView: View {
    @ObservedObject var monitor: MonitorStore
    @State private var audit: BackgroundAudit?
    @State private var isScanning = true
    @State private var refresh = 0
    @State private var search = ""
    @State private var selectedJob: BackgroundJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Background Tasks").font(.system(size: 26, weight: .semibold, design: .rounded))
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(isScanning)
            }
            Text("See which launchd jobs have a process and which are waiting or only installed.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Search by label, executable, Python script, or PID", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search background tasks")
            if let audit {
                jobList(audit)
            } else {
                ProgressView("Reading background tasks…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("For other background permissions, see Login Items & Extensions. To quit a running process, find its PID in Activity Monitor.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Open Login Items & Extensions") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    activityMonitorButton
                }
            }
        }
        .padding(26)
        .task(id: refresh) {
            isScanning = true
            let result = await Task.detached(priority: .utility) { BackgroundAudit.capture() }.value
            guard !Task.isCancelled else { return }
            audit = result
            isScanning = false
        }
        .sheet(item: $selectedJob) { BackgroundJobDetails(job: $0) }
    }

    private func jobList(_ audit: BackgroundAudit) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let jobs = audit.jobs.filter { $0.matches(query) }
        let running = jobs.filter { $0.pid != nil }
        let others = jobs.filter { $0.pid == nil }
        let taskCount = jobs.count == 1 ? "1 task" : "\(jobs.count) tasks"
        let liveReadings = monitor.isPaused ? [] : monitor.ranking(for: .cpu).readings.filter(audit.includes)
        let readings = Dictionary(liveReadings.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(taskCount) · \(running.count) running at scan")
                Spacer()
                Text(isScanning ? "Refreshing…" : "Scanned \(audit.date.formatted(date: .omitted, time: .standard))")
            }
            .font(.caption).foregroundStyle(.secondary)
            if !audit.sessionAvailable {
                Text("Launch session unavailable. Showing launch agent files only.")
                    .font(.caption).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if jobs.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "No jobs found" : "No matches",
                                               systemImage: "list.bullet.rectangle")
                    }
                    ForEach(running + others) { job in
                        jobRow(job, reading: job.pid.flatMap { readings[$0] })
                        Divider().padding(.horizontal, 12)
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func jobRow(_ job: BackgroundJob, reading: ProcessReading?) -> some View {
        Button {
            selectedJob = job
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.label).lineLimit(1).truncationMode(.middle)
                    if let config = job.configurations.first, let target = config.pythonTarget ?? config.executable {
                        let name = (target as NSString).lastPathComponent
                        Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(job.state.title).font(.caption).foregroundStyle(.secondary)
                if let pid = job.pid {
                    Text("PID \(String(pid))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(reading.map { MetricFormat.percent($0.cpu) } ?? "—")
                        .frame(width: 48, alignment: .trailing)
                        .accessibilityLabel("CPU").accessibilityValue(reading.map { MetricFormat.percent($0.cpu) } ?? "Unavailable")
                    Text(reading.map { MetricFormat.bytes($0.memory) } ?? "—")
                        .frame(width: 67, alignment: .trailing)
                        .accessibilityLabel("Resident memory").accessibilityValue(reading.map { MetricFormat.bytes($0.memory) } ?? "Unavailable")
                }
                Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .font(.callout).monospacedDigit()
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show launch details for \(job.label)")
    }
}

private struct BackgroundJobDetails: View {
    let job: BackgroundJob
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(job.label).font(.title2.weight(.semibold)).textSelection(.enabled)
            Text(job.pid.map { "Running at scan · PID \($0)" } ?? job.state.title)
                .foregroundStyle(.secondary).monospacedDigit().textSelection(.enabled)
            if job.configurations.isEmpty {
                Text("The launch session reported this label. Its configuration file was outside the launch agent folders scanned.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(job.configurations, id: \.file) { config in
                            VStack(alignment: .leading, spacing: 7) {
                                detail("Executable", config.executable)
                                detail("Python script or module", config.pythonTarget)
                                detail("Configured triggers", config.triggers.isEmpty
                                       ? "No trigger listed in this file" : config.triggers.joined(separator: "\n"))
                                detail("Launch agent file", config.file.path)
                                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([config.file]) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            HStack {
                if job.pid != nil { activityMonitorButton }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .frame(minHeight: job.configurations.isEmpty ? nil : 360)
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout).textSelection(.enabled)
            }
        }
    }
}

var activityMonitorButton: some View {
    Button("Open Activity Monitor") {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
