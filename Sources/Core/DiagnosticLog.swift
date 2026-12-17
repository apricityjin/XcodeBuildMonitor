#if !XBM_READ_ONLY
import Darwin
import Foundation

enum DiagnosticEvent: Sendable {
    enum Page: String, Sendable { case builds, history, settings }

    case appStarted, panelOpened, panelClosed, languageChanged, loggingEnabled
    case pageShown(Page)
    case automaticChecksChanged(Bool), monitorAvailable(Bool), historyStorageAvailable(Bool)
    case historyCleanup(count: Int, succeeded: Bool)
    case buildStop(succeeded: Bool)
    case updateCheck(automatic: Bool, succeeded: Bool)
    case updateInstall(succeeded: Bool)

    // Deliberately no message, path, error, command, URL or other string inputs.
    fileprivate var text: String {
        switch self {
        case .appStarted: "app_started"
        case .panelOpened: "panel_opened"
        case .panelClosed: "panel_closed"
        case .languageChanged: "language_changed"
        case .loggingEnabled: "logging_enabled"
        case .pageShown(let page): "page_shown page=\(page.rawValue)"
        case .automaticChecksChanged(let enabled): "automatic_checks_changed enabled=\(enabled)"
        case .monitorAvailable(let available): "monitor_available available=\(available)"
        case .historyStorageAvailable(let available): "history_storage_available available=\(available)"
        case .historyCleanup(let count, let succeeded): "history_cleanup count=\(max(0, count)) succeeded=\(succeeded)"
        case .buildStop(let succeeded): "build_stop_request succeeded=\(succeeded)"
        case .updateCheck(let automatic, let succeeded): "update_check automatic=\(automatic) succeeded=\(succeeded)"
        case .updateInstall(let succeeded): "update_install succeeded=\(succeeded)"
        }
    }
}

/// Local diagnostics switch off without deleting existing files. The actor owns log I/O.
actor DiagnosticLog {
    static let preferenceKey = "diagnosticLoggingEnabled"
    static let defaultEnabled = true
    static let shared = DiagnosticLog()
    private let defaults: UserDefaults
    private let baseDirectory: URL?
    private let byteLimit: Int
    private let current = "diagnostics.log"
    private let previous = "diagnostics.previous.log"

    init(defaults: UserDefaults = .standard, directory: URL? = nil, byteLimit: Int = 128 * 1_024) {
        self.defaults = defaults
        baseDirectory = directory
        self.byteLimit = byteLimit
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        guard isEnabled != enabled else { return true }
        defaults.set(enabled, forKey: Self.preferenceKey)
        return !enabled || record(.loggingEnabled)
    }

    @discardableResult
    func record(_ event: DiagnosticEvent, at date: Date = Date()) -> Bool {
        guard isEnabled else { return false }
        let timestamp = date.formatted(.iso8601)
        let line = Data("\(timestamp) \(event.text)\n".utf8)
        do {
            try append(line)
            return true
        } catch {
            return false
        }
    }

    /// Reveal, don't open: Finder highlights the local files without sharing them.
    func availableFiles() -> [URL]? {
        do {
            let dir = try openDirectory(create: false)
            defer { close(dir) }
            return [current, previous].compactMap { name in
                let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { return nil }
                defer { close(fd) }
                guard (try? secure(fd, type: S_IFREG, permission: 0o600, repair: false)) != nil else { return nil }
                return logDirectory.appendingPathComponent(name)
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        } catch {
            return nil
        }
    }

    private var isEnabled: Bool {
        defaults.object(forKey: Self.preferenceKey) as? Bool ?? Self.defaultEnabled
    }

    private var rootDirectory: URL {
        baseDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".xbm", isDirectory: true)
    }
    private var logDirectory: URL { rootDirectory.appendingPathComponent("diagnostics", isDirectory: true) }

    private func append(_ line: Data) throws {
        guard line.count <= byteLimit else { throw POSIXError(.EFBIG) }
        let dir = try openDirectory(create: true)
        defer { close(dir) }
        // Keep multiple app instances from appending/rotating the same files concurrently.
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw systemError() }
        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW
        let fd = openat(dir, current, flags, 0o600)
        guard fd >= 0 else { throw systemError() }
        defer { close(fd) }
        let info = try secure(fd, type: S_IFREG, permission: 0o600, repair: true)
        guard info.st_size >= 0, info.st_size <= byteLimit else { throw POSIXError(.EFBIG) }

        if info.st_size > byteLimit - line.count {
            let older = openat(dir, previous, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            if older >= 0 {
                defer { close(older) }
                _ = try secure(older, type: S_IFREG, permission: 0o600, repair: true)
            } else if errno != ENOENT {
                throw systemError()
            }
            guard renameat(dir, current, dir, previous) == 0 else { throw systemError() }
            let next = openat(dir, current, flags | O_EXCL, 0o600)
            guard next >= 0 else { throw systemError() }
            defer { close(next) }
            _ = try secure(next, type: S_IFREG, permission: 0o600, repair: true)
            try FileHandle(fileDescriptor: next, closeOnDealloc: false).write(contentsOf: line)
        } else {
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: line)
        }
    }

    private func openDirectory(create: Bool) throws -> Int32 {
        if create, mkdir(rootDirectory.path, 0o700) != 0, errno != EEXIST { throw systemError() }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let root = open(rootDirectory.path, flags)
        guard root >= 0 else { throw systemError() }
        defer { close(root) }
        _ = try secure(root, type: S_IFDIR, permission: 0o700, repair: create)
        let name = logDirectory.lastPathComponent
        if create, mkdirat(root, name, 0o700) != 0, errno != EEXIST { throw systemError() }
        let dir = openat(root, name, flags)
        guard dir >= 0 else { throw systemError() }
        do {
            _ = try secure(dir, type: S_IFDIR, permission: 0o700, repair: create)
            return dir
        } catch {
            close(dir)
            throw error
        }
    }

    private func secure(_ fd: Int32, type: mode_t, permission: mode_t, repair: Bool) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == type, info.st_uid == geteuid(),
              type != S_IFREG || info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        if info.st_mode & 0o7777 != permission {
            guard repair, fchmod(fd, permission) == 0 else { throw POSIXError(.EACCES) }
        }
        return info
    }

    private func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
#endif
