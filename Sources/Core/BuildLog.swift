import Darwin
import Foundation

struct LogID: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
}

struct BuildLog: Sendable {
    let id: LogID
    let path: String
    let created: Date

    func startsWith(_ job: ProcessIdentity) -> Bool {
        // MCP allocates the name immediately before spawn, then creates the file on first output.
        guard created >= job.start,
              let token = URL(fileURLWithPath: path).lastPathComponent.split(separator: "_").dropLast(2).last
        else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss-SSS'Z'"
        guard let started = formatter.date(from: String(token)) else { return false }
        return abs(started.timeIntervalSince(job.start)) <= 5
    }


    /// The PID in an XcodeBuildMCP log is the writer (node), not the process to stop.
    static func isBuildLog(_ url: URL, writer: pid_t, root: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent == "logs",
              folder.deletingLastPathComponent().deletingLastPathComponent().path == root.path
        else { return false }
        return url.lastPathComponent.range(
            of: #"^(build(?:_run)?|test)_(sim|device|macos)_\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d-\d{3}Z_pid"#
                + String(writer) + #"_[a-f0-9]{8}\.log$"#, options: .regularExpression
        ) != nil
    }

    static func openLogs(writer: pid_t) -> [BuildLog] {
        guard writer > 1 else { return [] }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/XcodeBuildMCP/workspaces")
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = proc_pidinfo(writer, PROC_PIDLISTFDS, 0, nil, 0)
        guard capacity > 0 else { return [] }
        var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(capacity) / stride + 8)
        let bytes = proc_pidinfo(writer, PROC_PIDLISTFDS, 0, &entries, Int32(entries.count * stride))
        guard bytes > 0 else { return [] }
        var logs: [LogID: BuildLog] = [:]
        for fd in entries.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var vnode = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(writer, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, size) == size
            else { continue }
            let path = withUnsafeBytes(of: &vnode.pvip.vip_path) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard path.hasSuffix(".log"),
                  isBuildLog(URL(fileURLWithPath: path), writer: writer, root: root) else { continue }
            let info = vnode.pvip.vip_vi.vi_stat
            let id = LogID(device: Int32(bitPattern: info.vst_dev), inode: info.vst_ino)
            let created = Date(timeIntervalSince1970: Double(info.vst_birthtime) + Double(info.vst_birthtimensec) / 1e9)
            logs[id] = BuildLog(id: id, path: path, created: created)
        }
        return Array(logs.values)
    }

    func open() -> FileHandle? {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_dev == id.device, info.st_ino == id.inode else {
            Darwin.close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func matches(_ job: BuildProcess) -> Bool {
        guard startsWith(job.id), let file = open(), let data = try? file.read(upToCount: 32 * 1024) else { return false }
        return Self.matches(commandHeader: String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self), job: job)
    }

    static func matches(commandHeader: String, job: BuildProcess) -> Bool {
        guard !job.matchFields.isEmpty, let marker = commandHeader.range(of: "Command line invocation:\n")
        else { return false }
        let invocation = commandHeader[marker.upperBound...].prefix { $0 != "\n" }
        // Tokenize Xcode's quoted/escaped names as data. Do not execute a shell command.
        var args: [String] = []
        var part = ""
        var quoted = false
        var escape = false
        for c in invocation {
            if escape { part.append(c); escape = false }
            else if c == "\\" { escape = true }
            else if c == "\"" { quoted.toggle() }
            else if c.isWhitespace && !quoted {
                if !part.isEmpty { args.append(part); part = "" }
            } else { part.append(c) }
        }
        guard !quoted, !escape else { return false }
        if !part.isEmpty { args.append(part) }
        return BuildProcess.commandFields(args) == job.matchFields
    }
}

enum BuildStage: String, Sendable {
    case preparingDependencies = "preparing_dependencies"
    case preparing, compiling
    case processingResources = "processing_resources"
    case runningScript = "running_script"
    case linking, packaging
    case signingAndValidating = "signing_and_validating"
    case testing, succeeded, failed, interrupted
}

struct Activity: Equatable, Sendable {
    var stage: BuildStage?
    var target: String?
    var steps = 0

    mutating func consume(_ text: String) {
        for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("\t") {
            let task = line.prefix(while: { $0 != " " })
            let stage: BuildStage
            switch task {
            case "Resolve", "Fetching", "Updating", "Prepare": stage = .preparingDependencies
            case "ComputePackagePrebuildTargetDependencyGraph", "ComputeTargetDependencyGraph",
                 "GatherProvisioningInputs", "CreateBuildDescription", "CreateBuildOperation",
                 "CreateBuildRequest", "SendProjectDescription", "ExecuteExternalTool": stage = .preparing
            case "CompileC", "CompileSwift", "SwiftCompile", "SwiftEmitModule", "SwiftDriver",
                 "ProcessPCH", "CompileMetalFile", "PrecompileModule", "ScanDependencies": stage = .compiling
            case "CompileAssetCatalog", "CompileAssetCatalogVariant", "CompileStoryboard", "CompileXIB",
                 "ProcessInfoPlistFile", "CpResource", "Copy", "CopySwiftLibs", "LinkAssetCatalog": stage = .processingResources
            case "PhaseScriptExecution": stage = .runningScript
            case "Ld", "Libtool", "CreateUniversalBinary": stage = .linking
            case "GenerateDSYMFile", "Strip", "ExtractAppIntentsMetadata", "Touch": stage = .packaging
            case "CodeSign", "Validate", "ValidateEmbeddedBinary": stage = .signingAndValidating
            case "Testing", "Test": stage = .testing
            case "**":
                if line.hasSuffix(" SUCCEEDED **") { self.stage = .succeeded }
                else if line.hasSuffix(" FAILED **") { self.stage = .failed }
                else if line.hasSuffix(" INTERRUPTED **") { self.stage = .interrupted }
                else { continue }
                target = nil
                continue
            default: continue
            }
            self.stage = stage
            target = nil
            if let start = line.range(of: "(in target '", options: .backwards)?.upperBound,
               let end = line[start...].range(of: "' from project '")?.lowerBound {
                target = String(line[start..<end].prefix(96))
            }
            steps += 1
        }
    }
}

struct LogCursor: Sendable {
    let log: BuildLog
    private(set) var offset: UInt64 = 0
    private(set) var activity = Activity()

    /// Stay near live output even when attaching to a large build; count only observed steps.
    mutating func poll() throws {
        guard let file = log.open() else { throw POSIXError(.ENOENT) }
        let size = try file.seekToEnd()
        if size < offset { throw POSIXError(.ESTALE) }
        guard size > offset else { return }
        let start = max(offset, size - min(size, 1_048_576))
        try file.seek(toOffset: start)
        guard let data = try file.read(upToCount: Int(size - start)),
              let end = data.lastIndex(of: 10) else { return }
        let complete = data[...end]
        let lines = start == offset ? complete : complete.drop(while: { $0 != 10 })
        activity.consume(String(decoding: lines, as: UTF8.self))
        offset = start + UInt64(complete.count)
    }
}
