#if !XBM_READ_ONLY
import CryptoKit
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
    private var loaded = false
    private(set) var snapshot = BuildHistorySnapshot()

    init(directory: URL) {
        store = BuildHistoryStore(directory: directory)
    }

    /// Keep the matched cursor for one extra poll: the MCP writer can flush after xcodebuild exits.
    mutating func observe(_ jobs: [BuildProcess], cursors: [ProcessIdentity: LogCursor],
                          now: Date, exits: [ProcessIdentity: BuildHistoryResult] = [:]) -> Set<ProcessIdentity> {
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
        if !loaded || finished { synchronize() }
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
            snapshot.records = try store.update(adding: pending, deleting: ids)
            snapshot.storageFailed = false
            pending.removeAll()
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
#endif
