#if !XBM_READ_ONLY
import CryptoKit
import Darwin
import Foundation

enum BuildHistoryResult: String, Codable, Sendable {
    case succeeded, failed, unknown, stopped
}

struct BuildHistoryRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let projectName: String
    let projectKey: String
    let command: String?
    let startedAt: Date
    let duration: TimeInterval
    let result: BuildHistoryResult
    let errors: [String]
    var variant: String? = nil
}

struct BuildHistorySnapshot: Equatable, Sendable {
    var records: [BuildHistoryRecord] = []
    var projectGroups: [String: String] = [:]
    var storageFailed = false
}

// Only retain a printable, quoted argv. The kernel environment and raw log are not history.
enum HistoryPrivacy {
    private static let unquoted = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
    private static let sensitive = #"(?i)(?:password|passwd|passphrase|secret|credentials?|token|auth[_-]?key|api[_-]?key|private[_-]?key|access[_-]?key|authorization|auth(?:entication)?Key(?:Path|ID|IssuerID))(?=$|[\s=:])|://[^\s/]+@|\bbearer\s+\S|(?:github_pat_|gh[pousr]_|xox[baprs]-)\w+"#

    static func safe(_ value: String) -> Bool {
        !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && value.range(of: sensitive, options: .regularExpression) == nil
    }

    static func command(_ arguments: [String]) -> String? {
        guard let executable = arguments.first, executable == "xcodebuild" || executable.hasSuffix("/xcodebuild"),
              safe(executable), arguments.reduce(0, { $0 + $1.utf8.count + 1 }) <= 65_536 else { return nil }
        var redactNext = false
        return arguments.map { value in
            if redactNext {
                redactNext = false
                return "'[redacted]'"
            }
            if !safe(value) {
                redactNext = value.hasPrefix("-") && !value.contains("=")
                return "'[redacted]'"
            }
            if !value.isEmpty, value.rangeOfCharacter(from: unquoted.inverted) == nil { return value }
            return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }
}

struct BuildDiagnostics: Sendable {
    private var terminal: String?
    private(set) var errors: [String] = []

    mutating func consume(_ text: String) {
        for raw in text.split(whereSeparator: \.isNewline) {
            guard raw.hasPrefix("** ") || raw.contains("error:") || raw.contains("\u{1B}") else { continue }
            var line = String(raw)
            if line.contains("\u{1B}") {
                line = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            }
            if line.hasPrefix("** "), line.hasSuffix(" **"), line.utf8.count < 64 {
                terminal = line
                continue
            }
            // Skip source excerpts (including Swift's backtick caret), notes and warnings.
            line = line.trimmingCharacters(in: .whitespaces)
            guard errors.count < 40, let error = line.range(of: "error:"),
                  error.upperBound < line.endIndex else { continue }
            let prefix = line[..<error.lowerBound]
            guard prefix.isEmpty || prefix == "fatal " || prefix.hasSuffix(": ") || prefix.hasSuffix(": fatal "),
                  !prefix.contains("|"), !prefix.contains("\u{60}"), !prefix.contains("note:"),
                  !prefix.contains("warning:"), !prefix.contains("remark:") else { continue }
            let message = HistoryPrivacy.safe(line)
                ? String(decoding: line.utf8.prefix(2_048), as: UTF8.self) : "error: [redacted]"
            if !errors.contains(message) { errors.append(message) }
        }
    }

    func result(for action: BuildAction) -> BuildHistoryResult {
        // A successful CLEAN preceding BUILD (or BUILD preceding TEST) isn't a successful job.
        let verbs: [String] = switch action {
        case .build: ["BUILD"]
        case .archive: ["ARCHIVE"]
        case .test: ["TEST", "TEST BUILD", "TEST EXECUTE"]
        case .clean: ["CLEAN"]
        }
        for verb in verbs {
            switch terminal {
            case "** \(verb) SUCCEEDED **": return .succeeded
            case "** \(verb) FAILED **": return .failed
            case "** \(verb) INTERRUPTED **", "** \(verb) CANCELLED **": return .stopped
            default: break
            }
        }
        return .unknown
    }
}

// All state, parsing and persistence are confined to BuildScanner, never the main actor.
struct BuildHistory {
    private struct Run {
        let process: BuildProcess
        var endedAt: Date?
        var exit: BuildHistoryResult?
    }

    private let store: BuildHistoryStore
    private var runs: [ProcessIdentity: Run] = [:]
    private var pending: [BuildHistoryRecord] = []
    private var trackedPending: Set<UUID> = []
    private var loaded = false
    private(set) var snapshot = BuildHistorySnapshot()

    init(directory: URL) {
        store = BuildHistoryStore(directory: directory)
    }

    /// Keep the matched cursor for one extra poll: the MCP writer can flush after xcodebuild exits.
    mutating func observe(_ jobs: [BuildProcess], cursors: [ProcessIdentity: LogCursor],
                          now: Date, exits: [ProcessIdentity: BuildHistoryResult] = [:],
                          tracked: [TrackedBuildSession] = []) -> Set<ProcessIdentity> {
        // An authoritative session can appear after the first legacy sample.
        // Discard that provisional legacy observation before writing history.
        let byPID = Dictionary(grouping: tracked, by: \.pid)
        func hasTrackedRun(_ job: BuildProcess) -> Bool {
            TrackedBuildSession.uniqueMatch(job, in: byPID[job.id.pid] ?? []) != nil
        }
        runs = runs.filter { !hasTrackedRun($0.value.process) }
        let jobs = jobs.filter { !hasTrackedRun($0) }
        trackedPending.formUnion(tracked.filter { $0.result != nil || $0.abandoned(by: now) }.map(\.id))
        let live = Set(jobs.map(\.id))
        for job in jobs {
            if runs[job.id] == nil { runs[job.id] = Run(process: job) }
            else { runs[job.id]?.endedAt = nil }
        }
        for (id, result) in exits { runs[id]?.exit = result }
        var finished = false
        for (id, run) in runs where !live.contains(id) {
            guard let end = run.endedAt else {
                runs[id]?.endedAt = now
                continue
            }
            guard now.timeIntervalSince(end) >= 1 else { continue }
            var cursor = cursors[id]
            do { try cursor?.poll(final: true) } catch { cursor = nil }
            pending.append(Self.record(for: run.process, endedAt: end, diagnostics: cursor?.diagnostics, exit: run.exit))
            runs[id] = nil
            finished = true
        }
        if !loaded || finished || !trackedPending.isEmpty { synchronize() }
        return Set(runs.keys)
    }

    mutating func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        synchronize(deleting: ids)
    }

    private mutating func synchronize(deleting ids: Set<UUID> = []) {
        loaded = true
        let finishedKeys = Set(pending.map(\.projectKey))
        do {
            snapshot.records = try store.update(adding: pending, deleting: ids, importing: trackedPending)
            snapshot.storageFailed = false
            pending.removeAll()
            trackedPending.removeAll()
        } catch {
            // Retry a background save on the next poll, but do not defer a failed user deletion.
            if ids.isEmpty, (error as? POSIXError)?.code == .EAGAIN { loaded = false }
            // Keep the last good view and retry unsaved records on the next change.
            var known = Set(snapshot.records.map(\.id))
            snapshot.records += pending.filter { known.insert($0.id).inserted }
            snapshot.records.sort { $0.startedAt > $1.startedAt }
            snapshot.storageFailed = true
        }
        // Resolve on the scanner actor, once per project path or when a new build
        // uses that path. A mount/reused checkout can have changed since startup.
        let currentKeys = Set(snapshot.records.map(\.projectKey))
        snapshot.projectGroups = snapshot.projectGroups.filter { currentKeys.contains($0.key) }
        for key in currentKeys where snapshot.projectGroups[key] == nil || finishedKeys.contains(key) {
            snapshot.projectGroups[key] = HistoryProjectGroup.key(for: key)
        }
    }

    private static func record(for job: BuildProcess, endedAt: Date,
                               diagnostics: BuildDiagnostics?, exit: BuildHistoryResult?) -> BuildHistoryRecord {
        let identity = job.id
        let material = "\(identity.pid):\(identity.startSeconds):\(identity.startMicroseconds):\(identity.executable)"
        // Stable across observers and transient process-table misses, distinct across PID reuse.
        let id = SHA256.hash(data: Data(material.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        let observedMarker = diagnostics?.result(for: job.action) ?? .unknown
        // A caught interruption can leave a normal nonzero exit; retain the explicit
        // MCP cancellation in that case. Otherwise a verified wait status wins.
        let result = exit == .failed && observedMarker == .stopped ? .stopped : exit ?? observedMarker
        let project = job.project.flatMap { HistoryPrivacy.safe($0) ? $0 : nil }
        let directory = job.workingDirectory.flatMap { HistoryPrivacy.safe($0) ? $0 : nil }
        let scheme = HistoryPrivacy.safe(job.title) ? job.title : "xcodebuild"
        let key: String
        if let project, project.hasPrefix("/") {
            key = URL(fileURLWithPath: project, isDirectory: true).standardizedFileURL.path
        } else if let directory {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            key = project.map { folder.appendingPathComponent($0, isDirectory: true).standardizedFileURL.path } ?? directory
        } else {
            key = project ?? "scheme:\(scheme)"
        }
        let name = project.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            ?? directory.map { ($0 as NSString).lastPathComponent } ?? scheme
        return BuildHistoryRecord(
            id: id, projectName: name.isEmpty ? scheme : name,
            projectKey: key, command: job.historyCommand, startedAt: identity.start,
            duration: max(0, endedAt.timeIntervalSince(identity.start)), result: result,
            errors: result == .failed ? diagnostics?.errors ?? [] : []
        )
    }
}

struct TrackedBuildSession: Decodable {
    let version: Int
    let id: UUID
    let projectID: String
    let projectName: String
    let variant: String?
    let startedAt: TimeInterval
    let endedAt: TimeInterval?
    let pid: pid_t
    let runnerPID: pid_t?
    let result: BuildHistoryResult?
    let stage: BuildStage?
    let latestFile: String?
    let compileTasks: Int
    let errors: [String]
    let command: String?

    private var start: Date { Date(timeIntervalSince1970: startedAt) }

    func matches(_ process: ProcessIdentity) -> Bool {
        guard process.pid == pid else { return false }
        // Launch timestamp is taken immediately before spawn, and must bracket
        // this specific xcodebuild incarnation, not just a recycled PID.
        let delta = process.start.timeIntervalSince(start)
        return (-0.25...5).contains(delta)
    }

    static func uniqueMatch(_ job: BuildProcess, in candidates: [Self]) -> Self? {
        let matches = candidates.filter {
            ($0.runnerPID == nil || $0.runnerPID == job.parent) && $0.matches(job.id)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func abandoned(by now: Date) -> Bool {
        guard result == nil, let runnerPID, now.timeIntervalSince(start) > 24 * 60 * 60 else { return false }
        // Only reap when neither process exists. A reused PID or permission error
        // conservatively delays cleanup. No failure status is inferred from this.
        func absent(_ candidate: pid_t) -> Bool { kill(candidate, 0) == -1 && errno == ESRCH }
        return absent(pid) && absent(runnerPID)
    }

    var record: BuildHistoryRecord? {
        guard let endedAt, let result else { return nil }
        return BuildHistoryRecord(id: id, projectName: projectName,
                                  projectKey: "tracked:" + projectID,
                                  command: command.flatMap { HistoryPrivacy.safe($0) ? $0 : nil },
                                  startedAt: start, duration: endedAt - startedAt, result: result,
                                  errors: result == .failed ? errors.map { HistoryPrivacy.safe($0) ? $0 : "error: [redacted]" } : [],
                                  variant: variant)
    }

    var activity: Activity {
        .tracked(stage: stage, tasks: compileTasks, latestFile: latestFile)
    }

    private func valid(at now: Date) -> Bool {
        func printable(_ value: String, max: Int) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= max &&
                !value.unicodeScalars.contains {
                    CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
                }
        }
        func label(_ value: String) -> Bool {
            value.utf16.count <= 96 && printable(value, max: 192) &&
                !value.contains("/") && !value.contains("\\") && HistoryPrivacy.safe(value)
        }
        guard version == 1, pid > 1, runnerPID.map({ $0 > 1 && $0 != pid }) ?? true,
              startedAt.isFinite,
              startedAt > 0, startedAt <= now.timeIntervalSince1970 + 5,
              (result == nil) == (endedAt == nil),
              (0...1_000_000).contains(compileTasks), errors.count <= 20,
              errors.allSatisfy({ printable($0, max: 1_024) }),
              projectID.range(of: #"^[a-z0-9][a-z0-9._-]{0,79}$"#, options: .regularExpression) != nil,
              label(projectName) else { return false }
        if let endedAt, !endedAt.isFinite || endedAt < startedAt || endedAt > now.timeIntervalSince1970 + 5 { return false }
        if let variant, !label(variant) { return false }
        if let command, !printable(command, max: 4_096) { return false }
        if let latestFile, !printable(latestFile, max: 192) || !HistoryPrivacy.safe(latestFile) ||
            latestFile.contains("/") || latestFile.contains("\\") || latestFile == "." || latestFile == ".." { return false }
        return true
    }

    static func read(_ id: UUID, from dir: Int32, now: Date) -> Self? {
        // Lowercase canonical UUIDs are the only admitted filenames. Node's
        // randomUUID emits this spelling.
        let name = id.uuidString.lowercased() + ".json"
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let limit = 64 * 1024
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_nlink == 1, (1...limit).contains(Int(info.st_size)),
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size,
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.id == id, decoded.valid(at: now) else { return nil }
        return decoded
    }

    static func openDirectory(in parent: Int32) throws -> Int32? {
        let fd = openat(parent, "sessions", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw POSIXError(.EACCES)
        }
        return fd
    }

    static func scan(in directory: URL, now: Date) -> [Self] {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return [] }
        defer { close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_uid == geteuid(),
              let dir = try? openDirectory(in: parent) else { return [] }
        guard let stream = fdopendir(dir) else { close(dir); return [] }
        defer { closedir(stream) }
        var result: [Self] = []
        for _ in 0..<4_096 {
            guard let entry = readdir(stream) else { break }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard name.utf8.count == 41, name.hasSuffix(".json"),
                  let id = UUID(uuidString: String(name.dropLast(5))),
                  name == id.uuidString.lowercased() + ".json",
                  let record = Self.read(id, from: dir, now: now) else { continue }
            result.append(record)
        }
        return result
    }
}
#endif
