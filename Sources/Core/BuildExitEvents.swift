#if !XBM_READ_ONLY
import Darwin

/// Subscribe only to the already sampled xcodebuild processes. This is not a
/// parent wait, debugger attach or system-wide watcher.
final class BuildExitEvents {
    private static let exitFlags = UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS)
    private let fd: Int32
    private var watches: [pid_t: (id: ProcessIdentity, token: UInt64)] = [:]
    private var token: UInt64 = 0

    init?() {
        let fd = kqueue()
        guard fd >= 0 else { return nil }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { close(fd); return nil }
        self.fd = fd
    }

    deinit { close(fd) }

    func watch(_ id: ProcessIdentity) {
        guard watches[id.pid]?.id != id, ProcessTable.isLive(id) else { return }
        if watches[id.pid] != nil { remove(id.pid) }
        token &+= 1
        var request = kevent64_s(ident: UInt64(id.pid), filter: Int16(EVFILT_PROC),
                                 flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                                 fflags: Self.exitFlags, data: 0, udata: token, ext: (0, 0))
        guard kevent64(fd, &request, 1, nil, 0, 0, nil) == 0 else { return }
        // The PID could be reused between checking its identity and registering.
        guard ProcessTable.isLive(id) else { remove(id.pid); return }
        watches[id.pid] = (id, token)
    }

    func poll() -> [ProcessIdentity: BuildHistoryResult] {
        var results: [ProcessIdentity: BuildHistoryResult] = [:]
        var events = [kevent64_s](repeating: kevent64_s(), count: 64)
        let count = kevent64(fd, nil, 0, &events, Int32(events.count), UInt32(KEVENT_FLAG_IMMEDIATE), nil)
        guard count > 0 else { return results }
        for event in events.prefix(Int(count)) {
            guard let pid = pid_t(exactly: event.ident), let watch = watches[pid],
                  event.udata == watch.token else { continue }
            watches[pid] = nil
            results[watch.id] = Self.result(for: event)
        }
        return results
    }

    func retain(_ ids: Set<ProcessIdentity>) {
        for (pid, watch) in watches where !ids.contains(watch.id) { remove(pid) }
    }

    private func remove(_ pid: pid_t) {
        var request = kevent64_s(ident: UInt64(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE),
                                 fflags: 0, data: 0, udata: 0, ext: (0, 0))
        _ = kevent64(fd, &request, 1, nil, 0, 0, nil)
        watches[pid] = nil
    }

    static func result(for event: kevent64_s) -> BuildHistoryResult? {
        // Apple can deliver NOTE_EXIT without granting NOTE_EXITSTATUS; a missing
        // status can also carry zero. Only a granted status is evidence of success.
        guard event.flags & UInt16(EV_ERROR) == 0, event.fflags & exitFlags == exitFlags,
              (0...0xFFFF).contains(event.data) else { return nil }
        // Darwin wait(2): low 7 bits are the signal, high byte is the exit status.
        switch event.data & 0x7F {
        case 0: return event.data >> 8 == 0 ? .succeeded : .failed
        case Int64(SIGINT): return .stopped
        default: return .unknown
        }
    }
}
#endif
