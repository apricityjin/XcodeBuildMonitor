import Darwin
import Foundation

/// A PID alone can refer to an entirely different job by the time a button is clicked.
struct ProcessIdentity: Hashable, Sendable {
    let pid: pid_t
    let startSeconds: Int
    let startMicroseconds: Int
    let executable: String
    var start: Date {
        Date(timeIntervalSince1970: Double(startSeconds) + Double(startMicroseconds) / 1_000_000)
    }
}

enum BuildAction: String, Sendable {
    case build, archive, test, clean
}

struct BuildProcess: Identifiable, Sendable {
    let id: ProcessIdentity
    let parent: pid_t
    let scheme: String?
    let project: String?
    let configuration: String?
    let matchFields: [String: String]
    let action: BuildAction
    #if !XBM_READ_ONLY
    let historyCommand: String?
    let workingDirectory: String?
    #endif

    var title: String {
        scheme ?? project.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            ?? "xcodebuild"
    }

    init?(id: ProcessIdentity, parent: pid_t, arguments: [String], workingDirectory: String? = nil) {
        let queries: Set<String> = [
            "-list", "-version", "-help", "-usage", "-showsdks", "-showdestinations",
            "-showBuildSettings", "-showBuildSettingsForIndex", "-showTestPlans",
            "-resolvePackageDependencies", "-downloadPlatform", "-downloadAllPlatforms",
            "-exportArchive", "-exportNotarizedApp", "-create-xcframework", "-checkFirstLaunchStatus",
            "-runFirstLaunch", "-license", "-find", "-enumerate-tests"
        ]
        guard id.pid > 1, !arguments.isEmpty, queries.isDisjoint(with: arguments) else { return nil }
        func value(_ key: String) -> String? {
            guard let i = arguments.firstIndex(of: key), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        self.id = id
        self.parent = parent
        #if !XBM_READ_ONLY
        historyCommand = HistoryPrivacy.command(arguments)
        self.workingDirectory = workingDirectory
        #endif
        scheme = value("-scheme") ?? value("-target")
        project = value("-workspace") ?? value("-project")
        configuration = value("-configuration")
        matchFields = Self.commandFields(arguments)
        if arguments.contains("archive") { action = .archive }
        else if arguments.contains(where: { ["test", "test-without-building", "build-for-testing"].contains($0) }) { action = .test }
        else if arguments.contains("clean") && !arguments.contains("build") { action = .clean }
        else { action = .build }
    }

    static func commandFields(_ arguments: [String]) -> [String: String] {
        let flags = ["-scheme", "-target", "-project", "-workspace", "-configuration",
                     "-destination", "-derivedDataPath", "-resultBundlePath"]
        return Dictionary(uniqueKeysWithValues: flags.compactMap { flag -> (String, String)? in
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return (flag, arguments[i + 1])
        })
    }
}

enum ProcessTable {
    static func activeBuilds() throws -> [BuildProcess] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(geteuid())]
        var length = 0
        let stride = MemoryLayout<kinfo_proc>.stride
        for _ in 0..<3 {
            guard sysctl(&mib, 4, nil, &length, nil, 0) == 0 else { throw posixError() }
            var rows = [kinfo_proc](repeating: kinfo_proc(), count: length / stride + 32)
            length = rows.count * stride
            if sysctl(&mib, 4, &rows, &length, nil, 0) == 0 {
                return rows.prefix(length / stride).compactMap { row in
                    var name = row.kp_proc.p_comm
                    guard withUnsafeBytes(of: &name, {
                        $0.prefix(while: { $0 != 0 }).elementsEqual("xcodebuild".utf8)
                    }) else { return nil }
                    return build(pid: row.kp_proc.p_pid)
                }.sorted { $0.id.start < $1.id.start }
            }
            if errno != ENOMEM { throw posixError() }
        }
        throw POSIXError(.ENOMEM)
    }

    private static func currentProcess(pid: pid_t) -> proc_bsdinfo? {
        guard pid > 1 else { return nil }
        var proc = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &proc, bytes) == bytes,
              proc.pbi_uid == geteuid(), proc.pbi_ruid == getuid(), proc.pbi_status != SZOMB,
              proc.pbi_start_tvsec > 0 else { return nil }
        return proc
    }

    private static func build(pid: pid_t) -> BuildProcess? {
        guard let proc = currentProcess(pid: pid) else { return nil }
        guard let executable = executablePath(pid: pid),
              executable.hasSuffix("/Contents/Developer/usr/bin/xcodebuild")
                || executable == "/Library/Developer/CommandLineTools/usr/bin/xcodebuild"
                || executable == "/usr/bin/xcodebuild" else { return nil }
        let id = ProcessIdentity(pid: pid, startSeconds: Int(proc.pbi_start_tvsec),
                                 startMicroseconds: Int(proc.pbi_start_tvusec), executable: executable)
        guard let arguments = arguments(pid: pid) else { return nil }
        #if XBM_READ_ONLY
        return BuildProcess(id: id, parent: pid_t(proc.pbi_ppid), arguments: arguments)
        #else
        let directory = workingDirectory(pid: pid)
        guard let live = currentProcess(pid: pid), live.pbi_start_tvsec == id.startSeconds,
              live.pbi_start_tvusec == id.startMicroseconds else { return nil }
        return BuildProcess(id: id, parent: pid_t(proc.pbi_ppid), arguments: arguments, workingDirectory: directory)
        #endif
    }

    private static func executablePath(pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &path, UInt32(path.count))
        guard count > 0 else { return nil }
        return String(decoding: path.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func arguments(pid: pid_t) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = Int(sysconf(_SC_ARG_MAX))
        guard length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > 4 else { return nil }
        // Kernel buffer: argc, executable path, padding, argc NUL-terminated arguments.
        // Stop at argc; never parse or retain the environment that follows.
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc < length else { return nil }
        var rest = buffer[4..<length].drop(while: { $0 != 0 }).drop(while: { $0 == 0 })
        var argv: [String] = []
        for _ in 0..<argc {
            guard let end = rest.firstIndex(of: 0) else { return nil }
            argv.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = rest[(end + 1)...]
        }
        return argv
    }

    #if !XBM_READ_ONLY
    static func isLive(_ id: ProcessIdentity) -> Bool {
        guard let live = currentProcess(pid: id.pid), live.pbi_start_tvsec == id.startSeconds,
              live.pbi_start_tvusec == id.startMicroseconds else { return false }
        return executablePath(pid: id.pid) == id.executable
    }

    private static func workingDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return path.hasPrefix("/") ? path : nil
    }

    static func interrupt(_ id: ProcessIdentity) throws {
        // SIGINT is the CLI's Ctrl-C. Never signal the shell, node, a group or a build service.
        guard id.pid > 1, build(pid: id.pid)?.id == id,
              let live = currentProcess(pid: id.pid), live.pbi_start_tvsec == id.startSeconds,
              live.pbi_start_tvusec == id.startMicroseconds else { throw POSIXError(.ESRCH) }
        guard Darwin.kill(id.pid, SIGINT) == 0 else { throw posixError() }
    }
    #endif

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
