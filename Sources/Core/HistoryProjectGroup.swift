#if !XBM_READ_ONLY
import Darwin
import Foundation

enum HistoryProjectGroup {
    static func key(for storedPath: String) -> String {
        guard storedPath.hasPrefix("/"), let path = canonical(storedPath), kind(path) == S_IFDIR else {
            return storedPath
        }
        let component = path as NSString
        guard ["xcodeproj", "xcworkspace"].contains(component.pathExtension) else { return path }
        var parent = component.deletingLastPathComponent
        var relative = [component.lastPathComponent]
        while true {
            let dotGit = (parent as NSString).appendingPathComponent(".git")
            var info = stat()
            if lstat(dotGit, &info) == 0 {
                guard info.st_uid == geteuid(),
                      let common = commonDirectory(dotGit, fileType: info.st_mode & S_IFMT) else { return path }
                // A Git repository can contain multiple projects; keep their full relative bundle paths distinct.
                return "git:\(common.utf8.count):\(common):" + relative.reversed().joined(separator: "/")
            }
            guard errno == ENOENT, parent != "/" else { return path }
            relative.append((parent as NSString).lastPathComponent)
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    private static func commonDirectory(_ dotGit: String, fileType: mode_t) -> String? {
        if fileType == S_IFDIR { return isGitDirectory(dotGit) ? dotGit : nil }
        let prefix = "gitdir: "
        guard fileType == S_IFREG, let pointer = readPointer(dotGit), pointer.hasPrefix(prefix),
              let admin = canonical(String(pointer.dropFirst(prefix.count)), relativeTo: (dotGit as NSString).deletingLastPathComponent),
              kind(admin) == S_IFDIR else { return nil }
        let worktrees = (admin as NSString).deletingLastPathComponent
        let common = (worktrees as NSString).deletingLastPathComponent
        // Require Git's worktrees layout and the backlink. A copied checkout's .git
        // file can point to the same admin directory but doesn't own the worktree.
        guard (worktrees as NSString).lastPathComponent == "worktrees", isGitDirectory(common),
              let backlink = readPointer(admin + "/gitdir"), canonical(backlink, relativeTo: admin) == dotGit,
              let shared = readPointer(admin + "/commondir"), canonical(shared, relativeTo: admin) == common else { return nil }
        return common
    }

    private static func canonical(_ path: String, relativeTo parent: String = "/") -> String? {
        guard !path.isEmpty, !path.utf8.contains(0),
              let resolved = realpath(path.hasPrefix("/") ? path : parent + "/" + path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    private static func isGitDirectory(_ directory: String) -> Bool {
        kind(directory) == S_IFDIR && kind(directory + "/HEAD") == S_IFREG && kind(directory + "/objects") == S_IFDIR
    }

    private static func kind(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == geteuid() else { return nil }
        return info.st_mode & S_IFMT
    }

    private static func readPointer(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              (1...8_192).contains(info.st_size), let bytes = try? file.read(upToCount: 8_193),
              bytes.count == info.st_size, let text = String(data: bytes, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .newlines)
        return line.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? nil : line
    }
}
#endif
