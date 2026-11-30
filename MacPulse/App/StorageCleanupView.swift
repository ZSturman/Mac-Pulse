import AppKit
import Charts
import SwiftUI

/// Review → confirm → progress → results for one cleanup.
struct CleanupSheet: View {
    @ObservedObject var storage: StorageStore
    @State private var confirmingPermanent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let session = storage.cleanup {
                switch session.stage {
                case .checking:
                    Text("Review cleanup").font(.title2.weight(.semibold))
                    ProgressView("Checking each item, and whether related apps are running…")
                        .frame(maxWidth: .infinity, minHeight: 160)
                    HStack { Spacer(); Button("Cancel") { storage.cleanup = nil }.keyboardShortcut(.cancelAction) }
                case .reviewing:
                    review(session)
                case .running(let index, let title):
                    Text("Cleaning up…").font(.title2.weight(.semibold))
                    ProgressView(value: Double(index), total: Double(max(1, session.selectedCandidates.count)))
                    Text("\(index + 1) of \(session.selectedCandidates.count): \(title)").font(.callout).lineLimit(1)
                    Text("Each item is checked again right before it changes. Stopping finishes the current item (or ends a running command) and leaves the rest untouched.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(); Button("Stop") { storage.stopCleanup() } }
                case .finished(let run):
                    results(run)
                }
            }
        }
        .padding(22)
        .frame(width: 680)
        .frame(minHeight: 260, maxHeight: 680)
    }

    // MARK: Review

    private func review(_ session: StorageStore.CleanupSession) -> some View {
        let selected = session.selectedCandidates
        let trash = selected.filter(\.method.isRecoverable)
        let permanent = selected.filter { !$0.method.isRecoverable }
        let size = { (items: [CleanupCandidate]) in items.reduce(0) { $0 + (session.checks[$1.id]?.size ?? $1.estimatedSize) } }
        let groups = Dictionary(grouping: session.candidates, by: \.group)
        let order = session.candidates.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Review cleanup").font(.title2.weight(.semibold))
            HStack(spacing: 10) {
                summaryChip("Move to Trash", detail: "\(trash.count) · \(MetricFormat.disk(size(trash)))",
                            note: "Recoverable until you empty the Trash", color: .green, icon: "trash")
                if !groups.values.joined().allSatisfy(\.method.isRecoverable) {
                    summaryChip("Cleanup commands", detail: "\(permanent.count) · \(MetricFormat.disk(size(permanent)))",
                                note: "Permanent; can't be undone", color: .orange, icon: "terminal")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(order, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(storage.suggestions.first { $0.id == group }?.title ?? group).font(.headline)
                            ForEach(groups[group] ?? []) { candidate in
                                CandidateRow(candidate: candidate, check: session.checks[candidate.id],
                                             selected: session.selected.contains(candidate.id)) { storage.setSelected(candidate.id, $0) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 420)
            Text("Only checked items change. Each is checked again just before it runs; anything that changed, started being used, or became risky is skipped. Mac Pulse never empties the Trash.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { storage.dismissCleanup() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(primaryTitle(trash: trash.count, permanent: permanent.count)) {
                    if permanent.isEmpty { storage.performCleanup() } else { confirmingPermanent = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("confirmCleanup")
            }
        }
        .confirmationDialog("Run \(permanent.count) permanent cleanup command\(permanent.count == 1 ? "" : "s")?",
                            isPresented: $confirmingPermanent) {
            Button("Run Commands and Clean Up", role: .destructive) { storage.performCleanup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(permanent.map(\.method.title).joined(separator: "\n") + "\n\nThese delete data directly instead of moving it to the Trash. The tools recreate it when needed.")
        }
    }

    private func primaryTitle(trash: Int, permanent: Int) -> String {
        if permanent == 0 { return trash == 1 ? "Move 1 Item to Trash" : "Move \(trash) Items to Trash" }
        return "Clean Up \(trash + permanent) Item\(trash + permanent == 1 ? "" : "s")…"
    }

    private func summaryChip(_ title: String, detail: String, note: String, color: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(detail).font(.title3.weight(.medium)).monospacedDigit()
            Text(note).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Results

    private func results(_ run: CleanupRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(run.problems.isEmpty ? "Cleanup finished" : "Cleanup finished with \(run.problems.count) item\(run.problems.count == 1 ? "" : "s") not completed")
                .font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Moved to Trash").foregroundStyle(.secondary)
                    Text(MetricFormat.disk(run.movedToTrash)).monospacedDigit()
                    Text("Still on disk until you empty the Trash. Clones and hard links can free less.").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Removed by commands").foregroundStyle(.secondary)
                    Text(MetricFormat.disk(run.reclaimed)).monospacedDigit()
                    Text("Measured by rescanning the affected folders.").font(.caption).foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Estimated beforehand").foregroundStyle(.secondary)
                    Text(MetricFormat.disk(run.estimated)).monospacedDigit()
                    Text("")
                }
                if let change = run.freeSpaceChange {
                    GridRow {
                        Text("Free space change").foregroundStyle(.secondary)
                        Text((change >= 0 ? "+" : "−") + MetricFormat.disk(UInt64(abs(change)))).monospacedDigit()
                        Text("Other activity on your Mac also affects this.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(run.items) { item in
                        ResultRow(item: item)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 320)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if run.movedToTrash > 0 {
                    Button("Show Trash") { NSWorkspace.shared.open(URL(fileURLWithPath: storage.environment.home + (storage.environment.isFixture ? "/.FakeTrash" : "/.Trash"))) }
                        .help("Check what was moved. Empty the Trash yourself when you're ready to free the space.")
                }
                Spacer()
                Button("Done") { storage.dismissCleanup() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct CandidateRow: View {
    let candidate: CleanupCandidate
    let check: CleanupCheck?
    let selected: Bool
    let toggle: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { selected }, set: toggle))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(check?.isAllowed != true)
                .accessibilityLabel("Include \(candidate.title)")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(candidate.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(MetricFormat.disk(check?.size ?? candidate.estimatedSize)).monospacedDigit()
                }
                Text(candidate.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack(spacing: 6) {
                    if candidate.method.isRecoverable {
                        Label("Move to Trash", systemImage: "trash").foregroundStyle(.green)
                    } else {
                        Label("Runs \(candidate.method.title) · permanent", systemImage: "terminal").foregroundStyle(.orange)
                    }
                    if let check, check.itemCount > 0 { Text("· \(check.itemCount.formatted()) files") }
                    if let modified = check?.modified ?? candidate.modified {
                        Text("· changed \(modified.formatted(.relative(presentation: .named)))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(candidate.consequence).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let refusal = check?.refusal {
                    Label(refusal, systemImage: "lock.fill").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        .opacity(check?.isAllowed == false ? 0.75 : 1)
    }
}

private struct ResultRow: View {
    let item: CleanupItemResult

    private var icon: (String, Color) {
        switch item.outcome {
        case .movedToTrash, .reclaimed: return ("checkmark.circle.fill", .green)
        case .skipped, .cancelled: return ("minus.circle", .secondary)
        case .interrupted: return ("pause.circle", .orange)
        case .failed: return ("xmark.octagon.fill", .red)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon.0).foregroundStyle(icon.1)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Text(item.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let message = item.message {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.outcome.title).font(.caption.weight(.medium))
                if item.bytes > 0 { Text(MetricFormat.disk(item.bytes)).font(.caption).monospacedDigit() }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

// MARK: History

struct StorageHistorySection: View {
    @ObservedObject var storage: StorageStore

    var body: some View {
        let history = storage.history
        VStack(alignment: .leading, spacing: 16) {
            PulseCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Available storage over time", systemImage: "chart.xyaxis.line").font(.headline)
                        Spacer()
                        if let day = availableChange(over: 86_400) { changeText("24 h", day) }
                        if let week = availableChange(over: 7 * 86_400) { changeText("7 days", week) }
                    }
                    if history.disk.count < 2 {
                        Text("Mac Pulse records available space once an hour while it's open. A trend appears after a couple of hours.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Chart(history.disk.suffix(24 * 30)) { sample in
                            LineMark(x: .value("Date", sample.date), y: .value("Available (GB)", Double(sample.usable) / 1e9))
                                .foregroundStyle(.mint)
                        }
                        .chartYAxisLabel("GB available")
                        .frame(height: 150)
                    }
                }
            }
            growthCard
            trackedCard
            cleanupLog
        }
    }

    private func availableChange(over interval: TimeInterval) -> Int64? {
        guard let latest = storage.history.disk.last,
              let earlier = storage.history.disk.last(where: { latest.date.timeIntervalSince($0.date) >= interval * 0.9 }) else { return nil }
        return Int64(clamping: latest.usable) - Int64(clamping: earlier.usable)
    }

    private func changeText(_ label: String, _ change: Int64) -> some View {
        Text("\(label): \(change >= 0 ? "+" : "−")\(MetricFormat.disk(UInt64(abs(change))))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(change < -5_000_000_000 ? .orange : .secondary)
    }

    private func name(_ key: String, home: String) -> String {
        if key.hasPrefix("area:") {
            let id = String(key.dropFirst(5))
            return storage.areas.first { $0.id == id }?.title ?? id
        }
        return key.abbreviatingHome(home)
    }

    @ViewBuilder
    private var growthCard: some View {
        let growth = storage.growth
        if !growth.isEmpty {
            PulseCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Growing quickly", systemImage: "arrow.up.right").font(.headline).foregroundStyle(.orange)
                    Text("Grew by at least 1 GB a day, or 5 GB in total, over the past week.").font(.caption).foregroundStyle(.secondary)
                    ForEach(growth.prefix(8)) { finding in
                        HStack {
                            Text(name(finding.key, home: NSHomeDirectory())).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("+\(MetricFormat.disk(finding.growth)) in \(max(1, Int(finding.days.rounded()))) day\(finding.days.rounded() > 1 ? "s" : "")")
                                .monospacedDigit().foregroundStyle(.orange)
                            Text("now \(MetricFormat.disk(finding.to))").foregroundStyle(.secondary).monospacedDigit()
                            if !finding.key.hasPrefix("area:") {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finding.key)]) } label: {
                                    Image(systemName: "magnifyingglass.circle")
                                }.buttonStyle(.borderless).help("Show in Finder")
                            }
                        }.font(.callout)
                    }
                }
            }
        }
    }

    private var trackedCard: some View {
        let samples = storage.history.locations
        let checks = samples.filter { $0.source == .check }
        let keys = StorageTrends.trackedLocations(home: storage.environment.home).filter { key in samples.last?.sizes[key] != nil || samples.contains { $0.sizes[key] != nil } }
        return PulseCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Folders that tend to grow", systemImage: "folder.badge.gearshape").font(.headline)
                    Spacer()
                    Button(storage.isCheckingLocations ? "Measuring…" : "Measure Now") { storage.measureTrackedLocations() }
                        .disabled(storage.isCheckingLocations || storage.phase.isRunning)
                }
                Text("Measured once a day in the background (no full scan) and after each scan. These folders never trigger privacy prompts.")
                    .font(.caption).foregroundStyle(.secondary)
                if let last = checks.last, let cost = last.cost {
                    Text("Last check \(last.date.formatted(.relative(presentation: .named))): \(String(format: "%.1f", cost.wallSeconds)) s, \(String(format: "%.1f", cost.cpuSeconds)) s of CPU, \(MetricFormat.disk(cost.diskReadBytes)) read from disk\(cost.energyJoules.map { String(format: ", about %.0f J of energy", $0) } ?? "").")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if keys.isEmpty {
                    Text("No measurements yet.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("Folder").gridColumnAlignment(.leading)
                            Text("Size")
                            Text("1 day")
                            Text("7 days")
                        }.font(.caption).foregroundStyle(.secondary)
                        ForEach(keys, id: \.self) { key in
                            GridRow {
                                Text(key.abbreviatingHome(NSHomeDirectory())).lineLimit(1).truncationMode(.middle)
                                    .gridColumnAlignment(.leading)
                                Text(samples.last(where: { $0.sizes[key] != nil })?.sizes[key].map(MetricFormat.disk) ?? "—")
                                delta(StorageTrends.change(of: key, in: samples, over: 86_400))
                                delta(StorageTrends.change(of: key, in: samples, over: 7 * 86_400))
                            }
                            .font(.callout.monospacedDigit())
                        }
                    }
                }
            }
        }
    }

    private func delta(_ change: Int64?) -> some View {
        guard let change else { return Text("—").foregroundStyle(.secondary) }
        if abs(change) < 1_000_000 { return Text("±0").foregroundStyle(.secondary) }
        return Text("\(change > 0 ? "+" : "−")\(MetricFormat.disk(UInt64(abs(change))))")
            .foregroundStyle(change > 1_000_000_000 ? .orange : .secondary)
    }

    private var cleanupLog: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Cleanup history", systemImage: "clock.arrow.circlepath").font(.headline)
                if storage.history.cleanups.isEmpty {
                    Text("Cleanups you run are listed here with what changed, what was skipped, and why.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(storage.history.cleanups.reversed()) { run in
                    DisclosureGroup {
                        VStack(spacing: 0) {
                            ForEach(run.items) { ResultRow(item: $0); Divider() }
                        }
                    } label: {
                        HStack {
                            Text(run.started.formatted(date: .abbreviated, time: .shortened))
                            Text("· \(run.items.count) item\(run.items.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                            Spacer()
                            if run.movedToTrash > 0 { Text("\(MetricFormat.disk(run.movedToTrash)) to Trash") }
                            if run.reclaimed > 0 { Text("\(MetricFormat.disk(run.reclaimed)) removed") }
                            if !run.problems.isEmpty { Text("\(run.problems.count) not completed").foregroundStyle(.orange) }
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
            }
        }
    }
}
