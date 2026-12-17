import Foundation

struct BuildSnapshot: Identifiable, Sendable {
    let process: BuildProcess
    let activity: Activity?
    var id: ProcessIdentity { process.id }
}

actor BuildScanner {
    private var cursors: [ProcessIdentity: LogCursor] = [:]

    private var retired: [LogID: Date] = [:]

    func sample() throws -> [BuildSnapshot] {
        let jobs = try ProcessTable.activeBuilds()
        let active = Set(jobs.map(\.id))
        let now = Date()
        retired = retired.filter { $0.value > now }
        for (id, cursor) in cursors where !active.contains(id) {
            // The writer can keep a previous job’s descriptor open during finalization.
            retired[cursor.log.id] = now.addingTimeInterval(10)
        }
        cursors = cursors.filter { active.contains($0.key) }
        let unbound = jobs.filter { cursors[$0.id] == nil }
        let used = Set(cursors.values.map(\.log.id)).union(retired.keys)
        let writers = Set(unbound.map(\.parent))
        let logs = Dictionary(uniqueKeysWithValues: writers.map { ($0, BuildLog.openLogs(writer: $0)) })
        var matches: [ProcessIdentity: [BuildLog]] = [:]
        for job in unbound {
            matches[job.id] = logs[job.parent, default: []].filter { !used.contains($0.id) && $0.matches(job) }
        }
        for (key, log) in Self.uniqueMatches(matches) {
            cursors[key] = LogCursor(log: log)
        }
        return jobs.map { job in
            do { try cursors[job.id]?.poll() } catch { cursors[job.id] = nil }
            return BuildSnapshot(process: job, activity: cursors[job.id]?.activity)
        }
    }

    // No guessing when two simultaneous builds share the same writer and arguments.
    static func uniqueMatches(_ candidates: [ProcessIdentity: [BuildLog]]) -> [ProcessIdentity: BuildLog] {
        let grouped = Dictionary(grouping: candidates.values.joined(), by: \.id)
        return candidates.compactMapValues { logs in
            guard logs.count == 1, let log = logs.first, grouped[log.id]?.count == 1 else { return nil }
            return log
        }
    }
}
