import Foundation

struct BuildSnapshot: Identifiable, Sendable {
    let process: BuildProcess
    let activity: Activity?
    var isTracked = false
    var readsRedirectedOutput = false
    var id: ProcessIdentity { process.id }
}

actor BuildScanner {
    private let reportsSourceFiles: Bool
    private var cursors: [ProcessIdentity: LogCursor] = [:]
    private var retired: [LogID: Date] = [:]

    init(reportsSourceFiles: Bool = false) {
        self.reportsSourceFiles = reportsSourceFiles
        #if !XBM_READ_ONLY
        exitEvents = nil
        #endif
    }

    #if !XBM_READ_ONLY
    private var history: BuildHistory?
    private var trackedDirectory: URL?
    private let exitEvents: BuildExitEvents?

    init(historyDirectory: URL) {
        reportsSourceFiles = true
        history = BuildHistory(directory: historyDirectory)
        trackedDirectory = historyDirectory
        exitEvents = BuildExitEvents()
    }

    var historySnapshot: BuildHistorySnapshot { history?.snapshot ?? BuildHistorySnapshot() }

    func deleteHistoryRecords(_ ids: Set<UUID>) -> BuildHistorySnapshot {
        history?.delete(ids)
        return historySnapshot
    }
    #endif

    func sample() throws -> [BuildSnapshot] {
        let jobs = try ProcessTable.activeBuilds()
        return sample(jobs: jobs, competing: jobs)
    }

    // CLI visibility is applied before any log discovery or file reads. Keep the
    // unfiltered metadata only to reject a competing job with equal command fields.
    func sample(matching include: @Sendable (BuildProcess) -> Bool) throws -> [BuildSnapshot] {
        let jobs = try ProcessTable.activeBuilds()
        return sample(jobs: jobs.filter(include), competing: jobs)
    }

    private func sample(jobs: [BuildProcess], competing: [BuildProcess] = []) -> [BuildSnapshot] {
        let now = Date()
        #if !XBM_READ_ONLY
        let tracked = trackedDirectory.map { TrackedBuildSession.scan(in: $0, now: now) } ?? []
        var liveTracked: [ProcessIdentity: TrackedBuildSession] = [:]
        let byPID = Dictionary(grouping: tracked, by: \.pid)
        for job in jobs {
            if let match = TrackedBuildSession.uniqueMatch(job, in: byPID[job.id.pid] ?? []),
               match.result == nil {
                liveTracked[job.id] = match
            }
        }
        let output = Dictionary(uniqueKeysWithValues: competing.map { ($0.id, BuildLog.redirected(for: $0.id)) })
        var owners: [LogID: Set<ProcessIdentity>] = [:]
        for (job, files) in output {
            for file in files { owners[file.id, default: []].insert(job) }
        }
        // Drop a direct cursor before history finalization if another build
        // has taken the same output inode, even when the first job just exited.
        for (job, cursor) in cursors where cursor.log.isRedirected {
            let writers = owners[cursor.log.id, default: []]
            if !writers.subtracting([job]).isEmpty ||
                (output[job] != nil && output[job]?.contains(where: { $0.id == cursor.log.id && $0.isRedirected }) != true) {
                cursors[job] = nil
            }
        }
        let exits = exitEvents?.poll() ?? [:]
        let active = history?.observe(jobs, cursors: cursors, now: now, exits: exits, tracked: tracked) ?? Set(jobs.map(\.id))
        exitEvents?.retain(active)
        for job in jobs where liveTracked[job.id] == nil { exitEvents?.watch(job.id) }
        #else
        let active = Set(jobs.map(\.id))
        #endif
        retired = retired.filter { $0.value > now }
        for (id, cursor) in cursors where !active.contains(id) {
            // The writer can keep a previous job’s descriptor open during finalization.
            retired[cursor.log.id] = now.addingTimeInterval(10)
        }
        cursors = cursors.filter { active.contains($0.key) }
        #if !XBM_READ_ONLY
        let observable = jobs.filter { liveTracked[$0.id] == nil }
        #else
        let observable = jobs
        #endif
        let unbound = observable.filter { cursors[$0.id] == nil }
        let used = Set(cursors.values.map(\.log.id)).union(retired.keys)
        let mcpJobs = unbound.filter { Self.mayReadLog(for: $0, among: competing) }
        let writers = Set(mcpJobs.map(\.parent))
        let logs = Dictionary(uniqueKeysWithValues: writers.map { ($0, BuildLog.openLogs(writer: $0)) })
        var matches: [ProcessIdentity: [BuildLog]] = [:]
        for job in unbound {
            #if !XBM_READ_ONLY
            let direct = output[job.id, default: []].filter {
                Self.mayReadRedirected($0, for: job.id, owners: owners[$0.id, default: []]) &&
                    !used.contains($0.id) && $0.matches(job)
            }
            if !direct.isEmpty {
                matches[job.id] = direct
                continue
            }
            #endif
            guard Self.mayReadLog(for: job, among: competing) else { continue }
            matches[job.id] = logs[job.parent, default: []].filter { !used.contains($0.id) && $0.matches(job) }
        }
        #if !XBM_READ_ONLY
        let jobsByID = Dictionary(uniqueKeysWithValues: unbound.map { ($0.id, $0) })
        #endif
        for (key, log) in Self.uniqueMatches(matches) {
            var cursor = LogCursor(log: log, reportsSourceFiles: reportsSourceFiles)
            #if !XBM_READ_ONLY
            if reportsSourceFiles, let job = jobsByID[key] { cursor.attachPlanning(to: job) }
            #endif
            cursors[key] = cursor
        }
        return jobs.map { job in
            #if !XBM_READ_ONLY
            if let tracked = liveTracked[job.id] {
                return BuildSnapshot(process: job, activity: tracked.activity, isTracked: true)
            }
            #endif
            do { try cursors[job.id]?.poll() } catch { cursors[job.id] = nil }
            return BuildSnapshot(process: job, activity: cursors[job.id]?.activity,
                                 readsRedirectedOutput: cursors[job.id]?.log.isRedirected == true)
        }
    }

    #if !XBM_READ_ONLY
    static func mayReadRedirected(_ log: BuildLog, for job: ProcessIdentity,
                                  owners: Set<ProcessIdentity>) -> Bool {
        owners == [job] && log.startsRedirected(with: job)
    }
    #endif

    static func mayReadLog(for job: BuildProcess, among possiblePeers: [BuildProcess]) -> Bool {
        !possiblePeers.contains {
            $0.id != job.id && $0.parent == job.parent && $0.matchFields == job.matchFields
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
