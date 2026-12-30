import AppKit
import SwiftUI

enum StorageTab: String, CaseIterable, Identifiable {
    case suggestions = "Suggestions", breakdown = "Breakdown", large = "Large & Old", duplicates = "Duplicates", history = "History"
    var id: String { rawValue }
}

extension StorageSafety {
    var color: Color {
        switch self {
        case .safe: return .green
        case .review: return .orange
        case .personal: return .blue
        case .automatic: return .secondary
        }
    }

    var icon: String {
        switch self {
        case .safe: return "checkmark.seal"
        case .review: return "eye"
        case .personal: return "person.crop.circle"
        case .automatic: return "gearshape"
        }
    }
}

private func areaColor(_ id: String) -> Color {
    switch id {
    case "files": return .blue
    case "apps": return .orange
    case "developer": return .yellow
    case "appData": return .purple
    case "caches": return .teal
    case "hidden": return .brown
    case "system": return .indigo
    case "trash": return .red
    default: return .gray
    }
}

private func reveal(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private func perform(_ action: StorageAction) {
    switch action {
    case .reveal(let path): reveal(path)
    case .open(let string): if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    case .copy(let command): copyToPasteboard(command)
    }
}

private func relativeAge(_ date: Date?) -> String {
    guard let date else { return "—" }
    return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
}

struct StorageView: View {
    @ObservedObject var storage: StorageStore
    @AppStorage("storageAlertThreshold") private var alertThreshold = 10.0
    @AppStorage("storageTab") private var tab = StorageTab.suggestions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                capacityCard
                if storage.phase.isRunning { progressCard }
                protectedBanner
                Picker("Section", selection: $tab) {
                    ForEach(StorageTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityIdentifier("storageTabs")
                if tab == .history {
                    StorageHistorySection(storage: storage)
                } else if storage.report == nil {
                    if !storage.phase.isRunning { introCard }
                } else {
                    switch tab {
                    case .suggestions: SuggestionsSection(storage: storage)
                    case .breakdown: BreakdownSection(storage: storage)
                    case .large: LargeFilesSection(storage: storage)
                    case .duplicates: DuplicatesSection(storage: storage)
                    case .history: EmptyView()
                    }
                }
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield")
                    Text("Scanning reads sizes and dates, and file contents only to confirm duplicates. Nothing is cleaned until you review and confirm it. Folders go to the Trash, which Mac Pulse never empties; cleanup commands that delete permanently are marked and start unticked. Nothing is uploaded.")
                }.font(.caption2).foregroundStyle(.secondary)
            }
            .padding(26)
            .frame(maxWidth: 1300)
            .frame(maxWidth: .infinity)
        }
        .onAppear { storage.refreshDisk() }
        .sheet(isPresented: Binding(get: { storage.cleanup != nil }, set: { if !$0 { storage.dismissCleanup() } })) {
            CleanupSheet(storage: storage)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Storage").font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("See what fills your disk, including the parts System Settings lumps into System Data.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if storage.phase.isRunning {
                Button("Stop", systemImage: "stop.circle") { storage.cancel() }
            } else {
                Button(storage.report == nil ? "Scan Storage" : "Scan Again", systemImage: "magnifyingglass") { storage.scan() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("scanStorage")
                    .disabled(storage.cleanup != nil)
            }
        }
    }

    private var capacityCard: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 14) {
                if let disk = storage.disk {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Your Mac’s disk", systemImage: "internaldrive").font(.headline)
                        Spacer()
                        statusBadge(disk)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(MetricFormat.disk(disk.usable)).font(.system(size: 36, weight: .medium, design: .rounded)).monospacedDigit()
                        Text("available of \(MetricFormat.disk(disk.total))").font(.callout).foregroundStyle(.secondary)
                    }
                    CapacityBar(disk: disk, areas: storage.areas)
                    HStack(spacing: 16) {
                        if storage.areas.isEmpty {
                            MetricLegend(name: "Used", value: MetricFormat.disk(disk.used), color: .mint)
                        } else {
                            ForEach(storage.areas.prefix(5)) { area in
                                MetricLegend(name: area.shortTitle, value: MetricFormat.disk(area.size), color: areaColor(area.id))
                            }
                        }
                        if disk.purgeable > 0 {
                            MetricLegend(name: "Purgeable", value: MetricFormat.disk(disk.purgeable), color: .gray.opacity(0.5))
                        }
                    }
                    Text("You’ll be notified when available storage drops below \(Int(alertThreshold)) GB (change this in Settings). Available includes purgeable space macOS frees on its own, matching Finder.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("Disk capacity is unavailable.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
    }

    private func statusBadge(_ disk: DiskReading) -> some View {
        let threshold = UInt64(alertThreshold * 1_000_000_000)
        let (title, color): (String, Color) = disk.usable < threshold ? ("Almost full", .red)
            : disk.usable < threshold * 3 || disk.usedPercent > 90 ? ("Getting full", .orange) : ("Plenty of room", .green)
        return Text("\(title) · \(MetricFormat.percent(disk.usedPercent)) used")
            .font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var introCard: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Find out what’s using your space", systemImage: "sparkle.magnifyingglass").font(.headline)
                Text("A scan measures your home folder, apps, /Library, caches, logs, swap, and developer data, then suggests specific cleanups ranked by how safe they are. It also looks for duplicate files and large files you haven’t touched in a long time.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("macOS may ask for permission to read Desktop, Documents, Downloads, and other apps’ data. Allowing it gives a fuller picture; declining just leaves those folders out. A full scan can take a few minutes on a large disk.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if storage.phase == .cancelled {
                    Text("The last scan was stopped before it finished.").font(.caption).foregroundStyle(.orange)
                }
                Button("Scan Storage", systemImage: "magnifyingglass") { storage.scan() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var progressCard: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 10) {
                switch storage.phase {
                case .measuring:
                    let used = Double(storage.usedOnDisk ?? 0)
                    let fraction = used > 0 ? min(0.99, Double(storage.progress.bytes) / used) : nil
                    Text("Measuring… \(storage.progress.files.formatted()) files, \(MetricFormat.disk(storage.progress.bytes))")
                        .font(.callout.weight(.medium)).monospacedDigit()
                    if let fraction { ProgressView(value: fraction) } else { ProgressView() }
                    if !storage.progress.active.isEmpty {
                        Text("Still measuring: \(storage.progress.active.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))\(storage.progress.active.count > 4 ? " and \(storage.progress.active.count - 4) more" : "")")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text("If a folder stays here, macOS may be waiting for you to allow access in a permission prompt. Progress compares measured bytes with space in use, so it may finish early.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                case .inventory:
                    Text("Checking simulators, Time Machine snapshots, and when apps were last opened…").font(.callout.weight(.medium))
                    ProgressView()
                case .duplicates(let fraction):
                    Text("Looking for duplicate files… Suggestions below are ready.").font(.callout.weight(.medium))
                    ProgressView(value: fraction)
                default:
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    private var protectedBanner: some View {
        if let report = storage.report {
            let important = ["Library/Mail", "Library/Messages", ".Trash", "Library/Safari", "Library/Application Support/MobileSync"]
                .map { report.home + "/" + $0 }.filter(report.isProtected)
            if !important.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Some folders couldn’t be measured").font(.callout.weight(.semibold))
                        Text("macOS protects \(important.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) and similar folders. To include them, add Mac Pulse in Privacy & Security › Full Disk Access, then scan again. In these folders, a scan reads only sizes and dates. It reads file contents only to confirm duplicates of \(MetricFormat.disk(StorageScanner.duplicateMinimum)) or more in your own folders, such as Documents. Nothing is uploaded.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Open Privacy Settings") {
                        perform(.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"))
                    }
                }
                .padding(14)
                .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

private struct CapacityBar: View {
    let disk: DiskReading
    let areas: [StorageArea]

    var body: some View {
        GeometryReader { proxy in
            let total = Double(max(1, disk.total))
            let used = Double(disk.total - min(disk.total, disk.available))
            let measured = Double(areas.reduce(0) { $0 + $1.size })
            HStack(spacing: 1) {
                if areas.isEmpty {
                    segment(.mint, width: proxy.size.width * used / total)
                } else {
                    ForEach(areas) { area in
                        segment(areaColor(area.id), width: proxy.size.width * Double(area.size) / total)
                    }
                    segment(.gray.opacity(0.45), width: proxy.size.width * max(0, used - measured) / total)
                        .help("Not itemized: macOS, snapshots, protected folders, and space shared by clones")
                }
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel("Disk usage")
        .accessibilityValue("\(MetricFormat.percent(disk.usedPercent)) used, \(MetricFormat.disk(disk.usable)) available")
    }

    private func segment(_ color: Color, width: Double) -> some View {
        Rectangle().fill(color).frame(width: max(0, width))
    }
}

// MARK: Suggestions

private struct SuggestionsSection: View {
    @ObservedObject var storage: StorageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let suggestions = storage.suggestions
            HStack(spacing: 12) {
                ForEach([StorageSafety.safe, .review, .personal], id: \.self) { safety in
                    let total = suggestions.filter { $0.safety == safety }.reduce(0) { $0 + $1.reclaimable }
                    PulseCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(safety.title, systemImage: safety.icon).font(.caption).foregroundStyle(safety.color)
                            Text(MetricFormat.disk(total)).font(.system(size: 22, weight: .medium, design: .rounded)).monospacedDigit()
                            Text(safety.explanation).font(.system(size: 10)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            let safeItems = storage.candidates.filter(\.selectedByDefault)
            let permanentCount = storage.candidates.filter { !$0.method.isRecoverable }.count
            let optionalCount = storage.candidates.count - safeItems.count - permanentCount
            if !storage.candidates.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clean up rebuildable data").font(.callout.weight(.semibold))
                        Text((safeItems.isEmpty ? "Review what is available before anything happens."
                              : "Review \(safeItems.count) item\(safeItems.count == 1 ? "" : "s") (about \(MetricFormat.disk(safeItems.reduce(0) { $0 + $1.estimatedSize }))) for the Trash before anything happens.")
                             + (optionalCount > 0 ? " \(optionalCount) more start\(optionalCount == 1 ? "s" : "") unticked for you to check." : "")
                             + (permanentCount > 0 ? " \(permanentCount) permanent command\(permanentCount == 1 ? "" : "s") also available, off by default." : "")
                             + " Items in use, open apps, and recent changes are protected.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Review Cleanup…") { storage.reviewCleanup(storage.candidates) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("reviewAllCleanup")
                }
                .padding(14)
                .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            if suggestions.isEmpty {
                ContentUnavailableView("No cleanup suggestions", systemImage: "checkmark.circle",
                                       description: Text("Nothing large stood out. Check Breakdown to browse everything that was measured."))
            }
            ForEach(StorageSafety.allCases, id: \.self) { safety in
                let group = suggestions.filter { $0.safety == safety }
                if !group.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(safety.title, systemImage: safety.icon).font(.headline).foregroundStyle(safety.color)
                        ForEach(group) { suggestion in
                            // The largest safe cleanup starts open so its steps are visible right away.
                            SuggestionCard(suggestion: suggestion, cleanup: storage.candidates(for: suggestion.id),
                                           review: storage.reviewCleanup, expanded: suggestion.id == suggestions.first?.id)
                        }
                    }
                }
            }
        }
    }
}

private struct SuggestionCard: View {
    let suggestion: StorageSuggestion
    /// Items Mac Pulse can clean for this suggestion (empty when it stays manual).
    let cleanup: [CleanupCandidate]
    let review: ([CleanupCandidate]) -> Void
    @State var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary).frame(width: 12).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(suggestion.title).font(.body.weight(.semibold))
                        Text(suggestion.summary).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineLimit(expanded ? nil : 2)
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(suggestion.reclaimable > 0 ? MetricFormat.disk(suggestion.reclaimable) : "Size unknown")
                            .font(.title3.weight(.medium)).monospacedDigit()
                        if suggestion.incomplete {
                            Text("at least").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hide details" : "Show steps and items")

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(suggestion.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                                Text(step).fixedSize(horizontal: false, vertical: true)
                            }.font(.callout)
                        }
                    }
                    HStack {
                        if !cleanup.isEmpty {
                            Button(cleanup.contains { !$0.method.isRecoverable } ? "Review Cleanup…" : "Move to Trash…") { review(cleanup) }
                                .buttonStyle(.borderedProminent)
                                .help("Review exactly what will happen before anything changes")
                        }
                        ForEach(suggestion.actions, id: \.self) { action in
                            Button(action.title) { perform(action) }
                                .help(actionHelp(action))
                        }
                    }
                    if cleanup.isEmpty && suggestion.safety != .automatic {
                        Text("Mac Pulse leaves this one to you, because only you can tell what is still needed.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !suggestion.items.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(suggestion.items) { item in
                                ItemRow(item: item, cleanup: item.path.flatMap { path in cleanup.first { $0.path == path && $0.method == .trash } },
                                        review: review)
                                Divider()
                            }
                        }
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.leading, 24)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(suggestion.safety.color.opacity(0.7)).frame(width: 3).padding(.vertical, 14)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.07)))
    }

    private func actionHelp(_ action: StorageAction) -> String {
        if case .copy(let command) = action { return "Copies “\(command)” to paste into Terminal" }
        return action.title
    }
}

private struct ItemRow: View {
    let item: SuggestionItem
    var cleanup: CleanupCandidate?
    var review: ([CleanupCandidate]) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(MetricFormat.disk(item.size)).monospacedDigit().foregroundStyle(.secondary)
            if let command = item.command {
                Button { copyToPasteboard(command) } label: { Image(systemName: "doc.on.clipboard") }
                    .buttonStyle(.borderless).help("Copy “\(command)”")
            }
            if let path = item.path {
                Button { reveal(path) } label: { Image(systemName: "magnifyingglass.circle") }
                    .buttonStyle(.borderless).help("Show in Finder")
            }
            if let cleanup {
                Button { review([cleanup]) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Review moving this item to the Trash")
                    .accessibilityLabel("Move \(item.title) to Trash")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 7)
    }
}

// MARK: Breakdown

private struct BreakdownSection: View {
    @ObservedObject var storage: StorageStore
    @State private var trail: [String] = []

    var body: some View {
        if let report = storage.report {
            if let path = trail.last, let entry = report.entry(at: path) {
                browser(entry, report: report)
            } else {
                overview(report)
            }
        }
    }

    private func overview(_ report: StorageReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Measured \(MetricFormat.disk(report.measured)) in \(report.fileCount.formatted()) files · scanned \(report.date.formatted(date: .omitted, time: .shortened)) in \(Int(report.duration)) s. “Counted as” shows the System Settings category these usually fall under. Click a location to browse inside it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(storage.areas) { area in
                PulseCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Label(area.title, systemImage: area.icon).font(.headline).foregroundStyle(areaColor(area.id))
                            Text("Counted as \(area.countedAs)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(MetricFormat.disk(area.size)).font(.title3.weight(.medium)).monospacedDigit()
                        }
                        Text(area.detail).font(.caption).foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            ForEach(area.locations.prefix(8)) { location in
                                EntryRow(entry: location, parentSize: area.size, home: report.home, showPath: true) {
                                    trail = [location.path]
                                }
                            }
                        }
                        if area.locations.count > 8 {
                            Text("+ \(area.locations.count - 8) more, \(MetricFormat.disk(area.locations.dropFirst(8).reduce(0) { $0 + $1.size }))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let used = storage.usedOnDisk, used > report.measured {
                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Not itemized", systemImage: "questionmark.circle").font(.headline).foregroundStyle(.secondary)
                            Spacer()
                            Text(MetricFormat.disk(used - report.measured)).font(.title3.weight(.medium)).monospacedDigit()
                        }
                        Text("Space in use that a scan can’t attribute to a folder: the macOS system volume, Time Machine and other APFS snapshots, purgeable data, folders protected by privacy controls, other users’ files, and simulator runtimes mounted from system storage. Clones also make the measured total differ, because each copy is counted at full size.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func browser(_ entry: StorageEntry, report: StorageReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Button("All areas", systemImage: "chevron.left") { trail = [] }
                ForEach(Array(trail.enumerated()), id: \.offset) { index, path in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(index == 0 ? path.abbreviatingHome(report.home) : (path as NSString).lastPathComponent) {
                        trail = Array(trail.prefix(index + 1))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == trail.count - 1 ? .primary : .secondary)
                    .lineLimit(1)
                }
                Spacer()
                Button("Show in Finder") { reveal(entry.path) }
            }
            .font(.callout)
            PulseCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(MetricFormat.disk(entry.size)).font(.title2.weight(.medium)).monospacedDigit()
                        Text("· \(entry.fileCount.formatted()) files · newest change \(relativeAge(entry.modified))")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if entry.unreadable > 0 {
                        Text("\(entry.unreadable) item\(entry.unreadable == 1 ? "" : "s") inside couldn’t be read, so this is a lower bound.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    VStack(spacing: 0) {
                        ForEach(entry.children) { child in
                            EntryRow(entry: child, parentSize: entry.size, home: report.home, showPath: false,
                                     open: child.children.isEmpty ? nil : { trail.append(child.path) })
                        }
                    }
                    if entry.smallerCount > 0 {
                        Text("\(entry.smallerCount.formatted()) smaller item\(entry.smallerCount == 1 ? "" : "s") · \(MetricFormat.disk(entry.smallerSize))")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                    }
                    if entry.children.isEmpty && entry.smallerCount == 0 {
                        Text("Nothing inside was measured.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct EntryRow: View {
    let entry: StorageEntry
    let parentSize: UInt64
    let home: String
    let showPath: Bool
    var open: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.isDirectory ? "folder" : "doc").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(showPath ? entry.path.abbreviatingHome(home) : entry.name).lineLimit(1).truncationMode(.middle)
                Text(entry.isDirectory ? "\(entry.fileCount.formatted()) files · changed \(relativeAge(entry.modified))" : "Changed \(relativeAge(entry.modified))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ProportionBar(fraction: parentSize > 0 ? Double(entry.size) / Double(parentSize) : 0).frame(width: 90)
            Text(MetricFormat.disk(entry.size)).monospacedDigit().frame(width: 78, alignment: .trailing)
            Button { reveal(entry.path) } label: { Image(systemName: "magnifyingglass.circle") }
                .buttonStyle(.borderless).help("Show in Finder")
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(open == nil ? .clear : .secondary)
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { open?() }
        .help(open == nil ? entry.path : "Browse \(entry.name)")
    }
}

private struct ProportionBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(Color.mint).frame(width: max(2, proxy.size.width * min(1, fraction)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

// MARK: Large & old files

private struct LargeFilesSection: View {
    @ObservedObject var storage: StorageStore
    @State private var onlyOld = false
    @State private var onlyMine = true

    var body: some View {
        if let report = storage.report {
            let yearAgo = Date().addingTimeInterval(-365 * 86_400)
            let files = report.largeFiles.filter { file in
                (!onlyMine || report.isUserFile(file.path))
                    && (!onlyOld || (file.modified < yearAgo && (storage.inventory.lastOpened[file.path] ?? .distantPast) < yearAgo))
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Toggle("Only my files", isOn: $onlyMine).help("Hide files inside Library, hidden folders such as .git, and system locations")
                    Toggle("Untouched for over a year", isOn: $onlyOld)
                    Spacer()
                    Text("\(files.count) files · \(MetricFormat.disk(files.reduce(0) { $0 + $1.size }))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Text("Files of \(MetricFormat.disk(StorageScanner.largeFileMinimum)) or more, largest first. Last opened comes from Spotlight and may be missing for files opened outside Finder.")
                    .font(.caption).foregroundStyle(.secondary)
                if files.isEmpty {
                    ContentUnavailableView("No matching files", systemImage: "doc")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(files.prefix(300)) { file in
                            HStack(spacing: 10) {
                                Image(systemName: "doc").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name).lineLimit(1).truncationMode(.middle)
                                    Text((file.path as NSString).deletingLastPathComponent.abbreviatingHome(report.home))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("Changed \(relativeAge(file.modified))")
                                    Text("Opened \(relativeAge(storage.inventory.lastOpened[file.path]))")
                                }.font(.caption).foregroundStyle(.secondary)
                                Text(MetricFormat.disk(file.size)).monospacedDigit().frame(width: 78, alignment: .trailing)
                                Button { reveal(file.path) } label: { Image(systemName: "magnifyingglass.circle") }
                                    .buttonStyle(.borderless).help("Show in Finder")
                            }
                            .font(.callout)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            Divider()
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}

// MARK: Duplicates

private struct DuplicatesSection: View {
    @ObservedObject var storage: StorageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Identical files of \(MetricFormat.disk(StorageScanner.duplicateMinimum)) or more in your own folders (not Library, app bundles, or project dependencies). Confirmed by comparing contents. The oldest copy is listed first.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let groups = storage.duplicates {
                let total = groups.reduce(0) { $0 + $1.reclaimable }
                Text("\(groups.count) sets of duplicates · \(MetricFormat.disk(total)) could be freed by keeping one copy of each")
                    .font(.callout.weight(.medium))
                if groups.isEmpty {
                    ContentUnavailableView("No duplicates found", systemImage: "doc.on.doc")
                }
                ForEach(groups.prefix(150)) { group in
                    PulseCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(group.files[0].name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(group.files.count) × \(MetricFormat.disk(group.length))").foregroundStyle(.secondary)
                                Text(group.reclaimable > 0 ? "\(MetricFormat.disk(group.reclaimable)) reclaimable" : "Clones · share space")
                                    .font(.callout.weight(.medium)).monospacedDigit()
                            }
                            if group.reclaimable < group.length / 10 {
                                Text("These copies are APFS clones that already share storage; deleting one frees almost nothing.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if group.sampled {
                                Text("Very large files: compared by sampled blocks, not every byte.").font(.caption).foregroundStyle(.orange)
                            }
                            ForEach(group.files) { file in
                                HStack {
                                    Text(file.path.abbreviatingHome(storage.report?.home ?? "")).font(.caption).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text("Changed \(relativeAge(file.modified))").font(.caption).foregroundStyle(.secondary)
                                    Button { reveal(file.path) } label: { Image(systemName: "magnifyingglass.circle") }
                                        .buttonStyle(.borderless).help("Show in Finder")
                                }
                            }
                        }
                    }
                }
            } else if case .duplicates(let fraction) = storage.phase {
                ProgressView("Comparing files…", value: fraction)
            } else {
                Text("Duplicate checking didn’t finish. Scan again to include it.").foregroundStyle(.secondary)
            }
        }
    }
}
