import Darwin
import Foundation

enum PythonInvocation {
    static func isInterpreter(_ executable: String) -> Bool {
        let name = (executable as NSString).lastPathComponent.lowercased()
        guard name.hasPrefix("python") else { return false }
        let version = name.dropFirst("python".count)
        return version.isEmpty || (version.first?.isASCII == true && version.first?.isNumber == true
            && version.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") })
    }

    static func target(executable: String, arguments: ArraySlice<String>) -> String? {
        guard isInterpreter(executable) else { return nil }
        var remaining = arguments
        while let arg = remaining.popFirst() {
            switch arg {
            case "--": return remaining.first
            case "-": return "Standard input"
            case "-W", "-X", "--check-hash-based-pycs":
                guard remaining.popFirst() != nil else { return nil }
            default:
                if arg.hasPrefix("-m") {
                    return arg == "-m" ? remaining.first : String(arg.dropFirst(2))
                }
                if arg.hasPrefix("-c") { return "Inline Python code" }
                if !arg.hasPrefix("-") { return arg }
            }
        }
        return nil
    }

    static func liveTarget(process: ProcessIdentity, executable: String) -> String? {
        guard isInterpreter(executable), isCurrentUserProcess(process) else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, process.pid]
        var capacity: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.argmax", &capacity, &size, nil, 0) == 0, capacity > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(capacity))
        var length = buffer.count
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &length, nil, 0) }
        guard result == 0, length <= buffer.count, isCurrentUserProcess(process) else { return nil }
        return decodeTarget(buffer.prefix(length), executable: executable)
    }

    static func decodeTarget(_ bytes: ArraySlice<UInt8>, executable: String) -> String? {
        // The kernel returns argc, the executable path, NUL padding, then argv.
        // Read at most argc strings. Environment variables follow and are never decoded.
        let headerSize = MemoryLayout<Int32>.size
        guard bytes.count > headerSize else { return nil }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 1, count <= bytes.count,
              let pathEnd = bytes.dropFirst(headerSize).firstIndex(of: 0) else { return nil }
        var argvBytes = bytes[(pathEnd + 1)...].drop(while: { $0 == 0 })
        guard let firstEnd = argvBytes.firstIndex(of: 0),
              isInterpreter(String(decoding: argvBytes[..<firstEnd], as: UTF8.self)) else { return nil }
        argvBytes = argvBytes[(firstEnd + 1)...]
        var argv: [String] = []
        for _ in 1..<count {
            guard let end = argvBytes.firstIndex(of: 0) else { return nil }
            argv.append(String(decoding: argvBytes[..<end], as: UTF8.self))
            argvBytes = argvBytes[(end + 1)...]
        }
        return target(executable: executable, arguments: argv[...])
    }

    private static func isCurrentUserProcess(_ process: ProcessIdentity) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(process.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid() else { return false }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec == process.started
    }
}
