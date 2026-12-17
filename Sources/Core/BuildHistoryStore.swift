#if !XBM_READ_ONLY
import Darwin
import Foundation

struct BuildHistoryStore {
    let directory: URL
    private let name = "history.json"

    // Serialize read/merge/replace across independent app instances. Lock the directory,
    // not the file whose inode changes on every atomic save.
    func update(adding records: [BuildHistoryRecord], deleting ids: Set<UUID> = []) throws -> [BuildHistoryRecord] {
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw POSIXError(.EACCES) }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw POSIXError(.EACCES) }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EAGAIN) }
        guard fchmod(dir, 0o700) == 0 else { throw POSIXError(.EACCES) }

        var current = try read(from: dir)
        var changed = false
        var index = Dictionary(uniqueKeysWithValues: current.enumerated().map { ($1.id, $0) })
        for record in records {
            if let found = index[record.id] {
                // Another app instance may only have observed disappearance.
                guard current[found].result == .unknown, record.result != .unknown else { continue }
                current[found] = record
            } else {
                index[record.id] = current.count
                current.append(record)
            }
            changed = true
        }
        if !ids.isEmpty {
            // The caller confirms concrete IDs. Records added by another instance
            // after confirmation aren't in this set and must survive this update.
            let before = current.count
            current.removeAll { ids.contains($0.id) }
            changed = changed || current.count != before
        }
        current.sort { $0.startedAt > $1.startedAt }
        if changed { try write(current, in: dir) }
        return current
    }

    private func read(from dir: Int32) throws -> [BuildHistoryRecord] {
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return [] }
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, fchmod(fd, 0o600) == 0 else { throw POSIXError(.EACCES) }
        // Malformed or incompatible files are never replaced with an empty history.
        let records = try JSONDecoder().decode([BuildHistoryRecord].self, from: file.readToEnd() ?? Data())
        guard Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ $0.duration.isFinite && $0.duration >= 0 }) else { throw CocoaError(.fileReadCorruptFile) }
        return records
    }

    private func write(_ records: [BuildHistoryRecord], in dir: Int32) throws {
        let tmp = ".history-\(UUID().uuidString).tmp"
        let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: JSONEncoder().encode(records))
            try file.synchronize()
            try file.close()
            guard renameat(dir, tmp, dir, name) == 0 else { throw POSIXError(.EIO) }
        } catch {
            unlinkat(dir, tmp, 0)
            throw error
        }
    }
}
#endif
