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
    var isRedirected = false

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

    #if !XBM_READ_ONLY
    /// Shells and agents can redirect xcodebuild directly. The child's own
    /// writable stdout/stderr vnodes are the source; do not scan log folders.
    static func redirected(for job: ProcessIdentity) -> [BuildLog] {
        guard ProcessTable.isLive(job) else { return [] }
        var files: [LogID: BuildLog] = [:]
        for descriptor in [STDOUT_FILENO, STDERR_FILENO] {
            var vnode = vnode_fdinfowithpath()
            let bytes = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(job.pid, descriptor, PROC_PIDFDVNODEPATHINFO, &vnode, bytes) == bytes,
                  vnode.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
            let info = vnode.pvip.vip_vi.vi_stat
            guard info.vst_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
                  info.vst_uid == geteuid(), info.vst_nlink == 1 else { continue }
            let path = withUnsafeBytes(of: &vnode.pvip.vip_path) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard path.hasPrefix("/") else { continue }
            let id = LogID(device: Int32(bitPattern: info.vst_dev), inode: info.vst_ino)
            let created = Date(timeIntervalSince1970: Double(info.vst_birthtime) + Double(info.vst_birthtimensec) / 1e9)
            // Keep possible competing writers even if they opened the file in
            // append mode; they can invalidate another job's claimed log.
            files[id] = BuildLog(id: id, path: path, created: created,
                                 isRedirected: vnode.pfi.fi_openflags & UInt32(O_APPEND) == 0)
        }
        return ProcessTable.isLive(job) ? Array(files.values) : []
    }

    func startsRedirected(with job: ProcessIdentity) -> Bool {
        // The parent opens the redirection just before launching the child.
        // Reject old/reused files rather than interpreting another run's text.
        isRedirected && (-5.0...1.0).contains(created.timeIntervalSince(job.start))
    }
    #endif

    func open() -> FileHandle? {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_dev == id.device, info.st_ino == id.inode, (!isRedirected || info.st_nlink == 1) else {
            Darwin.close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func matches(_ job: BuildProcess) -> Bool {
        #if !XBM_READ_ONLY
        guard isRedirected ? startsRedirected(with: job.id) : startsWith(job.id) else { return false }
        #else
        guard startsWith(job.id) else { return false }
        #endif
        guard let file = open(), let data = try? file.read(upToCount: 32 * 1024),
              data.contains(10) else { return false }
        return Self.matches(commandHeader: String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self), job: job)
    }

    static func matches(commandHeader: String, job: BuildProcess) -> Bool {
        guard !job.matchFields.isEmpty, let marker = commandHeader.range(of: "Command line invocation:\n")
        else { return false }
        guard let end = commandHeader[marker.upperBound...].firstIndex(of: "\n") else { return false }
        let invocation = commandHeader[marker.upperBound..<end]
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

enum BuildStage: String, Decodable, Sendable {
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
    #if !XBM_READ_ONLY
    private(set) var compileTasks = 0
    private(set) var latestCompiledFile: String?
    var clangObserved: Int?
    var clangPlanned: Int?
    var swiftObserved: Int?

    static func tracked(stage: BuildStage?, tasks: Int, latestFile: String?) -> Self {
        var snapshot = Self()
        snapshot.stage = stage
        snapshot.compileTasks = tasks
        snapshot.latestCompiledFile = latestFile
        return snapshot
    }
    #endif

    mutating func consume(_ text: String, reportsSourceFiles: Bool = false) {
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
            #if !XBM_READ_ONLY
            if reportsSourceFiles, let file = CompileHeadline.basename(task, in: line) {
                compileTasks += 1
                latestCompiledFile = file
            }
            #endif
        }
    }
}

#if !XBM_READ_ONLY
/// Only top-level compiler records that actually name a source file are counted.
/// In a Swift batch, the last listed source is representative, not a claim about execution order.
private enum CompileHeadline {
    private static let clangExtensions: Set<String> = ["c", "cc", "cp", "cpp", "cxx", "m", "mm", "s"]

    static func basename(_ tool: Substring, in line: Substring) -> String? {
        switch tool {
        case "CompileC":
            let words = leadingWords(line, limit: 4)
            guard words.count == 4, words[3] == "normal" else { return nil }
            return sourceName(words[2], extensions: clangExtensions)
        case "SwiftCompile", "CompileSwift":
            let end = line.range(of: " (in target '", options: .backwards)?.lowerBound ?? line.endIndex
            let fields = line[..<end].split(separator: " ", maxSplits: 3)
            guard fields.count == 4, fields[1] == "normal" else { return nil }
            let summary = fields[3].replacingOccurrences(of: "\\ ", with: " ")
            guard summary.hasPrefix("Compiling ") else { return nil }
            var last: String?
            for part in String(summary.dropFirst("Compiling ".count)).components(separatedBy: ", ") {
                var path = part.trimmingCharacters(in: .whitespaces)
                if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 {
                    path = String(path.dropFirst().dropLast())
                }
                guard !path.contains(","), let name = sourceName(path, extensions: ["swift"]) else { return nil }
                last = name
            }
            return last
        default:
            return nil
        }
    }

    private static func sourceName(_ path: String, extensions: Set<String>) -> String? {
        guard !path.hasPrefix("-"),
              let last = path.split(separator: "/", omittingEmptySubsequences: false).last,
              let dot = last.lastIndex(of: "."), dot != last.startIndex,
              extensions.contains(last[last.index(after: dot)...].lowercased()),
              !last.contains("\""), !last.contains("\\"),
              !last.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return String(last)
    }

    // This decodes only the first few printed arguments, including Xcode's
    // backslash-escaped spaces. It never interprets or executes a shell command.
    private static func leadingWords(_ line: Substring, limit: Int) -> [String] {
        var words: [String] = []
        var word = ""
        var quote: Character?
        var escaped = false
        for char in line {
            if escaped { word.append(char); escaped = false }
            else if char == "\\" && quote != "'" { escaped = true }
            else if let current = quote {
                if char == current { quote = nil }
                else { word.append(char) }
            } else if char == "\"" || char == "'" { quote = char }
            else if char.isWhitespace {
                if !word.isEmpty { words.append(word); word = "" }
                if words.count == limit { return words }
            } else { word.append(char) }
        }
        if !escaped, quote == nil, !word.isEmpty { words.append(word) }
        return words
    }
}

// Count fixed tokens with bounded memory and retain exactly enough overlap to
// recognize a token split between reads. The input is never executed or copied.
struct BuildTokenCounter: Sendable {
    private let tokens: [Data]
    private var carry: [Data]
    private(set) var counts: [Int]
    private(set) var offset: UInt64 = 0

    init(_ tokens: [String], lineStart: Bool = false) {
        self.tokens = tokens.map { Data($0.utf8) }
        carry = tokens.map { _ in lineStart ? Data([10]) : Data() }
        counts = Array(repeating: 0, count: tokens.count)
    }

    mutating func consume(_ bytes: Data) {
        for i in tokens.indices {
            var data = carry[i]
            let retained = data.count
            data.append(bytes)
            let token = tokens[i]
            var from = data.startIndex
            while let match = data.range(of: token, in: from..<data.endIndex) {
                if match.upperBound > retained { counts[i] += 1 }
                from = match.upperBound
            }
            carry[i] = Data(data.suffix(token.count - 1))
        }
        offset += UInt64(bytes.count)
    }

    mutating func read(_ file: FileHandle, size: UInt64, budget: Int) throws {
        try file.seek(toOffset: offset)
        var remaining = min(UInt64(budget), size - offset)
        while remaining > 0,
              let bytes = try file.read(upToCount: Int(min(remaining, 512 * 1024))), !bytes.isEmpty {
            consume(bytes)
            remaining -= UInt64(bytes.count)
        }
    }
}

private struct CompilePlan: Sendable {
    let path: String
    private var counter = BuildTokenCounter([#""commands":{"#, #""description":"CompileC "#])
    private var stamp: Stamp?
    var done = false
    var total: Int?

    private struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let modified: Int
        let nanos: Int
    }

    static func find(in head: String, job: BuildProcess) -> Self? {
        let pathKey = "Build description path: "
        let signatureKey = "Build description signature: "
        let lines = head.split(separator: "\n")
        let signatures = lines.filter { $0.hasPrefix(signatureKey) }
        let paths = lines.filter { $0.hasPrefix(pathKey) }
        guard signatures.count == 1, paths.count == 1, let signatureLine = signatures.first,
              let pathLine = paths.first else { return nil }
        let signature = String(signatureLine.dropFirst(signatureKey.count))
        let value = String(pathLine.dropFirst(pathKey.count))
        guard signature.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil,
              value.hasPrefix("/"), value.utf8.count <= 4096 else { return nil }
        let folder = URL(fileURLWithPath: value, isDirectory: true).resolvingSymlinksInPath()
        let xcData = folder.deletingLastPathComponent()
        let intermediates = xcData.deletingLastPathComponent()
        let build = intermediates.deletingLastPathComponent()
        let derived = build.deletingLastPathComponent()
        guard folder.lastPathComponent == signature + ".xcbuilddata",
              xcData.lastPathComponent == "XCBuildData", intermediates.lastPathComponent == "Intermediates.noindex",
              build.lastPathComponent == "Build" else { return nil }
        if let custom = job.matchFields["-derivedDataPath"] {
            let customURL: URL
            if custom.hasPrefix("/") {
                customURL = URL(fileURLWithPath: custom, isDirectory: true)
            } else if let cwd = job.workingDirectory {
                customURL = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(custom)
            } else { return nil }
            guard customURL.standardizedFileURL.resolvingSymlinksInPath().path == derived.path else { return nil }
        } else {
            let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Developer/Xcode/DerivedData")
                .resolvingSymlinksInPath().path
            guard derived.deletingLastPathComponent().path == defaultRoot else { return nil }
        }
        return Self(path: folder.appendingPathComponent("manifest.json").path)
    }

    mutating func poll() throws {
        guard !done else { return }
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              (1...384 * 1024 * 1024).contains(Int(info.st_size)) else {
            done = true
            return
        }
        let current = Stamp(device: info.st_dev, inode: info.st_ino, size: Int(info.st_size),
                            modified: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec)
        guard stamp == nil || stamp == current, counter.offset <= UInt64(current.size) else {
            done = true
            return
        }
        stamp = current
        try counter.read(file, size: UInt64(current.size), budget: 24 * 1024 * 1024)
        guard counter.offset == UInt64(current.size) else { return }
        done = true
        // A complete compact manifest must end with the commands object and
        // the outer document. Unsupported formats fail closed.
        try file.seek(toOffset: UInt64(max(0, current.size - 16)))
        let tail = String(decoding: try file.read(upToCount: 16) ?? Data(), as: UTF8.self)
        guard tail.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("}}"),
              counter.counts[0] == 1, counter.counts[1] > 0 else { return }
        total = counter.counts[1]
    }
}
#endif

struct LogCursor: Sendable {
    let log: BuildLog
    private let reportsSourceFiles: Bool
    private(set) var offset: UInt64 = 0
    private(set) var activity = Activity()
    #if !XBM_READ_ONLY
    private(set) var diagnostics = BuildDiagnostics()
    private var job: BuildProcess?
    private var plan: CompilePlan?
    private var headChecked = false
    private var tally = BuildTokenCounter(["\nCompileC ", "\nSwiftCompile ", "\nCompileSwift "], lineStart: true)

    mutating func attachPlanning(to job: BuildProcess) { self.job = job }

    private mutating func pollPlan(_ file: FileHandle, size: UInt64) {
        guard let job, size >= tally.offset else { return }
        if !headChecked {
            do {
                try file.seek(toOffset: 0)
                let head = String(decoding: try file.read(upToCount: Int(min(size, 256 * 1024))) ?? Data(), as: UTF8.self)
                plan = CompilePlan.find(in: head, job: job)
                headChecked = plan != nil || size >= 256 * 1024
            } catch { return }
        }
        do {
            try plan?.poll()
            try tally.read(file, size: size, budget: 24 * 1024 * 1024)
            guard tally.offset == size else { return }
            activity.clangObserved = tally.counts[0]
            activity.swiftObserved = tally.counts[1] + tally.counts[2]
            activity.clangPlanned = plan?.total.flatMap { $0 >= tally.counts[0] ? $0 : nil }
        } catch { /* Ordinary phase and latest-file reading still works. */ }
    }

    #endif

    init(log: BuildLog, reportsSourceFiles: Bool = false) {
        self.log = log
        self.reportsSourceFiles = reportsSourceFiles
    }

    /// Stay near live output even when attaching to a large build; count only observed steps.
    mutating func poll(final: Bool = false) throws {
        guard let file = log.open() else { throw POSIXError(.ENOENT) }
        let size = try file.seekToEnd()
        #if !XBM_READ_ONLY
        if reportsSourceFiles { pollPlan(file, size: size) }
        #endif
        if size < offset { throw POSIXError(.ESTALE) }
        guard size > offset else { return }
        let start = max(offset, size - min(size, 1_048_576))
        try file.seek(toOffset: start)
        guard let data = try file.read(upToCount: Int(size - start)) else { return }
        let complete: Data
        if final, start + UInt64(data.count) == size {
            complete = data // A finished writer need not end the last marker with a newline.
        } else if let end = data.lastIndex(of: 10) {
            complete = data[...end]
        } else { return }
        let lines = start == offset ? complete : complete.drop(while: { $0 != 10 })
        let text = String(decoding: lines, as: UTF8.self)
        activity.consume(text, reportsSourceFiles: reportsSourceFiles)
        #if !XBM_READ_ONLY
        if reportsSourceFiles { diagnostics.consume(text) }
        #endif
        offset = start + UInt64(complete.count)
    }
}
