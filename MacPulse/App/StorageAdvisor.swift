import Foundation

/// How careful to be before removing something.
enum StorageSafety: Int, CaseIterable, Comparable, Sendable {
    case safe, review, personal, automatic

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .safe: return "Safe to clear"
        case .review: return "Review first"
        case .personal: return "Your files"
        case .automatic: return "Managed by macOS"
        }
    }

    var explanation: String {
        switch self {
        case .safe: return "Rebuilt or downloaded again automatically when needed."
        case .review: return "Removable, but check that you no longer need it."
        case .personal: return "Only you can decide what to keep. Consider archiving instead of deleting."
        case .automatic: return "macOS reclaims this on its own; good to know when the numbers look odd."
        }
    }
}

enum StorageAction: Hashable, Sendable {
    case reveal(String)
    case open(String)
    case copy(String)

    var title: String {
        switch self {
        case .reveal: return "Show in Finder"
        case .open(let url): return url.hasPrefix("x-apple.systempreferences") ? "Open System Settings" : "Open"
        case .copy: return "Copy Command"
        }
    }
}

struct SuggestionItem: Sendable, Identifiable {
    let title: String
    let detail: String
    let size: UInt64
    var path: String?
    var command: String?
    var id: String { (path ?? "") + "|" + title + "|" + (command ?? "") }
}

struct StorageSuggestion: Sendable, Identifiable {
    let id: String
    let title: String
    let summary: String
    let reclaimable: UInt64
    let safety: StorageSafety
    let steps: [String]
    var actions: [StorageAction] = []
    var items: [SuggestionItem] = []
    /// True when part of the location could not be read, so the size is a lower bound.
    var incomplete = false
}

/// A part of the disk, labelled with how System Settings › Storage usually counts it.
struct StorageArea: Sendable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    let countedAs: String
    let locations: [StorageEntry]
    var size: UInt64 { locations.reduce(0) { $0 + $1.size } }

    /// Compact name for legends.
    var shortTitle: String {
        switch id {
        case "files": return "Your files"
        case "developer": return "Developer"
        case "caches": return "Caches & logs"
        case "hidden": return "Hidden"
        case "system": return "System-wide"
        default: return title
        }
    }
}

/// Turns a read-only scan into concrete advice. Deterministic for a given report, inventory, and date.
struct StorageAdvisor {
    let report: StorageReport
    let inventory: StorageInventory
    let duplicates: [DuplicateGroup]?
    let disk: DiskReading?
    let now: Date

    private var home: String { report.home }
    private static let day: TimeInterval = 86_400

    static let developerHiddenFolders: Set<String> = [
        ".android", ".bun", ".cargo", ".cocoapods", ".colima", ".conda", ".docker", ".expo", ".gem", ".gradle",
        ".lmstudio", ".m2", ".npm", ".nvm", ".ollama", ".orbstack", ".platformio", ".pyenv", ".rustup",
        ".swiftpm", ".vscode", ".cursor", ".yarn", ".pnpm-store", ".deno", ".rbenv", ".sdkman", ".dartServer",
        ".pub-cache", ".flutter", ".kube", ".minikube", ".vagrant.d", ".terraform.d",
    ]

    /// Caches with an official cleanup command. Paths are relative to the home folder.
    static let packageCaches: [(title: String, path: String, command: String?)] = [
        ("Homebrew downloads", "Library/Caches/Homebrew", "brew cleanup --prune=all"),
        ("npm cache", ".npm/_cacache", "npm cache clean --force"),
        ("Yarn cache", "Library/Caches/Yarn", "yarn cache clean"),
        ("pnpm store", "Library/pnpm/store", "pnpm store prune"),
        ("pip cache", "Library/Caches/pip", "pip cache purge"),
        ("uv cache", ".cache/uv", "uv cache clean"),
        ("Bun cache", ".bun/install/cache", "bun pm cache rm"),
        ("CocoaPods cache", "Library/Caches/CocoaPods", "pod cache clean --all"),
        ("Swift Package Manager cache", "Library/Caches/org.swift.swiftpm", nil),
        ("Gradle caches", ".gradle/caches", nil),
        ("Gradle wrapper downloads", ".gradle/wrapper/dists", nil),
        ("Maven repository", ".m2/repository", nil),
        ("Go build cache", "Library/Caches/go-build", "go clean -cache"),
        ("Cargo registry", ".cargo/registry", nil),
        ("Playwright browsers", "Library/Caches/ms-playwright", "npx playwright uninstall --all"),
        ("Puppeteer browsers", ".cache/puppeteer", nil),
        ("pre-commit environments", ".cache/pre-commit", "pre-commit clean"),
        ("JetBrains caches", "Library/Caches/JetBrains", nil),
        ("Conda packages", "miniconda3/pkgs", "conda clean --all"),
        ("Conda packages", "anaconda3/pkgs", "conda clean --all"),
        ("Conda packages", "opt/anaconda3/pkgs", "conda clean --all"),
    ]

    // MARK: Suggestions

    func suggestions() -> [StorageSuggestion] {
        let list: [StorageSuggestion?] = [
            derivedData(), testDevices(), projectBuilds(), simulatorCaches(), deviceSupport(), unavailableSimulators(),
            packageCacheSuggestion(), appCaches(), logs(), trash(), installers(), iosUpdates(),
            idleSimulators(), oldRuntimes(), dependencies(), archives(), extraXcodes(), containers(), aiModels(),
            android(), unusedApps(), iosBackups(), largeAppData(), soundLibraries(),
            duplicateSuggestion(), oldLargeFiles(), oldDownloads(), virtualDisks(), messages(), mail(), photos(),
            temporaryItems(), swap(), snapshots(), purgeable(),
        ]
        return list.compactMap { $0 }.sorted {
            $0.safety != $1.safety ? $0.safety < $1.safety : $0.reclaimable > $1.reclaimable
        }
    }

    private func path(_ relative: String) -> String { home + "/" + relative }

    private func age(_ date: Date?) -> String {
        guard let date else { return "no date recorded" }
        let days = Int(now.timeIntervalSince(date) / Self.day)
        switch days {
        case ..<1: return "changed today"
        case 1: return "changed yesterday"
        case ..<60: return "changed \(days) days ago"
        case ..<730: return "changed \(days / 30) months ago"
        default: return "changed \(days / 365) years ago"
        }
    }

    private func olderThan(_ date: Date?, days: Double) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) > days * Self.day
    }

    private func items(_ entries: [StorageEntry], minimum: UInt64 = 1_000_000, limit: Int = 12,
                       title: (StorageEntry) -> String = { $0.name }) -> [SuggestionItem] {
        entries.filter { $0.size >= minimum }.prefix(limit).map {
            SuggestionItem(title: title($0), detail: age($0.modified).capitalizedFirst, size: $0.size, path: $0.path)
        }
    }

    private func derivedData() -> StorageSuggestion? {
        let folder = path("Library/Developer/Xcode/DerivedData")
        guard let entry = report.entry(at: folder), entry.size >= 200_000_000 else { return nil }
        let stale = entry.children.filter { olderThan($0.modified, days: 14) }.reduce(0) { $0 + $1.size }
        return StorageSuggestion(id: "derivedData", title: "Xcode build data (DerivedData)",
            summary: "Indexes and build products for every project Xcode has opened. \(MetricFormat.disk(stale)) belongs to projects not built in two weeks. Xcode rebuilds whatever you delete the next time you build.",
            reclaimable: entry.size, safety: .safe,
            steps: ["Quit Xcode.", "Show the folder in Finder and move the project folders you don't need to the Trash (or the whole folder's contents).",
                    "Empty the Trash to free the space."],
            actions: [.reveal(folder)],
            items: items(entry.children) { $0.name.strippingHashSuffix })
    }

    private func projectBuilds() -> StorageSuggestion? {
        let kinds: Set<ProjectArtifactKind> = [.xcodeBuild, .testResults, .swiftBuild, .rustTarget, .gradleBuild]
        let builds = report.artifacts.filter { kinds.contains($0.kind) && $0.size >= 10_000_000 }
        let total = builds.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        return StorageSuggestion(id: "projectBuilds", title: "Build output inside your projects",
            summary: "Build folders, DerivedData copies, and test result bundles stored next to project sources. The next build recreates them, but release packages and test results inside can't be recreated exactly.",
            reclaimable: total, safety: .review,
            steps: ["Keep any result bundles you cite as evidence.", "Move the others to the Trash, or run your project's clean command."],
            items: builds.prefix(15).map {
                SuggestionItem(title: "\(($0.project as NSString).lastPathComponent) · \($0.name)",
                               detail: "\($0.kind.title) · \(age($0.modified))", size: $0.size, path: $0.path)
            })
    }

    private func simulatorCaches() -> StorageSuggestion? {
        let folders = [path("Library/Developer/Xcode/UserData/Previews"), path("Library/Developer/XCPGDevices"),
                       path("Library/Developer/CoreSimulator/Caches"), "/Library/Developer/CoreSimulator/Caches"]
        let entries = folders.compactMap(report.entry(at:)).filter { $0.size > 0 }
        let total = entries.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        let names = [folders[0]: "SwiftUI preview simulators", folders[1]: "Playground simulators",
                     folders[2]: "Simulator caches", folders[3]: "Shared simulator caches"]
        return StorageSuggestion(id: "simulatorCaches", title: "Xcode preview and simulator caches",
            summary: "Simulators Xcode creates for SwiftUI previews and playgrounds, plus simulator dyld caches. Xcode recreates them when needed.",
            reclaimable: total, safety: .safe,
            steps: ["Quit Xcode and the Simulator app.", "Run the command to remove preview simulators, then move the cache folders' contents to the Trash."],
            actions: [.copy("xcrun simctl --set previews delete all")],
            items: entries.map { SuggestionItem(title: names[$0.path] ?? $0.name, detail: $0.path.abbreviatingHome(home),
                                                size: $0.size, path: $0.path) })
    }

    private func deviceSupport() -> StorageSuggestion? {
        let platforms = ["iOS", "watchOS", "tvOS", "visionOS", "macOS"]
        var removable: [SuggestionItem] = []
        for platform in platforms {
            guard let folder = report.entry(at: path("Library/Developer/Xcode/\(platform) DeviceSupport")) else { continue }
            // Folders are named "<model> <version> (<build>)" (or just "<version> (<build>)" in older Xcode);
            // keep the most recently used version for each device model.
            let byModel = Dictionary(grouping: folder.children.filter(\.isDirectory)) { Self.deviceModel($0.name) }
            for versions in byModel.values {
                let ordered = versions.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
                removable += ordered.dropFirst().map {
                    SuggestionItem(title: $0.name.first?.isNumber == true ? "\(platform) \($0.name)" : $0.name,
                                   detail: age($0.modified).capitalizedFirst, size: $0.size, path: $0.path)
                }
            }
        }
        let total = removable.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        return StorageSuggestion(id: "deviceSupport", title: "Debug symbols for older device versions",
            summary: "Xcode copies several gigabytes of symbols for each OS version of every device you connect. The most recent version for each device is kept out of this list; the others are needed to read crash reports from those versions, and Xcode can copy them again only from a device still running them.",
            reclaimable: total, safety: .review,
            steps: ["Show each folder in Finder and move it to the Trash."],
            items: removable.sorted { $0.size > $1.size })
    }

    /// "iPhone17,2 27.2.1 (24B156)" → "iPhone17,2"; "17.0 (21A329)" → "".
    static func deviceModel(_ folder: String) -> String {
        let words = folder.split(separator: " ")
        guard let versionIndex = words.firstIndex(where: { $0.first?.isNumber == true && $0.contains(".") }) else { return folder }
        return words[..<versionIndex].joined(separator: " ")
    }

    private func testDevices() -> StorageSuggestion? {
        let folder = path("Library/Developer/XCTestDevices")
        guard let entry = report.entry(at: folder), entry.size >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "testDevices", title: "Simulator clones left by parallel testing",
            summary: "When tests run in parallel, Xcode clones a simulator for each worker and often leaves the clones behind. Each holds a full copy of the simulator's data. Xcode makes new clones the next time tests run in parallel.",
            reclaimable: entry.size, safety: .safe,
            steps: ["Wait until no tests are running.", "Run the command in Terminal to delete every test clone. Your regular simulators are not affected."],
            actions: [.copy("xcrun simctl --set testing delete all"), .reveal(folder)],
            items: items(entry.children, limit: 8) { _ in "Test clone" } + (entry.children.count > 8
                ? [SuggestionItem(title: "\(entry.children.count - 8) more clones", detail: "",
                                  size: entry.children.dropFirst(8).reduce(0) { $0 + $1.size })] : []))
    }

    private func unavailableSimulators() -> StorageSuggestion? {
        let devices = inventory.devices.filter { !$0.isAvailable }
        let total = devices.reduce(0) { $0 + $1.size }
        guard !devices.isEmpty, total >= 50_000_000 else { return nil }
        return StorageSuggestion(id: "unavailableSimulators", title: "Simulators for runtimes that are no longer installed",
            summary: "These simulators can't start because their iOS, watchOS, or other runtime was removed. Their data is left behind.",
            reclaimable: total, safety: .safe,
            steps: ["Run the command in Terminal. It removes only unavailable simulators."],
            actions: [.copy("xcrun simctl delete unavailable")],
            items: devices.map { SuggestionItem(title: $0.name, detail: $0.runtime, size: $0.size) })
    }

    private func idleSimulators() -> StorageSuggestion? {
        let devices = inventory.devices.filter { $0.isAvailable && olderThan($0.lastUsed, days: 30) && $0.size >= 100_000_000 }
        let total = devices.reduce(0) { $0 + $1.size }
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "idleSimulators", title: "Simulators you haven't used in a month",
            summary: "Each simulator keeps its own installed apps and data. Deleting one removes that data; you can create a fresh one any time.",
            reclaimable: total, safety: .review,
            steps: ["Delete them in Xcode › Window › Devices and Simulators, or run the command shown for a simulator."],
            items: devices.map {
                SuggestionItem(title: $0.name, detail: "\($0.runtime) · \($0.lastUsed.map { "last used \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "no use recorded")",
                               size: $0.size, command: "xcrun simctl delete \($0.udid)")
            })
    }

    private func oldRuntimes() -> StorageSuggestion? {
        let newest = Dictionary(grouping: inventory.runtimes, by: \.platform).mapValues { runtimes in
            runtimes.map(\.version).max { $0.compare($1, options: .numeric) == .orderedAscending } ?? ""
        }
        let candidates = inventory.runtimes.filter {
            $0.deletable && ($0.version != newest[$0.platform] || olderThan($0.lastUsed, days: 90))
        }
        let total = candidates.reduce(0) { $0 + $1.size }
        guard total >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "runtimes", title: "Older or unused simulator runtimes",
            summary: "Simulator runtimes are multi-gigabyte system images stored outside your home folder, so they show up as System Data. Keep the versions your apps still support.",
            reclaimable: total, safety: .review,
            steps: ["Open Xcode › Settings › Components and delete runtimes you no longer test on, or run the command for a runtime."],
            items: candidates.map {
                SuggestionItem(title: $0.name, detail: $0.version == newest[$0.platform] ? "Newest \($0.platform), \($0.lastUsed.map { "last used \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "no use recorded")" : "Newer \($0.platform) runtime installed",
                               size: $0.size, command: "xcrun simctl runtime delete \($0.identifier)")
            })
    }

    private func archives() -> StorageSuggestion? {
        guard let folder = report.entry(at: path("Library/Developer/Xcode/Archives")) else { return nil }
        let archives = folder.children.flatMap { $0.children.isEmpty ? [$0] : $0.children }
            .filter { olderThan($0.modified, days: 365) }
        let total = archives.reduce(0) { $0 + $1.size }
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "archives", title: "Xcode archives older than a year",
            summary: "Archives hold the app and debug symbols for each build you archived. Keep the ones for versions still in users' hands so crash reports can be symbolicated.",
            reclaimable: total, safety: .review,
            steps: ["Open Xcode › Window › Organizer › Archives and delete archives you no longer need."],
            actions: [.reveal(folder.path)],
            items: items(archives.sorted { $0.size > $1.size }) { $0.name.replacingOccurrences(of: ".xcarchive", with: "") })
    }

    private func extraXcodes() -> StorageSuggestion? {
        let xcodes = inventory.apps.filter { $0.name.hasPrefix("Xcode") }
        guard xcodes.count > 1 else { return nil }
        let extras = xcodes.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }.dropFirst()
        return StorageSuggestion(id: "xcodes", title: "More than one copy of Xcode",
            summary: "Each Xcode is a large app. Keep a beta or older Xcode only while you need it.",
            reclaimable: extras.reduce(0) { $0 + $1.size }, safety: .review,
            steps: ["Quit Xcode, then move the copies you don't need from Applications to the Trash."],
            items: extras.map { SuggestionItem(title: $0.name, detail: lastUsed($0.lastUsed), size: $0.size, path: $0.path) })
    }

    private func dependencies() -> StorageSuggestion? {
        let kinds: Set<ProjectArtifactKind> = [.nodeModules, .pythonEnvironment, .pods]
        let idle = report.artifacts.filter { kinds.contains($0.kind) && $0.size >= 20_000_000 && olderThan($0.modified, days: 60) }
        let total = idle.reduce(0) { $0 + $1.size }
        guard total >= 300_000_000 else { return nil }
        return StorageSuggestion(id: "dependencies", title: "Installed dependencies in projects idle for 2+ months",
            summary: "node_modules, Python environments, and Pods can be reinstalled from each project's lock file. Removing them from projects you aren't working on frees space without touching your code.",
            reclaimable: total, safety: .review,
            steps: ["Make sure the project has a lock file or requirements list.", "Move the folder to the Trash; reinstall when you return to the project."],
            items: idle.prefix(20).map {
                SuggestionItem(title: "\(($0.project as NSString).lastPathComponent) · \($0.kind.title)",
                               detail: "\(age($0.modified).capitalizedFirst) · restore with \($0.kind.restore)", size: $0.size, path: $0.path)
            })
    }

    private func packageCacheSuggestion() -> StorageSuggestion? {
        var seen = Set<String>()
        let found = Self.packageCaches.compactMap { cache -> SuggestionItem? in
            let full = path(cache.path)
            guard seen.insert(full).inserted, let entry = report.entry(at: full), entry.size >= 50_000_000 else { return nil }
            return SuggestionItem(title: cache.title, detail: cache.command.map { "Run: \($0)" } ?? full.abbreviatingHome(home),
                                  size: entry.size, path: full, command: cache.command)
        }.sorted { $0.size > $1.size }
        let total = found.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        return StorageSuggestion(id: "packageCaches", title: "Developer package caches",
            summary: "Downloaded packages kept so installs are faster. Each tool downloads what it needs again later.",
            reclaimable: total, safety: .safe,
            steps: ["Use the tool's own cleanup command where one is listed; it knows what is safe to drop.",
                    "For the others, quit the tool and move the folder to the Trash."],
            items: found)
    }

    private var coveredPaths: Set<String> {
        var paths = Set(Self.packageCaches.map { path($0.path) })
        paths.formUnion([path("Library/Caches/com.apple.dt.Xcode"), path("Library/Application Support/MobileSync"),
                         path("Library/Containers/com.docker.docker"), path("Library/Caches/Homebrew")])
        return paths
    }

    private func appCaches() -> StorageSuggestion? {
        guard let caches = report.entry(at: path("Library/Caches")) else { return nil }
        let covered = coveredPaths
        let entries = caches.children.filter { child in !covered.contains { $0 == child.path || $0.hasPrefix(child.path + "/") } }
        let total = entries.reduce(0) { $0 + $1.size } + caches.smallerSize
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "appCaches", title: "App caches",
            summary: "Apps store downloaded and generated data here to start faster. Apps recreate their caches, so a cleared cache can make the app briefly slower and use the space again over time.",
            reclaimable: total, safety: .safe,
            steps: ["Quit the app first.", "Move its folder in Caches to the Trash. Focus on the largest; small caches aren't worth it."],
            actions: [.reveal(caches.path)],
            items: items(entries, minimum: 100_000_000, limit: 10), incomplete: caches.unreadable > 0)
    }

    private func logs() -> StorageSuggestion? {
        let folders = [path("Library/Logs"), "/Library/Logs", "/private/var/log"]
        let entries = folders.compactMap(report.entry(at:))
        let total = entries.reduce(0) { $0 + $1.size }
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "logs", title: "Logs and diagnostic reports",
            summary: "Records apps and macOS write while running. Old logs are only useful when you are troubleshooting.",
            reclaimable: total, safety: .safe,
            steps: ["Show the folder and move old logs, especially large ones from a single app, to the Trash. Files in /Library and /private/var may need an administrator password."],
            actions: [.reveal(folders[0])],
            items: items(entries.flatMap(\.children).sorted { $0.size > $1.size }, minimum: 50_000_000) { $0.path.abbreviatingHome(home) })
    }

    private func trash() -> StorageSuggestion? {
        let folder = path(".Trash")
        if report.isProtected(folder) {
            return nil
        }
        guard let entry = report.entry(at: folder), entry.size >= 100_000_000 else { return nil }
        return StorageSuggestion(id: "trash", title: "Items in the Trash",
            summary: "Files in the Trash still take up space until it is emptied.",
            reclaimable: entry.size, safety: .safe,
            steps: ["Check the Trash for anything you want back.", "In Finder, choose Finder › Empty Trash."],
            actions: [.reveal(folder)])
    }

    private func installers() -> StorageSuggestion? {
        let total = report.installers.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        return StorageSuggestion(id: "installers", title: "Installers and disk images",
            summary: "Downloaded .dmg, .pkg, .xip, and similar files are not needed once the app is installed.",
            reclaimable: total, safety: .safe,
            steps: ["Keep installers you can't download again.", "Move the rest to the Trash."],
            items: report.installers.prefix(20).map {
                SuggestionItem(title: $0.name, detail: "\(age($0.modified).capitalizedFirst) · \(($0.path as NSString).deletingLastPathComponent.abbreviatingHome(home))",
                               size: $0.size, path: $0.path)
            })
    }

    private func iosUpdates() -> StorageSuggestion? {
        let entries = ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"]
            .compactMap { report.entry(at: path("Library/iTunes/\($0)")) }
        let total = entries.reduce(0) { $0 + $1.size }
        guard total >= 200_000_000 else { return nil }
        return StorageSuggestion(id: "iosUpdates", title: "Downloaded iPhone and iPad software",
            summary: "Full OS images downloaded while updating or restoring a device. They are downloaded again if needed.",
            reclaimable: total, safety: .safe, steps: ["Move the files to the Trash."],
            items: items(entries.flatMap(\.children)))
    }

    private func containers() -> StorageSuggestion? {
        let candidates: [(String, String, String)] = [
            ("Library/Containers/com.docker.docker/Data/vms", "Docker Desktop disk", "docker system df"),
            (".orbstack", "OrbStack data", "orb prune"),
            (".colima", "Colima virtual machines", "docker system df"),
        ]
        let found = candidates.compactMap { relative, title, command -> SuggestionItem? in
            guard let entry = report.entry(at: path(relative)), entry.size >= 500_000_000 else { return nil }
            return SuggestionItem(title: title, detail: entry.path.abbreviatingHome(home), size: entry.size, path: entry.path, command: command)
        }
        let total = found.reduce(0) { $0 + $1.size }
        guard total > 0 else { return nil }
        return StorageSuggestion(id: "containers", title: "Container images and volumes",
            summary: "Docker-style tools keep images, stopped containers, build cache, and volumes in one large virtual disk. Removing unused images frees space inside it; Docker Desktop then returns that space to macOS.",
            reclaimable: total, safety: .review,
            steps: ["Run `docker system df` to see what is reclaimable.", "Run `docker system prune` to remove stopped containers, unused networks, dangling images, and build cache (add `--volumes` only if you don't need unused volumes)."],
            actions: [.copy("docker system prune")], items: found)
    }

    private func aiModels() -> StorageSuggestion? {
        let candidates: [(String, String, String?)] = [
            (".lmstudio/models", "LM Studio models", nil), (".cache/lm-studio/models", "LM Studio models", nil),
            (".ollama/models", "Ollama models", "ollama list"), (".cache/huggingface", "Hugging Face cache", "hf cache scan"),
            ("Library/Application Support/Jan", "Jan models", nil), ("Library/Containers/com.diffusionbee.diffusionbee", "DiffusionBee models", nil),
        ]
        let found = candidates.compactMap { relative, title, command -> SuggestionItem? in
            guard let entry = report.entry(at: path(relative)), entry.size >= 500_000_000 else { return nil }
            let detail = entry.children.prefix(3).map(\.name).joined(separator: ", ")
            return SuggestionItem(title: title, detail: detail.isEmpty ? entry.path.abbreviatingHome(home) : detail,
                                  size: entry.size, path: entry.path, command: command)
        }
        let total = found.reduce(0) { $0 + $1.size }
        guard total >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "aiModels", title: "Downloaded AI models",
            summary: "Local language and image models are often several gigabytes each. Remove models you tried once; they can be downloaded again.",
            reclaimable: total, safety: .review,
            steps: ["Delete models from inside the app (LM Studio › My Models, `ollama rm <model>`, `hf cache delete`) so its index stays correct."],
            items: found)
    }

    private func android() -> StorageSuggestion? {
        let entries = [path(".android/avd"), path("Library/Android/sdk/system-images")].compactMap(report.entry(at:))
        let total = entries.reduce(0) { $0 + $1.size }
        guard total >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "android", title: "Android emulators and system images",
            summary: "Each emulator keeps a full disk image, and each system image is downloaded separately.",
            reclaimable: total, safety: .review,
            steps: ["In Android Studio, delete unused emulators in Device Manager and unused system images in Settings › Android SDK."],
            items: items(entries.flatMap(\.children)))
    }

    private func lastUsed(_ date: Date?) -> String {
        date.map { "Last opened \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No record of being opened"
    }

    private func unusedApps() -> StorageSuggestion? {
        let unused = inventory.apps.filter {
            $0.size >= 300_000_000 && olderThan($0.lastUsed, days: 180) && !$0.name.hasPrefix("Xcode") && $0.name != "Mac Pulse"
        }
        let total = unused.reduce(0) { $0 + $1.size }
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "unusedApps", title: "Apps you haven't opened in 6 months",
            summary: "Based on Spotlight's last-opened date. Apps that run only in the background or from Terminal may show no record even when used.",
            reclaimable: total, safety: .review,
            steps: ["Uninstall with the app's own uninstaller if it has one; otherwise drag it from Applications to the Trash.",
                    "App Store apps can be reinstalled from your purchases."],
            items: unused.prefix(20).map { SuggestionItem(title: $0.name, detail: lastUsed($0.lastUsed), size: $0.size, path: $0.path) })
    }

    private func iosBackups() -> StorageSuggestion? {
        let folder = path("Library/Application Support/MobileSync/Backup")
        guard let entry = report.entry(at: folder), entry.size >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "iosBackups", title: "iPhone and iPad backups",
            summary: "Local device backups made by Finder. Old backups of devices you no longer own, or that now back up to iCloud, can go.",
            reclaimable: entry.size, safety: .review,
            steps: ["Connect the device (or not), open Finder, select a device › Manage Backups, then delete old backups there so Finder's list stays accurate."],
            items: items(entry.children) { "Backup \($0.name.prefix(8))…" })
    }

    private func largeAppData() -> StorageSuggestion? {
        let covered = coveredPaths
        let parents = ["Library/Application Support", "Library/Containers", "Library/Group Containers"]
        let entries = parents.compactMap { report.entry(at: path($0)) }.flatMap(\.children)
            .filter { child in child.size >= 2_000_000_000 && !covered.contains { $0 == child.path || $0.hasPrefix(child.path + "/") } }
            .sorted { $0.size > $1.size }
        let total = entries.reduce(0) { $0 + $1.size }
        guard total > 0 else { return nil }
        return StorageSuggestion(id: "appData", title: "Apps keeping a lot of data",
            summary: "Application Support and container folders hold app libraries, downloads, offline content, and caches. macOS counts them as System Data. Deleting them directly can lose settings or content.",
            reclaimable: total, safety: .review,
            steps: ["Open the app and look for a setting to clear its cache, offline downloads, or old projects.",
                    "If you uninstalled the app, its leftover folder can go to the Trash."],
            items: items(entries) { $0.name })
    }

    private func soundLibraries() -> StorageSuggestion? {
        let entries = ["/Library/Application Support/GarageBand", "/Library/Application Support/Logic",
                       "/Library/Audio/Apple Loops"].compactMap(report.entry(at:))
        let total = entries.reduce(0) { $0 + $1.size }
        guard total >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "soundLibraries", title: "GarageBand and Logic sound libraries",
            summary: "Instruments and loops downloaded by GarageBand or Logic Pro. Settings › Storage lists this as Music Creation.",
            reclaimable: total, safety: .review,
            steps: ["If you don't make music, open GarageBand › Sound Library › Remove Sound Library (or delete the app's Music Creation content in System Settings › General › Storage)."],
            actions: [.open("x-apple.systempreferences:com.apple.settings.Storage")], items: items(entries))
    }

    private func duplicateSuggestion() -> StorageSuggestion? {
        guard let duplicates else { return nil }
        let groups = duplicates.filter { $0.reclaimable >= 10_000_000 }
        let total = groups.reduce(0) { $0 + $1.reclaimable }
        guard total >= 100_000_000 else { return nil }
        return StorageSuggestion(id: "duplicates", title: "Duplicate files",
            summary: "Identical copies of the same file in your folders. Copies that already share space as APFS clones are counted as freeing little.",
            reclaimable: total, safety: .personal,
            steps: ["Open the Duplicates tab, decide which copy to keep, and move the others to the Trash."],
            items: groups.prefix(10).map {
                SuggestionItem(title: $0.files[0].name, detail: "\($0.files.count) copies",
                               size: $0.reclaimable, path: $0.files[0].path)
            })
    }

    private func oldLargeFiles() -> StorageSuggestion? {
        let installerPaths = Set(report.installers.map(\.path))
        let old = report.largeFiles.filter {
            $0.size >= 500_000_000 && report.isUserFile($0.path) && !installerPaths.contains($0.path)
                && olderThan($0.modified, days: 365) && olderThan(inventory.lastOpened[$0.path], days: 365)
        }
        let total = old.reduce(0) { $0 + $1.size }
        guard total >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "oldLargeFiles", title: "Large files untouched for over a year",
            summary: "Files over 500 MB that haven't been changed or opened in a year. Good candidates to archive to an external drive or iCloud Drive with Optimize Mac Storage turned on.",
            reclaimable: total, safety: .personal,
            steps: ["Review the list in Large & Old.", "Archive what you want to keep, then remove the local copy."],
            items: old.prefix(15).map {
                SuggestionItem(title: $0.name, detail: ($0.path as NSString).deletingLastPathComponent.abbreviatingHome(home),
                               size: $0.size, path: $0.path)
            })
    }

    private func oldDownloads() -> StorageSuggestion? {
        guard let downloads = report.entry(at: path("Downloads")) else { return nil }
        let old = downloads.children.filter { $0.size >= 50_000_000 && olderThan($0.modified, days: 180) }
        let total = old.reduce(0) { $0 + $1.size }
        guard total >= 500_000_000 else { return nil }
        return StorageSuggestion(id: "oldDownloads", title: "Old items in Downloads",
            summary: "Downloads that haven't changed in 6 months. Most are one-off files you've already used or saved elsewhere.",
            reclaimable: total, safety: .personal,
            steps: ["Move anything worth keeping into Documents, then move the rest to the Trash."],
            actions: [.reveal(downloads.path)], items: items(old, limit: 15))
    }

    private func virtualDisks() -> StorageSuggestion? {
        let extensions: Set<String> = ["vmdk", "vdi", "qcow2", "vhd", "vhdx", "hdd", "sparseimage", "img", "raw"]
        let disks = report.largeFiles.filter { extensions.contains($0.pathExtension) && !$0.path.contains("/com.docker.docker/") }
        let bundles = [path("Parallels"), path("Library/Containers/com.utmapp.UTM/Data/Documents"), path("Virtual Machines.localized")]
            .compactMap(report.entry(at:)).flatMap(\.children).filter { $0.size >= 1_000_000_000 }
        let found = disks.map { SuggestionItem(title: $0.name, detail: age($0.modified).capitalizedFirst, size: $0.size, path: $0.path) }
            + items(bundles)
        let total = found.reduce(0) { $0 + $1.size }
        guard total >= 2_000_000_000 else { return nil }
        return StorageSuggestion(id: "virtualDisks", title: "Virtual machines and disk images",
            summary: "Virtual machine disks grow as they're used and rarely shrink on their own.",
            reclaimable: total, safety: .review,
            steps: ["Delete VMs you no longer use from inside the VM app.", "For VMs you keep, the app may offer a compact or reclaim-space option."],
            items: found.sorted { $0.size > $1.size })
    }

    private func messages() -> StorageSuggestion? {
        let folder = path("Library/Messages")
        guard let entry = report.entry(at: folder), entry.size >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "messages", title: "Messages attachments",
            summary: "Photos, videos, and files from conversations are kept on this Mac. Messages in iCloud keeps only recent attachments locally when space is needed.",
            reclaimable: entry.size, safety: .personal,
            steps: ["Turn on Messages in iCloud (System Settings › General › Storage › Store in iCloud), or set Messages › Settings › General › Keep messages to 1 year.",
                    "Review large attachments in System Settings › General › Storage › Messages."],
            actions: [.open("x-apple.systempreferences:com.apple.settings.Storage")])
    }

    private func mail() -> StorageSuggestion? {
        let folders = [path("Library/Mail"), path("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")]
        let total = folders.compactMap(report.entry(at:)).reduce(0) { $0 + $1.size }
        guard total >= 2_000_000_000 else { return nil }
        return StorageSuggestion(id: "mail", title: "Mail messages and attachments",
            summary: "Mail keeps a local copy of messages and attachments for offline use.",
            reclaimable: total, safety: .personal,
            steps: ["In Mail › Settings › Accounts › Account Information, set Download Attachments to Recent or None.",
                    "Delete large attachments you have saved elsewhere (Message › Remove Attachments)."])
    }

    private func photos() -> StorageSuggestion? {
        guard let pictures = report.entry(at: path("Pictures")) else { return nil }
        let libraries = pictures.children.filter { $0.name.hasSuffix(".photoslibrary") && $0.size >= 5_000_000_000 }
        let total = libraries.reduce(0) { $0 + $1.size }
        guard total > 0 else { return nil }
        return StorageSuggestion(id: "photos", title: "Photos library",
            summary: "With iCloud Photos, Optimize Mac Storage keeps full-resolution originals in iCloud and smaller versions here when space is needed.",
            reclaimable: total, safety: .personal,
            steps: ["In Photos › Settings › iCloud, choose Optimize Mac Storage (requires iCloud Photos).",
                    "Empty the Recently Deleted album; it keeps photos for 30 days."],
            items: items(libraries))
    }

    private func temporaryItems() -> StorageSuggestion? {
        guard let root = StorageScanner.userTemporaryRoot, let entry = report.entry(at: root), entry.size >= 2_000_000_000 else { return nil }
        return StorageSuggestion(id: "temporary", title: "Temporary items and per-app caches",
            summary: "macOS keeps per-user temporary files and some app caches in a hidden system folder. Many are cleared when you restart.",
            reclaimable: entry.size, safety: .automatic,
            steps: ["Restart your Mac if it hasn't been restarted in a while.", "Avoid deleting files here by hand; running apps may still be using them."],
            items: items(entry.children.flatMap(\.children).sorted { $0.size > $1.size }, minimum: 500_000_000, limit: 6) { $0.name })
    }

    private func swap() -> StorageSuggestion? {
        guard let entry = report.entry(at: "/private/var/vm"), entry.size >= 4_000_000_000 else { return nil }
        return StorageSuggestion(id: "swap", title: "Swap and sleep image",
            summary: "Disk space macOS uses as extra memory and to save memory contents during sleep. It shrinks after memory pressure eases or after a restart.",
            reclaimable: entry.size, safety: .automatic,
            steps: ["Quit memory-heavy apps you aren't using.", "Restart to reclaim swap space that is no longer needed."],
            items: items(entry.children, limit: 6))
    }

    private func snapshots() -> StorageSuggestion? {
        guard let count = inventory.localSnapshots, count > 0 else { return nil }
        return StorageSuggestion(id: "snapshots", title: "Time Machine local snapshots (\(count))",
            summary: "Snapshots keep recently deleted or changed files so Time Machine can restore them. Their size can't be read without administrator access, and they are a common hidden part of System Data. macOS removes them automatically when space is needed and after 24 hours.",
            reclaimable: 0, safety: .automatic,
            steps: ["Usually nothing to do: wait, or let a backup complete.", "To remove them now, an administrator can run the command in Terminal."],
            actions: [.copy("tmutil thinlocalsnapshots / 999999999999 4")])
    }

    private func purgeable() -> StorageSuggestion? {
        guard let disk, disk.purgeable >= 1_000_000_000 else { return nil }
        return StorageSuggestion(id: "purgeable", title: "Purgeable space",
            summary: "Space macOS can free on demand, such as iCloud files that are also in the cloud and some caches. It counts as available, so it doesn't need cleaning.",
            reclaimable: disk.purgeable, safety: .automatic, steps: ["Nothing to do; macOS frees this when another app needs the room."])
    }

    // MARK: Breakdown

    func areas() -> [StorageArea] {
        let homeEntry = report.entry(at: home)
        let homeChildren = homeEntry?.children ?? []
        let library = report.entry(at: path("Library"))
        let systemLibrary = report.entry(at: "/Library")
        let cacheLike: Set<String> = ["Caches", "Logs"]
        let developerHidden = homeChildren.filter { Self.developerHiddenFolders.contains($0.name) }
        let otherHidden = homeChildren.filter { $0.name.hasPrefix(".") && !Self.developerHiddenFolders.contains($0.name)
            && $0.name != ".cache" && $0.name != ".Trash" }
        let rootsBy = { (paths: [String]) in paths.compactMap(report.entry(at:)) }
        let sorted = { (entries: [StorageEntry]) in entries.filter { $0.size > 0 }.sorted { $0.size > $1.size } }

        return [
            StorageArea(id: "files", title: "Your files", detail: "Documents, Downloads, Desktop, projects, and media in your home folder.",
                        icon: "doc.on.doc", countedAs: "Documents, Photos",
                        locations: sorted(homeChildren.filter { !$0.name.hasPrefix(".") && $0.name != "Library" && $0.name != "Applications" })),
            StorageArea(id: "apps", title: "Apps", detail: "Applications installed for all users and in your home folder.",
                        icon: "square.grid.3x3", countedAs: "Applications",
                        locations: sorted(rootsBy(["/Applications", path("Applications")]))),
            StorageArea(id: "developer", title: "Developer tools and data",
                        detail: "Xcode build data, simulators, device symbols, package managers, and SDKs.",
                        icon: "hammer", countedAs: "Developer, System Data",
                        locations: sorted(rootsBy([path("Library/Developer"), "/Library/Developer", "/opt/homebrew", "/usr/local", path("Library/Android")])
                                          + developerHidden)),
            StorageArea(id: "appData", title: "App data", detail: "Settings, libraries, and content apps keep in your Library folder.",
                        icon: "shippingbox", countedAs: "System Data, Mail, Messages",
                        locations: sorted((library?.children ?? []).filter { !cacheLike.contains($0.name) && $0.name != "Developer" && $0.name != "Android" })),
            StorageArea(id: "caches", title: "Caches, logs, and temporary items",
                        detail: "Data apps and macOS can recreate, plus swap and the sleep image.",
                        icon: "arrow.triangle.2.circlepath", countedAs: "System Data",
                        locations: sorted(rootsBy([path("Library/Caches"), path("Library/Logs"), path(".cache"), "/Library/Caches", "/Library/Logs",
                                                   "/private/var/log", "/private/var/vm"] + [StorageScanner.userTemporaryRoot].compactMap { $0 }))),
            StorageArea(id: "hidden", title: "Other hidden folders", detail: "Folders starting with a dot in your home folder, made by command-line tools.",
                        icon: "eye.slash", countedAs: "System Data", locations: sorted(otherHidden)),
            StorageArea(id: "system", title: "Shared and system-wide data",
                        detail: "Files in /Library for all users, shared folders, and macOS downloads such as simulator runtimes and language models.",
                        icon: "gearshape.2", countedAs: "System Data, macOS",
                        locations: sorted((systemLibrary?.children ?? []).filter { !["Developer", "Caches", "Logs"].contains($0.name) }
                                          + rootsBy(["/Users/Shared", "/System/Library/AssetsV2"]))),
            StorageArea(id: "trash", title: "Trash", detail: "Deleted files waiting to be emptied.", icon: "trash", countedAs: "System Data",
                        locations: sorted(rootsBy([path(".Trash")]))),
        ].filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }

    func abbreviatingHome(_ home: String) -> String {
        hasPrefix(home) ? "~" + dropFirst(home.count) : self
    }

    /// "MyApp-abcdefghijklmnopqrstuvwxyz" → "MyApp" for DerivedData folder names.
    var strippingHashSuffix: String {
        guard let dash = lastIndex(of: "-") else { return self }
        let suffix = self[index(after: dash)...]
        return suffix.count >= 20 && suffix.allSatisfy(\.isLetter) ? String(self[..<dash]) : self
    }
}
