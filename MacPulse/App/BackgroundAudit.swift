import Foundation

struct LaunchAgentConfiguration: Sendable {
    let file: URL
    let label: String
    let executable: String?
    let pythonTarget: String?
    let triggers: [String]

    init?(file: URL, propertyList: [String: Any]) {
        guard let label = propertyList["Label"] as? String, !label.isEmpty else { return nil }
        self.file = file
        self.label = label
        let argv = propertyList["ProgramArguments"] as? [String] ?? []
        executable = propertyList["Program"] as? String
            ?? propertyList["BundleProgram"] as? String ?? argv.first
        pythonTarget = executable.flatMap {
            PythonInvocation.target(executable: $0, arguments: argv.dropFirst())
        }

        var reasons: [String] = []
        if propertyList["RunAtLoad"] as? Bool == true { reasons.append("When loaded") }
        if propertyList["KeepAlive"] as? Bool == true {
            reasons.append("Keeps running and may restart after quitting")
        } else if let conditions = propertyList["KeepAlive"] as? [String: Any], !conditions.isEmpty {
            reasons.append("Kept alive under configured conditions")
        }
        if let interval = propertyList["StartInterval"] as? Int, interval > 0 {
            reasons.append("Every \(interval) seconds")
        }
        if propertyList["StartCalendarInterval"] != nil { reasons.append("Calendar schedule") }
        if propertyList["WatchPaths"] != nil { reasons.append("Changes to watched paths") }
        if propertyList["QueueDirectories"] != nil { reasons.append("Files in a watched queue") }
        if propertyList["MachServices"] != nil || propertyList["Sockets"] != nil {
            reasons.append("Incoming service requests")
        }
        triggers = reasons
    }
}

enum BackgroundJobState: Equatable, Sendable {
    case running(Int32)
    case waiting
    case plistOnly
    case unavailable

    var title: String {
        switch self {
        case .running: return "Running"
        case .waiting: return "Loaded · idle"
        case .plistOnly: return "Plist only"
        case .unavailable: return "Status unavailable"
        }
    }
}

struct BackgroundJob: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let state: BackgroundJobState
    let configurations: [LaunchAgentConfiguration]

    var pid: Int32? {
        if case let .running(pid) = state { return pid }
        return nil
    }

    func matches(_ query: String) -> Bool {
        if query.isEmpty || label.localizedCaseInsensitiveContains(query) { return true }
        if let pid, String(pid) == query { return true }
        return configurations.contains { config in
            config.executable?.localizedCaseInsensitiveContains(query) == true
                || config.pythonTarget?.localizedCaseInsensitiveContains(query) == true
        }
    }
}

struct BackgroundAudit: Sendable {
    let jobs: [BackgroundJob]
    let sessionAvailable: Bool
    let date: Date
    let beganAt: UInt64

    func includes(_ process: ProcessReading) -> Bool {
        // Reject PID matches for processes created since this scan began.
        process.id.started <= beganAt
    }

    static func capture() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories = [home.appendingPathComponent("Library/LaunchAgents"),
                           URL(fileURLWithPath: "/Library/LaunchAgents")]
        let configurations = directories.flatMap { directory in
            let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            return files.sorted { $0.path < $1.path }.compactMap { file -> LaunchAgentConfiguration? in
                guard file.pathExtension == "plist", let data = try? Data(contentsOf: file),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                        as? [String: Any] else { return nil }
                return LaunchAgentConfiguration(file: file, propertyList: plist)
            }
        }
        let beganAt = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        let session = sessionJobs()
        return BackgroundAudit(jobs: merge(configurations, session: session),
                               sessionAvailable: session != nil, date: Date(), beganAt: beganAt)
    }

    static func merge(_ configurations: [LaunchAgentConfiguration],
                      session: [String: BackgroundJobState]?) -> [BackgroundJob] {
        let byLabel = Dictionary(grouping: configurations, by: \.label)
        let extraLabels = (session ?? [:]).keys.filter {
            !$0.hasPrefix("com.apple.") && !$0.hasPrefix("application.")
        }
        return Set(byLabel.keys).union(extraLabels).sorted().map { label in
            BackgroundJob(label: label,
                          state: session?[label] ?? (session == nil ? .unavailable : .plistOnly),
                          configurations: byLabel[label] ?? [])
        }
    }

    static func parseSession(_ output: String) -> [String: BackgroundJobState]? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.first?.split(separator: "\t") == ["PID", "Status", "Label"] else { return nil }
        var jobs: [String: BackgroundJobState] = [:]
        for line in lines.dropFirst() {
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3 else { continue }
            if fields[0] == "-" {
                jobs[String(fields[2])] = .waiting
            } else if let pid = Int32(fields[0]), pid > 0 {
                jobs[String(fields[2])] = .running(pid)
            }
        }
        return jobs
    }

    private static func sessionJobs() -> [String: BackgroundJobState]? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["list"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return parseSession(String(decoding: data, as: UTF8.self))
        } catch {
            return nil
        }
    }
}
