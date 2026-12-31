import AppKit
import Darwin
import Foundation

// Controlled cleanup. Only folders on a fixed allowlist of regenerable locations are offered, every item is
// revalidated immediately before acting, files are moved to the Trash (never deleted), and the only commands
// run are fixed official cleanup commands with constant arguments. Nothing runs without explicit confirmation.

/// Apps and tools that must not be running while their data is cleaned.
struct ProcessBlocker: Hashable, Sendable, Codable {
    let title: String
    let processNames: Set<String>
    let bundleIDs: Set<String>

    func isRunning(in running: RunningSet) -> Bool {
        !processNames.isDisjoint(with: running.names) || !bundleIDs.isDisjoint(with: running.bundleIDs)
    }

    static let xcode = ProcessBlocker(title: "Xcode", processNames: ["Xcode", "xcodebuild"], bundleIDs: ["com.apple.dt.Xcode"])
    /// launchd_sim runs while any simulator is booted, including headless test clones.
    static let simulator = ProcessBlocker(title: "Simulator", processNames: ["Simulator", "launchd_sim"],
                                          bundleIDs: ["com.apple.iphonesimulator"])
    static let swiftBuild = ProcessBlocker(title: "Swift build", processNames: ["swift-build", "swift-test", "swift-package"], bundleIDs: [])
    static let cargo = ProcessBlocker(title: "Cargo", processNames: ["cargo", "rustc"], bundleIDs: [])
    static let gradle = ProcessBlocker(title: "Gradle or Android Studio", processNames: ["gradle", "java"],
                                       bundleIDs: ["com.google.android.studio"])
    static func tool(_ name: String, _ processes: Set<String>) -> ProcessBlocker {
        ProcessBlocker(title: name, processNames: processes, bundleIDs: [])
    }
    static func app(_ bundleID: String) -> ProcessBlocker {
        ProcessBlocker(title: bundleID, processNames: [], bundleIDs: [bundleID])
    }
}

struct RunningSet: Sendable {
    var names: Set<String> = []
    var bundleIDs: Set<String> = []

    /// Process names (as the kernel reports them, up to 16 characters) and app bundle identifiers running now.
    static func current() -> RunningSet {
        var set = RunningSet()
        set.bundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: max(capacity, 64))
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var buffer = [CChar](repeating: 0, count: 64)
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let name = String(cString: buffer)
            set.names.insert(name)
            // npm, pip, Homebrew and others are scripts, so the kernel reports only their interpreter.
            if isInterpreter(name), let tool = scriptTool(leadingArguments(of: pid)) { set.names.insert(tool) }
        }
        return set
    }

    static func isInterpreter(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["node", "ruby", "bash", "sh", "zsh"].contains(name) || name.hasPrefix("python")
    }

    /// The tool an interpreter is running, from its first arguments: `node …/npm-cli.js` is npm. Inline code is ignored.
    static func scriptTool(_ arguments: [String]) -> String? {
        guard let first = arguments.first else { return nil }
        // npm replaces its arguments with a title such as "npm install".
        if let word = first.split(separator: " ").first, ["npm", "npx", "yarn"].contains(String(word)) { return word == "npx" ? "npm" : String(word) }
        var rest = arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "-m" { return rest.first.map(toolName) }
            if argument.hasPrefix("-c") || argument == "-e" { return nil }
            if !argument.hasPrefix("-") { return toolName(argument) }
        }
        return nil
    }

    private static func toolName(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent
        for suffix in [".js", ".cjs", ".py", ".rb", ".sh", "-cli"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        if name == "npx" { return "npm" }
        if name.hasPrefix("yarn-"), name.dropFirst(5).first?.isNumber == true { return "yarn" }
        if name.hasPrefix("pip"), name.dropFirst(3).allSatisfy({ $0.isNumber || $0 == "." }) { return "pip" }
        return name
    }

    /// Up to eight leading arguments of a process you own. Environment variables are never decoded.
    private static func leadingArguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &bytes, &length, nil, 0) == 0, length > 4 else { return [] }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0, let pathEnd = bytes[4..<length].firstIndex(of: 0) else { return [] }
        var rest = bytes[pathEnd..<length].drop(while: { $0 == 0 })
        var arguments: [String] = []
        for _ in 0..<min(count, 8) {
            guard let end = rest.firstIndex(of: 0) else { break }
            arguments.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = rest[(end + 1)...]
        }
        return arguments
    }
}

/// Fixed official cleanup commands. Arguments are constants; no file path is ever passed to a command.
enum CleanupCommand: String, Codable, Sendable, CaseIterable {
    case deleteTestClones, deletePreviewSimulators, deleteUnavailableSimulators
    case homebrewCleanup, npmCacheClean, uvCacheClean, goCleanCache

    var tool: String {
        switch self {
        case .deleteTestClones, .deletePreviewSimulators, .deleteUnavailableSimulators: return "simctl"
        case .homebrewCleanup: return "brew"
        case .npmCacheClean: return "npm"
        case .uvCacheClean: return "uv"
        case .goCleanCache: return "go"
        }
    }

    var arguments: [String] {
        switch self {
        case .deleteTestClones: return ["--set", "testing", "delete", "all"]
        case .deletePreviewSimulators: return ["--set", "previews", "delete", "all"]
        case .deleteUnavailableSimulators: return ["delete", "unavailable"]
        case .homebrewCleanup: return ["cleanup", "--prune=all"]
        case .npmCacheClean: return ["cache", "clean", "--force"]
        case .uvCacheClean: return ["cache", "clean"]
        case .goCleanCache: return ["clean", "-cache"]
        }
    }

    var display: String { ([tool == "simctl" ? "xcrun simctl" : tool] + arguments).joined(separator: " ") }

    /// Places a command changes besides the folder it is measured by.
    var alsoAffects: String? {
        self == .homebrewCleanup ? "Also removes old installed versions in Homebrew's Cellar and Caskroom (not in the estimate)." : nil
    }

    var blockers: [ProcessBlocker] {
        switch self {
        case .deleteTestClones: return [.xcode, .simulator]
        case .deletePreviewSimulators: return [.xcode, .simulator]
        case .deleteUnavailableSimulators: return [.simulator]
        case .homebrewCleanup: return [.tool("Homebrew", ["brew"])]
        case .npmCacheClean: return [.tool("npm", ["npm"])]
        case .uvCacheClean: return [.tool("uv", ["uv"])]
        case .goCleanCache: return [.tool("Go", ["go"])]
        }
    }
}

enum CleanupMethod: Hashable, Sendable, Codable {
    case trash
    case command(CleanupCommand)

    var isRecoverable: Bool { self == .trash }

    var title: String {
        switch self {
        case .trash: return "Move to Trash"
        case .command(let command): return command.display
        }
    }
}

struct CleanupCandidate: Identifiable, Hashable, Sendable {
    /// The suggestion this belongs to.
    let group: String
    let title: String
    let detail: String
    let method: CleanupMethod
    /// For Trash: the item to move. For a command: the folder it shrinks (measured before and after).
    let path: String
    /// For Trash: the item must be strictly inside this folder.
    let allowedParent: String
    let estimatedSize: UInt64
    let modified: Date?
    /// Items changed more recently than this are treated as in use.
    let minimumIdle: TimeInterval
    let consequence: String
    let blockers: [ProcessBlocker]
    let selectedByDefault: Bool
    var id: String {
        if case .command(let command) = method { return "command:" + command.rawValue }
        return path
    }

    /// The size to show in a review. A command can clear only part of the folder it is measured by
    /// (for example, unavailable simulators among all simulators), so the folder's size is only a ceiling.
    func reviewSize(_ check: CleanupCheck?) -> UInt64 {
        guard let check, check.itemCount > 0 || check.size > 0 else { return estimatedSize }
        return method.isRecoverable ? check.size : min(check.size, estimatedSize)
    }
}

/// The state of a candidate at a moment in time.
struct CleanupCheck: Sendable {
    let size: UInt64
    let modified: Date?
    let itemCount: Int
    /// Why the item must not be cleaned now; nil when it may be.
    let refusal: String?
    /// Installers, app packages, archives or signing keys inside the item, by name. Never preselected.
    var releaseFiles: [String] = []
    var isAllowed: Bool { refusal == nil }
}

struct ResolvedCommand: Sendable {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
}

// MARK: Planning

enum CleanupPlanner {
    static let day: TimeInterval = 86_400

    static func candidates(report: StorageReport, inventory: StorageInventory, now: Date) -> [CleanupCandidate] {
        let home = report.home
        func path(_ relative: String) -> String { home + "/" + relative }
        var list: [CleanupCandidate] = []

        func trashChildren(of folder: String, group: String, minimum: UInt64 = 1_000_000, idle: TimeInterval = day,
                           blockers: [ProcessBlocker], consequence: String, selected: Bool = true,
                           title: (StorageEntry) -> String = { $0.name },
                           include: (StorageEntry) -> Bool = { _ in true }) {
            guard let entry = report.entry(at: folder) else { return }
            for child in entry.children where child.size >= minimum && include(child) {
                list.append(CleanupCandidate(group: group, title: title(child), detail: child.path.abbreviatingHome(home),
                    method: .trash, path: child.path, allowedParent: folder, estimatedSize: child.size,
                    modified: child.modified, minimumIdle: idle, consequence: consequence, blockers: blockers,
                    selectedByDefault: selected))
            }
        }

        trashChildren(of: path("Library/Developer/Xcode/DerivedData"), group: "derivedData", blockers: [.xcode],
                      consequence: "Xcode re-indexes and rebuilds this project the next time you open or build it.",
                      title: { $0.name.strippingHashSuffix })

        if let entry = report.entry(at: path("Library/Developer/XCTestDevices")), entry.size >= 100_000_000 {
            list.append(command(.deleteTestClones, group: "testDevices", title: "All parallel-testing simulator clones",
                                path: entry.path, size: entry.size, modified: entry.modified,
                                consequence: "Deletes the clones permanently. Xcode creates new clones the next time tests run in parallel."))
        }

        let buildKinds: Set<ProjectArtifactKind> = [.xcodeBuild, .testResults, .swiftBuild, .rustTarget, .gradleBuild]
        for artifact in report.artifacts where buildKinds.contains(artifact.kind) && artifact.size >= 10_000_000 {
            let blockers: [ProcessBlocker]
            switch artifact.kind {
            case .xcodeBuild, .testResults: blockers = [.xcode]
            case .swiftBuild: blockers = [.xcode, .swiftBuild]
            case .rustTarget: blockers = [.cargo]
            default: blockers = [.gradle]
            }
            list.append(CleanupCandidate(group: "projectBuilds",
                title: "\((artifact.project as NSString).lastPathComponent) · \(artifact.name)",
                detail: artifact.path.abbreviatingHome(home), method: .trash, path: artifact.path,
                allowedParent: (artifact.path as NSString).deletingLastPathComponent, estimatedSize: artifact.size,
                modified: artifact.modified, minimumIdle: day,
                consequence: artifact.kind == .testResults
                    ? "Test results can't be regenerated exactly. Keep bundles you cite as evidence (a KEEP file protects a folder)."
                    : "Rebuilt by \(artifact.kind.restore).",
                blockers: blockers, selectedByDefault: false))
        }

        for platform in ["iOS", "watchOS", "tvOS", "visionOS", "macOS"] {
            let folder = path("Library/Developer/Xcode/\(platform) DeviceSupport")
            guard let entry = report.entry(at: folder) else { continue }
            let byModel = Dictionary(grouping: entry.children.filter(\.isDirectory)) { StorageAdvisor.deviceModel($0.name) }
            let newest = Set(byModel.values.compactMap { $0.max { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }?.path })
            trashChildren(of: folder, group: "deviceSupport", idle: 0, blockers: [.xcode],
                          consequence: "Needed to read crash reports from this version. Xcode can copy these symbols again only from a device still running it.", selected: false,
                          include: { $0.isDirectory && !newest.contains($0.path) })
        }

        if let previews = report.entry(at: path("Library/Developer/Xcode/UserData/Previews")), previews.size >= 100_000_000 {
            list.append(command(.deletePreviewSimulators, group: "simulatorCaches", title: "SwiftUI preview simulators",
                                path: previews.path, size: previews.size, modified: previews.modified,
                                consequence: "Deletes preview simulators permanently. Xcode recreates them for the next preview."))
        }
        trashChildren(of: path("Library/Developer/XCPGDevices"), group: "simulatorCaches", idle: 0, blockers: [.xcode, .simulator],
                      consequence: "Xcode recreates playground simulators when needed.")
        trashChildren(of: path("Library/Developer/CoreSimulator/Caches"), group: "simulatorCaches", idle: 0,
                      blockers: [.xcode, .simulator], consequence: "Simulator rebuilds its caches on next launch.")

        let unavailable = inventory.devices.filter { !$0.isAvailable }
        if !unavailable.isEmpty {
            list.append(command(.deleteUnavailableSimulators, group: "unavailableSimulators",
                                title: "\(unavailable.count) unavailable simulator\(unavailable.count == 1 ? "" : "s")",
                                path: path("Library/Developer/CoreSimulator/Devices"),
                                size: unavailable.reduce(0) { $0 + $1.size }, modified: nil,
                                consequence: "Deletes simulators whose runtime is no longer installed, permanently. Other simulators are unaffected."))
        }

        let commandCaches: [(String, CleanupCommand)] = [("Library/Caches/Homebrew", .homebrewCleanup), (".npm/_cacache", .npmCacheClean),
                                                         (".cache/uv", .uvCacheClean), ("Library/Caches/go-build", .goCleanCache)]
        for (relative, command) in commandCaches {
            guard let entry = report.entry(at: path(relative)), entry.size >= 50_000_000 else { continue }
            list.append(self.command(command, group: "packageCaches", title: command.display, path: entry.path, size: entry.size,
                                     modified: entry.modified,
                                     consequence: command == .homebrewCleanup
                                        ? "Removes downloaded bottles and old versions of installed formulae, permanently. Homebrew downloads them again if needed."
                                        : "Clears the download cache permanently; packages are downloaded again when needed."))
        }
        let trashCaches: [(String, String, ProcessBlocker, Bool)] = [
            ("Library/Caches/org.swift.swiftpm", "Swift Package Manager cache", .swiftBuild, true),
            ("Library/Caches/CocoaPods", "CocoaPods cache", .tool("CocoaPods", ["pod"]), true),
            ("Library/Caches/Yarn", "Yarn cache", .tool("Yarn", ["yarn"]), true),
            ("Library/Caches/pip", "pip cache", .tool("pip", ["pip", "pip3"]), true),
            (".gradle/caches", "Gradle caches", .gradle, true),
            (".m2/repository", "Maven repository", .tool("Maven and other Java programs", ["mvn", "java"]), false),
            ("Library/Caches/ms-playwright", "Playwright browsers", .tool("Playwright", ["playwright"]), false),
        ]
        for (relative, title, blocker, selected) in trashCaches {
            let full = path(relative)
            guard let entry = report.entry(at: full), entry.size >= 50_000_000 else { continue }
            list.append(CleanupCandidate(group: "packageCaches", title: title, detail: full.abbreviatingHome(home),
                method: .trash, path: full, allowedParent: (full as NSString).deletingLastPathComponent,
                estimatedSize: entry.size, modified: entry.modified, minimumIdle: 0,
                consequence: selected ? "Downloaded again the next time a build needs it."
                    : "Downloaded again when needed; builds without a network connection will fail until then.",
                blockers: blocker == .swiftBuild ? [blocker, .xcode] : [blocker], selectedByDefault: selected))
        }

        // App caches: only folders named by an app's bundle identifier, so the owning app can be checked.
        let covered = Set(commandCaches.map { path($0.0) } + trashCaches.map { path($0.0) })
        trashChildren(of: path("Library/Caches"), group: "appCaches", minimum: 100_000_000, idle: 0,
                      blockers: [], consequence: "The app rebuilds its cache; it may be slower the first time.", selected: false,
                      include: { entry in
                          isBundleIdentifier(entry.name) && !entry.name.hasPrefix("com.apple.")
                              && !covered.contains { $0 == entry.path || $0.hasPrefix(entry.path + "/") }
                      })
        list = list.map { candidate in
            guard candidate.group == "appCaches" else { return candidate }
            let name = (candidate.path as NSString).lastPathComponent
            return CleanupCandidate(group: candidate.group, title: name, detail: candidate.detail, method: .trash,
                path: candidate.path, allowedParent: candidate.allowedParent, estimatedSize: candidate.estimatedSize,
                modified: candidate.modified, minimumIdle: candidate.minimumIdle, consequence: candidate.consequence,
                blockers: [.app(name)], selectedByDefault: false)
        }

        trashChildren(of: path("Library/Logs"), group: "logs", minimum: 10_000_000, blockers: [],
                      consequence: "Old log records are only needed for troubleshooting, but they can't be recreated.", selected: false)
        return list
    }

    private static func command(_ command: CleanupCommand, group: String, title: String, path: String, size: UInt64,
                                modified: Date?, consequence: String) -> CleanupCandidate {
        CleanupCandidate(group: group, title: title, detail: command.display, method: .command(command), path: path,
                         allowedParent: path, estimatedSize: size, modified: modified, minimumIdle: 0,
                         consequence: consequence, blockers: command.blockers, selectedByDefault: false)
    }

    /// What a review starts with ticked: only folders that tools alone write to. Anything inside your projects starts
    /// unticked, as does any item holding release files, even when reviewed alone. Permanent commands are never included.
    static func initialSelection(_ items: [CleanupCandidate], checks: [String: CleanupCheck]) -> Set<String> {
        let allowed = items.filter { $0.method.isRecoverable && checks[$0.id]?.isAllowed == true && checks[$0.id]?.releaseFiles.isEmpty == true }
        // Reviewing one item on its own is a choice of that item.
        return Set((items.count == 1 ? allowed : allowed.filter(\.selectedByDefault)).map(\.id))
    }

    /// Candidates whose suggestion is shown, so the bulk review, the summary tiles, and each suggestion's own
    /// cleanup button always describe the same items (and amounts too small to suggest are not pushed).
    static func shown(_ candidates: [CleanupCandidate], suggestions: [StorageSuggestion]) -> [CleanupCandidate] {
        let ids = Set(suggestions.map(\.id))
        return candidates.filter { ids.contains($0.group) }
    }

    /// Reverse-DNS names such as com.example.App.
    static func isBundleIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }
}

// MARK: Validation

/// Decides, at the moment of acting, whether an item may be cleaned.
struct CleanupGuard: Sendable {
    let home: String

    /// Folders that must never move, whatever a cleanup list says. This doesn't depend on the planner, so a planning
    /// mistake can't reach them. `relative` is a path inside the home folder.
    static func isImportant(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/").map { $0.lowercased() }
        // Everything directly in the home folder: Documents, Desktop, Library, .ssh and so on.
        guard parts.count > 1 else { return true }
        guard parts[0] == "library" else { return false }
        // Library's own folders, and everything inside the ones that hold data rather than caches, logs or build output.
        return parts.count == 2 || !["caches", "logs", "developer"].contains(parts[1])
    }

    /// Path and ownership checks that need no measuring.
    func pathRefusal(_ candidate: CleanupCandidate) -> String? {
        let path = candidate.path
        guard path.hasPrefix("/"), (path as NSString).standardizingPath == path, !path.hasSuffix("/") else {
            return "The path is not in a standard form."
        }
        guard path.hasPrefix(home + "/") else { return "Only items in your home folder can be cleaned." }
        if candidate.method == .trash, Self.isImportant(String(path.dropFirst(home.count + 1))) {
            return "It is an important folder, so Mac Pulse never cleans it."
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT ? "It no longer exists." : "It can't be read (\(String(cString: strerror(errno))))." }
        if case .command = candidate.method { return nil }
        guard path.hasPrefix(candidate.allowedParent + "/") else { return "It is outside the folder this cleanup covers." }
        if (st.st_mode & S_IFMT) == S_IFLNK { return "It is a symbolic link; the item it points to is left alone." }
        let parent = (path as NSString).deletingLastPathComponent
        guard URL(fileURLWithPath: parent).resolvingSymlinksInPath().path == parent else {
            return "A folder in its path is a symbolic link."
        }
        var homeStat = stat()
        guard lstat(home, &homeStat) == 0, st.st_dev == homeStat.st_dev else { return "It is on a different volume." }
        guard st.st_uid == getuid() else { return "It is owned by another user." }
        if st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { return "It is locked in Finder." }
        if FileManager.default.fileExists(atPath: path + "/KEEP") || FileManager.default.fileExists(atPath: parent + "/KEEP") {
            return "It is marked to keep (a KEEP file is present)."
        }
        guard access(parent, W_OK) == 0 else { return "Mac Pulse doesn't have permission to move it." }
        if candidate.group == "projectBuilds" {
            let name = (path as NSString).lastPathComponent
            guard StorageScanner.artifactKind(name: name, path: path, parent: parent) != nil else {
                return "It no longer looks like a build folder."
            }
        }
        return nil
    }

    /// Measures the item now and compares it with an earlier check (from the preview), when given.
    func check(_ candidate: CleanupCandidate, running: RunningSet, now: Date, previous: CleanupCheck? = nil) async -> CleanupCheck {
        let blocking = candidate.blockers.filter { $0.isRunning(in: running) }.map(\.title)
        if let refusal = pathRefusal(candidate) {
            return CleanupCheck(size: 0, modified: nil, itemCount: 0, refusal: refusal)
        }
        let measured = await Self.measure(candidate.path)
        let contents = candidate.method == .trash ? Self.inspect(candidate.path, archives: ["derivedData", "projectBuilds"].contains(candidate.group))
            : (keep: false, releaseFiles: [])
        func refuse(_ reason: String) -> CleanupCheck {
            CleanupCheck(size: measured.size, modified: measured.modified, itemCount: measured.count, refusal: reason,
                         releaseFiles: contents.releaseFiles)
        }
        if !blocking.isEmpty {
            return refuse("Quit \(ListFormatter.localizedString(byJoining: blocking)) first.")
        }
        if contents.keep { return refuse("It is marked to keep (a KEEP file is inside it).") }
        // An unread folder could hide recent changes or a KEEP file.
        if candidate.method == .trash, measured.unreadable > 0 { return refuse("Part of it can't be read, so it can't be checked.") }
        if candidate.minimumIdle > 0, let modified = measured.modified, now.timeIntervalSince(modified) < candidate.minimumIdle {
            return refuse("Changed \(modified.formatted(.relative(presentation: .named))); it may be in use.")
        }
        if let previous, previous.isAllowed {
            let difference = measured.size > previous.size ? measured.size - previous.size : previous.size - measured.size
            let newer = (measured.modified ?? .distantPast) > (previous.modified ?? .distantPast).addingTimeInterval(1)
            // Copied files can keep old dates, so new release files are compared by name.
            if !Set(contents.releaseFiles).isSubset(of: previous.releaseFiles) {
                return refuse("Release files were added since you reviewed it. Review it again.")
            }
            if newer || difference > max(previous.size / 10, 50_000_000) {
                return refuse("It changed since you reviewed it. Review it again.")
            }
        }
        return CleanupCheck(size: measured.size, modified: measured.modified, itemCount: measured.count, refusal: nil,
                            releaseFiles: contents.releaseFiles)
    }

    static func measure(_ path: String) async -> (size: UInt64, modified: Date?, count: Int, unreadable: Int) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return (0, nil, 0, 0) }
        if (st.st_mode & S_IFMT) != S_IFDIR {
            return (UInt64(max(0, st.st_blocks)) * 512, Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), 1, 0)
        }
        let report = await StorageScanner(home: path).scan(roots: [path])
        let entry = report.roots.first
        return (entry?.size ?? 0, entry?.modified, entry?.fileCount ?? 0, entry?.unreadable ?? 1)
    }

    /// App packages, installers, Xcode archives and signing keys: hard or impossible to recreate exactly.
    static let releaseExtensions: Set<String> = ["apk", "apks", "aab", "ipa", "xcarchive", "dmg", "pkg", "mpkg", "xip", "msi", "msix",
                                                 "appx", "exe", "deb", "rpm", "appimage", "jks", "keystore", "p12", "pfx", "p8"]
    /// Compressed files are normal in download caches, so they count only in build folders.
    static let archiveExtensions: Set<String> = ["zip", "tgz", "gz", "xz", "bz2", "7z", "tar"]

    /// Looks for a KEEP file and for release files at any depth, by name. Symbolic links are not followed.
    /// Returns every distinct release file name, so two checks can be compared.
    static func inspect(_ path: String, archives: Bool) -> (keep: Bool, releaseFiles: [String]) {
        guard let cPath = strdup(path) else { return (true, []) }
        defer { free(cPath) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT | FTS_XDEV, nil) else { return (true, []) }
        defer { fts_close(fts) }
        var found: Set<String> = []
        while let item = fts_read(fts) {
            guard item.pointee.fts_info != UInt16(FTS_DP) else { continue }
            let name = (String(cString: item.pointee.fts_path) as NSString).lastPathComponent
            if name == "KEEP", item.pointee.fts_level > 0 { return (true, []) }
            let type = (name as NSString).pathExtension.lowercased()
            if releaseExtensions.contains(type) || (archives && archiveExtensions.contains(type)) { found.insert(name) }
        }
        return (false, found.sorted())
    }
}

// MARK: Commands

enum CommandResolver {
    /// Locations searched for tools. GUI apps don't inherit a shell PATH, so nothing else is consulted.
    static func searchDirectories(home: String) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.cargo/bin", "/usr/local/go/bin"]
    }

    static func resolve(_ command: CleanupCommand, home: String) -> ResolvedCommand? {
        let executable: String?
        if command.tool == "simctl" {
            executable = StorageInventory.simctlPath
        } else {
            executable = searchDirectories(home: home).map { $0 + "/" + command.tool }.first(where: isTrustedExecutable)
        }
        guard let executable, isTrustedExecutable(executable) else { return nil }
        let directory = (executable as NSString).deletingLastPathComponent
        var environment = ["HOME": home, "PATH": "\(directory):/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        if command == .homebrewCleanup {
            environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            environment["HOMEBREW_NO_ANALYTICS"] = "1"
        }
        return ResolvedCommand(executable: executable, arguments: command.arguments, environment: environment)
    }

    /// A regular, executable file owned by root or you and not writable by others, after resolving links.
    static func isTrustedExecutable(_ path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var st = stat()
        guard stat(resolved, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(resolved, X_OK) == 0 else { return false }
        return (st.st_uid == 0 || st.st_uid == getuid()) && (st.st_mode & 0o022) == 0
    }
}

// MARK: Execution and history

struct CleanupItemResult: Codable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case movedToTrash, reclaimed, skipped, failed, cancelled, interrupted

        var title: String {
            switch self {
            case .movedToTrash: return "Moved to Trash"
            case .reclaimed: return "Cleaned"
            case .skipped: return "Skipped"
            case .failed: return "Failed"
            case .cancelled: return "Not started"
            case .interrupted: return "Stopped"
            }
        }
    }

    var id = UUID()
    let title: String
    let path: String
    let method: String
    let recoverable: Bool
    let estimated: UInt64
    var measuredBefore: UInt64 = 0
    var outcome: Outcome
    /// Bytes moved to the Trash, or bytes a command removed from the measured folder.
    var bytes: UInt64 = 0
    var message: String?
    var trashPath: String?
}

struct CleanupRun: Codable, Identifiable, Sendable {
    var id = UUID()
    let started: Date
    var finished: Date
    let freeBefore: UInt64?
    var freeAfter: UInt64?
    var items: [CleanupItemResult]

    var estimated: UInt64 { items.reduce(0) { $0 + $1.estimated } }
    var movedToTrash: UInt64 { items.filter { $0.outcome == .movedToTrash }.reduce(0) { $0 + $1.bytes } }
    /// Includes what a failed or stopped command had already removed.
    var reclaimed: UInt64 { items.filter { !$0.recoverable }.reduce(0) { $0 + $1.bytes } }
    var problems: [CleanupItemResult] { items.filter { [.failed, .skipped, .interrupted].contains($0.outcome) } }
    /// Change in free space during the run; other activity on the Mac also affects it.
    var freeSpaceChange: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return Int64(clamping: freeAfter) - Int64(clamping: freeBefore)
    }
}

final class CleanupExecutor: @unchecked Sendable {
    let cleanupGuard: CleanupGuard
    private let running: @Sendable () -> RunningSet
    private let trash: @Sendable (URL) throws -> URL?
    private let resolve: @Sendable (CleanupCommand) -> ResolvedCommand?
    private let freeSpace: @Sendable () -> UInt64?
    private let now: @Sendable () -> Date
    let commandTimeout: TimeInterval

    init(home: String = NSHomeDirectory(),
         running: @escaping @Sendable () -> RunningSet,
         trash: @escaping @Sendable (URL) throws -> URL? = { url in
             var result: NSURL?
             try FileManager.default.trashItem(at: url, resultingItemURL: &result)
             return result as URL?
         },
         resolve: (@Sendable (CleanupCommand) -> ResolvedCommand?)? = nil,
         freeSpace: @escaping @Sendable () -> UInt64? = { SystemSampler.readDisk()?.available },
         now: @escaping @Sendable () -> Date = { Date() },
         commandTimeout: TimeInterval = 20 * 60) {
        cleanupGuard = CleanupGuard(home: home)
        self.running = running
        self.trash = trash
        self.resolve = resolve ?? { CommandResolver.resolve($0, home: home) }
        self.freeSpace = freeSpace
        self.now = now
        self.commandTimeout = commandTimeout
    }

    /// Cleans items one at a time, revalidating each immediately before acting. Cancelling stops before the
    /// next item and terminates a running command. Permanent commands run only if their id is in `confirmedPermanent`.
    func run(_ candidates: [CleanupCandidate], previews: [String: CleanupCheck], confirmedPermanent: Set<String> = [],
             progress: @Sendable (Int, CleanupCandidate) -> Void = { _, _ in }) async -> CleanupRun {
        var run = CleanupRun(started: now(), finished: now(), freeBefore: freeSpace(), freeAfter: nil, items: [])
        for (index, candidate) in candidates.enumerated() {
            var result = CleanupItemResult(title: candidate.title, path: candidate.path, method: candidate.method.title,
                                           recoverable: candidate.method.isRecoverable, estimated: candidate.estimatedSize,
                                           outcome: .cancelled)
            if Task.isCancelled {
                result.message = "Stopped before this item."
                run.items.append(result)
                continue
            }
            guard candidate.method.isRecoverable || confirmedPermanent.contains(candidate.id) else {
                result.outcome = .skipped
                result.message = "Permanent deletion wasn't confirmed."
                run.items.append(result)
                continue
            }
            progress(index, candidate)
            let check = await cleanupGuard.check(candidate, running: running(), now: now(), previous: previews[candidate.id])
            result.measuredBefore = check.size
            if let refusal = check.refusal {
                result.outcome = .skipped
                result.message = refusal
            } else {
                switch candidate.method {
                case .trash: performTrash(candidate, check: check, into: &result)
                case .command(let command): await performCommand(command, candidate: candidate, check: check, into: &result)
                }
            }
            run.items.append(result)
        }
        run.finished = now()
        run.freeAfter = freeSpace()
        return run
    }

    private func performTrash(_ candidate: CleanupCandidate, check: CleanupCheck, into result: inout CleanupItemResult) {
        do {
            let destination = try trash(URL(fileURLWithPath: candidate.path))
            var st = stat()
            if lstat(candidate.path, &st) == 0 {
                result.outcome = .failed
                result.message = "It is still in its original location."
            } else {
                result.outcome = .movedToTrash
                result.bytes = check.size
                result.trashPath = destination?.path
            }
        } catch {
            result.outcome = .failed
            result.message = error.localizedDescription
        }
    }

    private func performCommand(_ command: CleanupCommand, candidate: CleanupCandidate, check: CleanupCheck,
                                into result: inout CleanupItemResult) async {
        guard let resolved = resolve(command) else {
            result.outcome = .skipped
            result.message = "\(command.tool) wasn't found in a standard location. Run “\(command.display)” in Terminal instead."
            return
        }
        let outcome = await CommandRunner.run(resolved, timeout: commandTimeout)
        let after = await CleanupGuard.measure(candidate.path)
        result.bytes = check.size > after.size ? check.size - after.size : 0
        result.message = outcome.output.isEmpty ? nil : String(outcome.output.suffix(600))
        switch outcome.status {
        case .finished(0): result.outcome = .reclaimed
        case .finished(let code):
            result.outcome = .failed
            result.message = "Exited with status \(code). " + (result.message ?? "")
        case .interrupted: result.outcome = .interrupted
        case .timedOut:
            result.outcome = .interrupted
            result.message = "Stopped after \(Int(commandTimeout / 60)) minutes. " + (result.message ?? "")
        case .launchFailed(let reason):
            result.outcome = .failed
            result.message = reason
        }
    }
}

enum CommandRunner {
    enum Status: Equatable, Sendable {
        case finished(Int32), interrupted, timedOut, launchFailed(String)
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            if data.count > 8192 { data.removeFirst(data.count - 8192) }
            lock.unlock()
        }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Runs without a shell. Cancelling the calling task terminates the process.
    static func run(_ command: ResolvedCommand, timeout: TimeInterval) async -> (status: Status, output: String) {
        let process = Process()
        let pipe = Pipe()
        let output = Output()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in output.append(handle.availableData) }
        let timedOut = Output()
        let status: Status = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { finished in
                    continuation.resume(returning: .finished(finished.terminationStatus))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(returning: .launchFailed(error.localizedDescription))
                    return
                }
                // A stop that arrived just before launch found nothing running to terminate.
                if Task.isCancelled { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning {
                        timedOut.append(Data("1".utf8))
                        process.terminate()
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        output.append(pipe.fileHandleForReading.readDataToEndOfFile())
        if case .finished = status, !timedOut.text.isEmpty { return (.timedOut, output.text) }
        if case .finished(let code) = status, code != 0, Task.isCancelled { return (.interrupted, output.text) }
        return (status, output.text)
    }
}

/// A small JSON file in Application Support, readable only by you.
struct JSONFileStore<Value: Codable>: Sendable {
    let url: URL

    static func applicationSupport(_ name: String) -> JSONFileStore {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Pulse", isDirectory: true)
        return JSONFileStore(url: folder.appendingPathComponent(name))
    }

    func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
