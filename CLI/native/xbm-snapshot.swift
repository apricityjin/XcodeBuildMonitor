import CryptoKit
import Darwin
import Foundation

private struct Snapshot: Encodable {
    let builds: [Summary]
}

private struct Summary: Encodable {
    let id: String
    let pid: pid_t
    let title: String
    let project_name: String?
    let configuration: String?
    let action: String
    let elapsed_seconds: Int
    let progress: Progress
}

private struct Progress: Encodable {
    let state: String
    let stage: String?

    // Codable's default encodes nil as an absent field. Keep the unknown marker explicit.
    enum CodingKeys: String, CodingKey { case state, stage }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encode(stage, forKey: .stage)
    }
}

private enum CLIError: Error { case badArguments }

private struct Filter: Sendable {
    var workspace: String? = nil
    var buildID: String? = nil

    init(arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        while let name = iterator.next() {
            guard let value = iterator.next(), !value.isEmpty else { throw CLIError.badArguments }
            if name == "--workspace", workspace == nil, value.hasPrefix("/"), !value.utf8.contains(0) {
                // Node supplies a verified canonical root. Never follow a replacement link here.
                workspace = URL(fileURLWithPath: value).standardizedFileURL.path
            } else if name == "--build-id", buildID == nil {
                buildID = value
            } else {
                throw CLIError.badArguments
            }
        }
    }

    func includes(_ job: BuildProcess) -> Bool {
        if let buildID, stableID(job.id) != buildID { return false }
        guard let workspace else { return true }
        let source: String
        if let project = job.project, project.hasPrefix("/") {
            source = project
        } else if let cwd = workingDirectory(of: job.id) {
            source = job.project.map { (cwd as NSString).appendingPathComponent($0) } ?? cwd
        } else {
            // Do not route a missing/unreadable working directory into a scoped query.
            return false
        }
        let path = canonicalFilePath(source)
        return path == workspace || path.hasPrefix(workspace.hasSuffix("/") ? workspace : workspace + "/")
    }
}

private func canonicalFilePath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

private func stableID(_ id: ProcessIdentity) -> String {
    let material = String(id.pid) + ":" + String(id.startSeconds) + ":" +
        String(id.startMicroseconds) + ":" + id.executable
    let hash = SHA256.hash(data: Data(material.utf8))
    return "xbm_" + hash.prefix(12).map { String(format: "%02x", $0) }.joined()
}

private func workingDirectory(of id: ProcessIdentity) -> String? {
    var path = proc_vnodepathinfo()
    let pathBytes = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(id.pid, PROC_PIDVNODEPATHINFO, 0, &path, pathBytes) == pathBytes else { return nil }
    var birth = proc_bsdinfo()
    let birthBytes = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(id.pid, PROC_PIDTBSDINFO, 0, &birth, birthBytes) == birthBytes,
          birth.pbi_uid == geteuid(), birth.pbi_start_tvsec == id.startSeconds,
          birth.pbi_start_tvusec == id.startMicroseconds else { return nil }
    let dir = withUnsafeBytes(of: &path.pvi_cdir.vip_path) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return dir.hasPrefix("/") ? dir : nil
}

private func simpleLabel(_ value: String?, max: Int = 120) -> String? {
    guard let value else { return nil }
    let clean = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    let clipped = String(String(String.UnicodeScalarView(clean)).prefix(max))
    return clipped.isEmpty ? nil : clipped
}

private func summary(_ item: BuildSnapshot, now: Date) -> Summary {
    let job = item.process
    let stage: String? = switch item.activity?.stage {
    case .succeeded, .failed, .interrupted, nil: nil
    case let observed?: observed.rawValue
    }
    return Summary(
        id: stableID(job.id), pid: job.id.pid, title: simpleLabel(job.title) ?? "xcodebuild",
        project_name: simpleLabel(job.project.map { URL(fileURLWithPath: $0).lastPathComponent }),
        configuration: simpleLabel(job.configuration, max: 64),
        action: job.action.rawValue,
        elapsed_seconds: Int(max(0, now.timeIntervalSince(job.id.start))),
        progress: Progress(state: stage == nil ? "unknown" : "observed", stage: stage)
    )
}

@main
private enum App {
    static func main() async {
        do {
            let filter = try Filter(arguments: Array(CommandLine.arguments.dropFirst()))
            let rows = try await BuildScanner().sample(matching: filter.includes)
            let now = Date()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(Snapshot(builds: rows.map { summary($0, now: now) }))
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0a]))
        } catch {
            // Do not echo paths, argv, log content, or kernel/process details.
            FileHandle.standardError.write(Data("xbm: local snapshot unavailable\n".utf8))
            exit(1)
        }
    }
}
