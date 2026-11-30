import Darwin
import Foundation

/// A measured file or folder. Sizes are allocated bytes on disk (like `du`), so sparse files and
/// cloud-only (dataless) items count only the space they occupy on this Mac.
struct StorageEntry: Sendable, Identifiable {
    let path: String
    let isDirectory: Bool
    var size: UInt64 = 0
    /// Newest modification time found anywhere inside (for a file, its own).
    var modified: Date?
    var fileCount = 0
    /// Items of at least `StorageScanner.keepItemMinimum`, largest first. Only folders of at least
    /// `keepChildrenMinimum` keep their items; the rest are folded into `smallerSize`.
    var children: [StorageEntry] = []
    var smallerSize: UInt64 = 0
    var smallerCount = 0
    /// Folders or files inside that could not be read (protected by macOS privacy controls or permissions).
    var unreadable = 0
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    /// The measured entry at `target`, if it is this entry or a retained descendant.
    func entry(at target: String) -> StorageEntry? {
        if target == path { return self }
        guard target.hasPrefix(path == "/" ? "/" : path + "/") else { return nil }
        for child in children {
            if let found = child.entry(at: target) { return found }
        }
        return nil
    }
}

extension StorageEntry {
    /// A copy with the descendant at `target` replaced (or removed when nil), with ancestor sizes adjusted.
    /// Targets that were not retained (folded into smaller items) leave the entry unchanged.
    func replacing(_ target: String, with replacement: StorageEntry?) -> StorageEntry {
        guard target.hasPrefix(path == "/" ? "/" : path + "/") else { return self }
        guard let index = children.firstIndex(where: { $0.path == target || target.hasPrefix($0.path + "/") }) else { return self }
        let old = children[index]
        let updated = old.path == target ? replacement : old.replacing(target, with: replacement)
        var copy = self
        copy.size = copy.size - min(copy.size, old.size) + (updated?.size ?? 0)
        copy.fileCount = max(0, copy.fileCount - old.fileCount + (updated?.fileCount ?? 0))
        if let updated { copy.children[index] = updated } else { copy.children.remove(at: index) }
        copy.children.sort { $0.size > $1.size }
        return copy
    }
}

struct StorageFile: Sendable, Identifiable, Hashable {
    let path: String
    /// Allocated bytes on disk.
    let size: UInt64
    /// Byte length of the content, used to compare possible duplicates.
    let length: UInt64
    let modified: Date
    let device: Int32
    let inode: UInt64
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var pathExtension: String { (path as NSString).pathExtension.lowercased() }
}

/// Rebuildable folders that live inside projects.
enum ProjectArtifactKind: String, Sendable, CaseIterable {
    case nodeModules, pythonEnvironment, xcodeBuild, testResults, swiftBuild, pods, rustTarget, gradleBuild

    var title: String {
        switch self {
        case .nodeModules: return "node_modules"
        case .pythonEnvironment: return "Python virtual environment"
        case .xcodeBuild: return "Xcode DerivedData"
        case .testResults: return "Xcode test results (.xcresult)"
        case .swiftBuild: return "Swift package build (.build)"
        case .pods: return "CocoaPods Pods"
        case .rustTarget: return "Rust target"
        case .gradleBuild: return "Gradle build"
        }
    }

    /// How the folder comes back when it is needed again.
    var restore: String {
        switch self {
        case .nodeModules: return "npm, pnpm, or yarn install"
        case .pythonEnvironment: return "recreate the environment and reinstall requirements"
        case .xcodeBuild, .swiftBuild, .rustTarget, .gradleBuild: return "the next build"
        case .testResults: return "the next test run (keep bundles you cite as evidence)"
        case .pods: return "pod install"
        }
    }
}

struct ProjectArtifact: Sendable, Identifiable {
    let path: String
    let kind: ProjectArtifactKind
    let size: UInt64
    let modified: Date?
    var id: String { path }
    /// The folder that owns the artifact, e.g. the project folder for `node_modules` or `build/DerivedData-mac`.
    var project: String {
        var folder = (path as NSString).deletingLastPathComponent
        while ["build", ".build", "Build", "DerivedData"].contains((folder as NSString).lastPathComponent) {
            folder = (folder as NSString).deletingLastPathComponent
        }
        return folder
    }
    var name: String { (path as NSString).lastPathComponent }
}

struct StorageReport: Sendable {
    let date: Date
    let duration: TimeInterval
    let home: String
    let roots: [StorageEntry]
    let largeFiles: [StorageFile]
    let installers: [StorageFile]
    let duplicateCandidates: [StorageFile]
    let artifacts: [ProjectArtifact]
    /// Folders macOS would not let Mac Pulse read, outermost first.
    let protectedPaths: [String]
    let fileCount: Int

    var measured: UInt64 { roots.reduce(0) { $0 + $1.size } }

    func entry(at path: String) -> StorageEntry? {
        for root in roots { if let found = root.entry(at: path) { return found } }
        return nil
    }

    func size(at path: String) -> UInt64 { entry(at: path)?.size ?? 0 }

    /// A file in your own folders: inside home, outside Library, and not in any hidden folder (such as .git).
    func isUserFile(_ path: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let relative = path.dropFirst(home.count + 1)
        return !relative.hasPrefix("Library/") && !relative.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// The report after cleanup: rescanned folders replace their old measurements and removed items disappear.
    func updating(rescanned: [StorageEntry], removed: [String]) -> StorageReport {
        func isRemoved(_ path: String) -> Bool { removed.contains { path == $0 || path.hasPrefix($0 + "/") } }
        var roots = self.roots
        for entry in rescanned {
            roots = roots.map { $0.path == entry.path ? entry : $0.replacing(entry.path, with: entry) }
        }
        for path in removed {
            roots = roots.map { $0.replacing(path, with: nil) }
        }
        return StorageReport(date: date, duration: duration, home: home, roots: roots,
                             largeFiles: largeFiles.filter { !isRemoved($0.path) },
                             installers: installers.filter { !isRemoved($0.path) },
                             duplicateCandidates: duplicateCandidates.filter { !isRemoved($0.path) },
                             artifacts: artifacts.filter { !isRemoved($0.path) },
                             protectedPaths: protectedPaths, fileCount: fileCount)
    }

    func isProtected(_ path: String) -> Bool {
        protectedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}

struct ScanContext: OptionSet, Sendable {
    let rawValue: Int
    static let home = ScanContext(rawValue: 1)
    static let library = ScanContext(rawValue: 2)
    static let hidden = ScanContext(rawValue: 4)
    static let package = ScanContext(rawValue: 8)
    static let artifact = ScanContext(rawValue: 16)
    /// Inside the home folder, outside Library and hidden folders: documents, downloads, projects.
    static let userFiles = ScanContext(rawValue: 32)

    /// Where a file can be judged on its own (not part of an app bundle, library, or rebuildable folder).
    var isLooseUserFile: Bool { contains(.userFiles) && isDisjoint(with: [.hidden, .package, .artifact]) }
}

struct ScanProgress: Sendable {
    var files = 0
    var bytes: UInt64 = 0
    /// Top-level folders still being measured. A folder that stays here may be waiting for a macOS privacy prompt.
    var active: [String] = []
}

/// Measures disk use without changing anything. Reads only file metadata (lstat), never file contents,
/// and does not descend into cloud placeholders, so scanning never downloads iCloud or File Provider data.
final class StorageScanner: @unchecked Sendable {
    static let keepItemMinimum: UInt64 = 1_000_000
    static let keepChildrenMinimum: UInt64 = 10_000_000
    static let maxChildren = 200
    static let largeFileMinimum: UInt64 = 100_000_000
    static let duplicateMinimum: UInt64 = 20_000_000
    static let installerMinimum: UInt64 = 5_000_000
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso", "ipsw"]
    static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band",
        "xcarchive", "framework", "bundle", "plugin", "appex", "kext", "pvm", "utm", "vmwarevm", "sparsebundle",
        "dsym", "xcodeproj", "xcworkspace", "playground", "docset", "rtfd", "pages", "numbers", "key", "lrlibrary",
        "aplibrary", "simruntime", "xcresult",
    ]

    /// Levels below each root that are measured in parallel before switching to a sequential walk.
    /// 0 walks each root sequentially, which is slower but far cheaper for background measurements.
    private let splitDepth: Int
    private let home: String
    private let onProgress: @Sendable (ScanProgress) -> Void
    private let lock = NSLock()
    private var progress = ScanProgress()
    private var lastReport = Date.distantPast
    private var hardLinks = Set<FileKey>()
    private var largeFiles: [StorageFile] = []
    private var installers: [StorageFile] = []
    private var duplicateCandidates: [StorageFile] = []
    private var artifacts: [ProjectArtifact] = []
    private var protectedPaths: [String] = []
    private var active = Set<String>()

    private struct FileKey: Hashable {
        let device: Int32
        let inode: UInt64
    }

    init(home: String = NSHomeDirectory(), parallel: Bool = true, onProgress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) {
        self.home = home
        splitDepth = parallel ? 4 : 0
        self.onProgress = onProgress
    }

    /// Writable areas that macOS counts as apps, documents, or System Data. The sealed system volume is not listed.
    static func defaultRoots(home: String = NSHomeDirectory()) -> [String] {
        var roots = [home, "/Applications", "/Library", "/Users/Shared", "/private/var/vm", "/private/var/log",
                     "/opt/homebrew", "/usr/local", "/System/Library/AssetsV2"]
        if let temp = userTemporaryRoot { roots.append(temp) }
        return roots.filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// The per-user folder in /private/var/folders that holds temporary items and caches.
    static var userTemporaryRoot: String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_DIR, &buffer, buffer.count) > 0 else { return nil }
        let resolved = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        let parent = (resolved as NSString).deletingLastPathComponent
        return parent.hasPrefix("/private/var/folders/") ? parent : nil
    }

    func scan(roots: [String]) async -> StorageReport {
        let start = Date()
        let measured = await withTaskGroup(of: (Int, StorageEntry?).self) { group in
            var results = [StorageEntry?](repeating: nil, count: roots.count)
            if splitDepth == 0 {
                for (index, root) in roots.enumerated() { results[index] = await measureRoot(root) }
                return results.compactMap { $0 }
            }
            for (index, root) in roots.enumerated() {
                group.addTask { (index, await self.measureRoot(root)) }
            }
            for await (index, entry) in group { results[index] = entry }
            return results.compactMap { $0 }
        }
        return makeReport(roots: measured, start: start)
    }

    private func makeReport(roots measured: [StorageEntry], start: Date) -> StorageReport {
        lock.lock()
        defer { lock.unlock() }
        onProgress(progress)
        let outermost = protectedPaths.sorted().reduce(into: [String]()) { kept, path in
            if !kept.contains(where: { path.hasPrefix($0 + "/") }) { kept.append(path) }
        }
        return StorageReport(date: Date(), duration: Date().timeIntervalSince(start), home: home, roots: measured,
                             largeFiles: largeFiles.sorted { $0.size > $1.size },
                             installers: installers.sorted { $0.size > $1.size },
                             duplicateCandidates: duplicateCandidates,
                             artifacts: artifacts.sorted { $0.size > $1.size },
                             protectedPaths: outermost, fileCount: progress.files)
    }

    // MARK: Walking

    private final class Frame {
        let path: String
        let level: Int
        let context: ScanContext
        let artifact: ProjectArtifactKind?
        var size: UInt64 = 0
        var modified: TimeInterval = 0
        var files = 0
        var children: [StorageEntry] = []
        var smallerSize: UInt64 = 0
        var smallerCount = 0
        var unreadable = 0

        init(path: String, level: Int, context: ScanContext, artifact: ProjectArtifactKind?) {
            self.path = path
            self.level = level
            self.context = context
            self.artifact = artifact
        }

        func add(_ entry: StorageEntry) {
            size += entry.size
            files += entry.fileCount
            unreadable += entry.unreadable
            if let date = entry.modified?.timeIntervalSince1970 { modified = max(modified, date) }
            if entry.size >= StorageScanner.keepItemMinimum {
                children.append(entry)
            } else {
                smallerSize += entry.size
                smallerCount += 1
            }
        }
    }

    private func measureRoot(_ root: String) async -> StorageEntry? {
        var st = stat()
        guard lstat(root, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let context: ScanContext = root == home ? .home : []
        let frame = Frame(path: root, level: 0, context: context, artifact: nil)
        frame.size = UInt64(max(0, st.st_blocks)) * 512
        return await measure(frame, device: st.st_dev, depth: 0)
    }

    /// Lists a folder and measures its subfolders concurrently, down to `splitDepth`.
    private func measure(_ frame: Frame, device: Int32, depth: Int) async -> StorageEntry {
        if depth == 1 { setActive(frame.path, true) }
        defer { if depth == 1 { setActive(frame.path, false) } }
        if depth >= splitDepth || !frame.context.isDisjoint(with: [.package, .artifact]) || Task.isCancelled {
            return walk(frame, device: device)
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: frame.path) else {
            markUnreadable(frame.path)
            frame.unreadable += 1
            return finish(frame, keepChildren: depth == 0)
        }
        var pending = ScanProgress()
        await withTaskGroup(of: StorageEntry.self) { group in
            for name in names {
                let path = frame.path == "/" ? "/" + name : frame.path + "/" + name
                var st = stat()
                guard lstat(path, &st) == 0 else {
                    frame.unreadable += 1
                    continue
                }
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    guard st.st_dev == device else { continue }
                    let child = makeFrame(path: path, name: name, level: frame.level + 1, parent: frame)
                    child.size = UInt64(max(0, st.st_blocks)) * 512
                    if Int32(bitPattern: st.st_flags) & SF_DATALESS != 0 {
                        frame.add(finish(child))
                    } else {
                        group.addTask { await self.measure(child, device: device, depth: depth + 1) }
                    }
                } else {
                    addFile(st, path: { path }, to: frame, pending: &pending)
                }
            }
            for await entry in group { frame.add(entry) }
        }
        flush(&pending, force: true)
        return finish(frame, keepChildren: depth == 0)
    }

    /// Sequential post-order walk using fts, the traversal `du` uses.
    private func walk(_ root: Frame, device: Int32) -> StorageEntry {
        guard let cPath = strdup(root.path) else { return finish(root) }
        defer { free(cPath) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            root.unreadable += 1
            return finish(root)
        }
        defer { fts_close(fts) }
        var stack: [Frame] = []
        var result: StorageEntry?
        var pending = ScanProgress()
        var visited = 0

        func complete(_ entry: StorageEntry) {
            if let parent = stack.last { parent.add(entry) } else { result = entry }
        }

        while let item = fts_read(fts) {
            visited += 1
            if visited % 2048 == 0 {
                flush(&pending)
                if Task.isCancelled { break }
            }
            let entry = item.pointee
            let level = Int(entry.fts_level)
            switch Int32(entry.fts_info) {
            case FTS_D:
                if level == 0 {
                    stack.append(root)
                    continue
                }
                guard let parent = stack.last else { continue }
                let path = String(cString: entry.fts_path)
                let child = makeFrame(path: path, name: (path as NSString).lastPathComponent,
                                      level: root.level + level, parent: parent)
                if let st = entry.fts_statp?.pointee {
                    child.size = UInt64(max(0, st.st_blocks)) * 512
                    if Int32(bitPattern: st.st_flags) & SF_DATALESS != 0 { fts_set(fts, item, Int32(FTS_SKIP)) }
                }
                stack.append(child)
            case FTS_DP:
                guard let frame = stack.last, frame.level == root.level + level else { continue }
                stack.removeLast()
                complete(finish(frame))
            case FTS_DNR:
                let path = String(cString: entry.fts_path)
                markUnreadable(path)
                if level == 0 {
                    root.unreadable += 1
                    result = finish(root)
                } else {
                    stack.last?.unreadable += 1
                }
            case FTS_NS, FTS_ERR:
                stack.last?.unreadable += 1
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let frame = stack.last, let st = entry.fts_statp?.pointee else { continue }
                addFile(st, path: { String(cString: entry.fts_path) }, to: frame, pending: &pending)
            default:
                continue
            }
        }
        flush(&pending, force: true)
        // A cancelled walk can leave frames open; fold them up so partial sizes stay consistent.
        while let frame = stack.popLast() {
            if let parent = stack.last { parent.add(finish(frame)) } else { result = finish(frame) }
        }
        return result ?? finish(root)
    }

    private func makeFrame(path: String, name: String, level: Int, parent: Frame) -> Frame {
        var context = parent.context
        if parent.level == 0 && parent.context.contains(.home) {
            if name == "Library" {
                context.insert(.library)
            } else if !name.hasPrefix(".") {
                context.insert(.userFiles)
            }
        }
        if name.hasPrefix(".") { context.insert(.hidden) }
        let ext = (name as NSString).pathExtension.lowercased()
        if Self.packageExtensions.contains(ext) { context.insert(.package) }
        var artifact: ProjectArtifactKind?
        if context.contains(.userFiles), !context.contains(.artifact) {
            artifact = Self.artifactKind(name: name, path: path, parent: parent.path)
            if artifact != nil { context.insert(.artifact) }
        }
        return Frame(path: path, level: level, context: context, artifact: artifact)
    }

    static func artifactKind(name: String, path: String, parent: String,
                             exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ProjectArtifactKind? {
        switch name {
        case "node_modules": return .nodeModules
        case ".venv", "venv", "env": return exists(path + "/pyvenv.cfg") ? .pythonEnvironment : nil
        case ".build": return exists(parent + "/Package.swift") ? .swiftBuild : nil
        case "Pods": return exists(parent + "/Podfile") ? .pods : nil
        case "target": return exists(parent + "/Cargo.toml") ? .rustTarget : nil
        case "build":
            return exists(parent + "/build.gradle") || exists(parent + "/build.gradle.kts") ? .gradleBuild : nil
        default:
            if name == "DerivedData" || name.hasPrefix("DerivedData-") { return .xcodeBuild }
            if (name as NSString).pathExtension.lowercased() == "xcresult" { return .testResults }
            return nil
        }
    }

    private func addFile(_ st: stat, path: () -> String, to frame: Frame, pending: inout ScanProgress) {
        var size = UInt64(max(0, st.st_blocks)) * 512
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        if isRegular && st.st_nlink > 1 {
            // Count each hard-linked file once, wherever it is first found.
            lock.lock()
            let inserted = hardLinks.insert(FileKey(device: st.st_dev, inode: st.st_ino)).inserted
            lock.unlock()
            if !inserted { size = 0 }
        }
        let modified = TimeInterval(st.st_mtimespec.tv_sec)
        frame.size += size
        frame.files += 1
        frame.modified = max(frame.modified, modified)
        pending.files += 1
        pending.bytes += size
        guard size >= Self.keepItemMinimum || (isRegular && size >= Self.installerMinimum) else {
            frame.smallerSize += size
            frame.smallerCount += 1
            return
        }
        let filePath = path()
        let date = Date(timeIntervalSince1970: modified)
        frame.children.append(StorageEntry(path: filePath, isDirectory: false, size: size, modified: date, fileCount: 1))
        guard isRegular else { return }
        let file = StorageFile(path: filePath, size: size, length: UInt64(max(0, st.st_size)), modified: date,
                               device: st.st_dev, inode: st.st_ino)
        let context = frame.context
        let isInstaller = size >= Self.installerMinimum && context.isLooseUserFile
            && Self.installerExtensions.contains(file.pathExtension)
        let isLarge = size >= Self.largeFileMinimum && context.isDisjoint(with: [.package, .artifact])
        let isCandidate = size >= Self.duplicateMinimum && context.isLooseUserFile
        guard isInstaller || isLarge || isCandidate else { return }
        lock.lock()
        if isInstaller { installers.append(file) }
        if isLarge { largeFiles.append(file) }
        if isCandidate { duplicateCandidates.append(file) }
        lock.unlock()
    }

    private func finish(_ frame: Frame, keepChildren: Bool = false) -> StorageEntry {
        var children = frame.children.sorted { $0.size > $1.size }
        var smallerSize = frame.smallerSize
        var smallerCount = frame.smallerCount
        let limit = frame.size >= Self.keepChildrenMinimum || keepChildren ? Self.maxChildren : 0
        if children.count > limit {
            for child in children[limit...] {
                smallerSize += child.size
                smallerCount += 1
            }
            children.removeSubrange(limit...)
        }
        let entry = StorageEntry(path: frame.path, isDirectory: true, size: frame.size,
                                 modified: frame.modified > 0 ? Date(timeIntervalSince1970: frame.modified) : nil,
                                 fileCount: frame.files, children: children, smallerSize: smallerSize,
                                 smallerCount: smallerCount, unreadable: frame.unreadable)
        if let kind = frame.artifact {
            let artifact = ProjectArtifact(path: frame.path, kind: kind, size: frame.size, modified: entry.modified)
            lock.lock()
            artifacts.append(artifact)
            lock.unlock()
        }
        return entry
    }

    private func setActive(_ path: String, _ isActive: Bool) {
        lock.lock()
        if isActive { active.insert(path) } else { active.remove(path) }
        lock.unlock()
    }

    private func markUnreadable(_ path: String) {
        lock.lock()
        protectedPaths.append(path)
        lock.unlock()
    }

    private func flush(_ pending: inout ScanProgress, force: Bool = false) {
        guard pending.files > 0 || force else { return }
        lock.lock()
        progress.files += pending.files
        progress.bytes += pending.bytes
        progress.active = active.sorted()
        let now = Date()
        let snapshot: ScanProgress? = force || now.timeIntervalSince(lastReport) > 0.25 ? progress : nil
        if snapshot != nil { lastReport = now }
        lock.unlock()
        pending = ScanProgress()
        if let snapshot { onProgress(snapshot) }
    }
}
