import XCTest
import Darwin

final class MonitorTests: XCTestCase {
    let identity = ProcessIdentity(pid: 144, startSeconds: 123, startMicroseconds: 10,
                                   executable: "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild")

    func testImplicitBuildAndMetadataQueries() {
        let args = ["xcodebuild", "-project", "A project.xcodeproj", "-scheme", "A scheme"]
        let job = BuildProcess(id: identity, parent: 42, arguments: args)
        XCTAssertEqual(job?.title, "A scheme")
        for flag in ["-list", "-showBuildSettings", "-version", "-showdestinations", "-resolvePackageDependencies"] {
            XCTAssertNil(BuildProcess(id: identity, parent: 42, arguments: args + [flag]))
        }
    }

    func testOnlyRealBuildLogsOfThisWriter() {
        let root = URL(fileURLWithPath: "/tmp/workspaces")
        func accepts(_ name: String, writer: pid_t = 42) -> Bool {
            BuildLog.isBuildLog(root.appendingPathComponent("key/logs/" + name), writer: writer, root: root)
        }
        let suffix = "_2026-03-01T18-59-31-013Z_pid42_1234abcd.log"
        XCTAssertTrue(accepts("build_sim" + suffix))
        XCTAssertTrue(accepts("build_run_macos" + suffix))
        XCTAssertFalse(accepts("build_run_sim_parser-debug" + suffix))
        XCTAssertFalse(accepts("example_oslog" + suffix))
        XCTAssertFalse(accepts("build_sim" + suffix, writer: 4))
    }

    func testExactCommandFieldsAndNoGuessing() throws {
        let job = try XCTUnwrap(BuildProcess(id: identity, parent: 42, arguments: [
            "xcodebuild", "-scheme", "My App", "-workspace", "Demo.xcworkspace", "-derivedDataPath", "/tmp/dd"
        ]))
        let header = "Command line invocation:\n    /usr/bin/xcodebuild -workspace Demo.xcworkspace -scheme \"My App\" -derivedDataPath /tmp/dd\n"
        XCTAssertTrue(BuildLog.matches(commandHeader: header, job: job))
        XCTAssertFalse(BuildLog.matches(commandHeader: header.replacingOccurrences(of: "/tmp/dd", with: "/tmp/dd2"), job: job))
        XCTAssertFalse(BuildLog.matches(commandHeader: header.replacingOccurrences(of: "My App", with: "Other"), job: job))
        let shorter = try XCTUnwrap(BuildProcess(id: identity, parent: 42, arguments: [
            "xcodebuild", "-scheme", "My", "-workspace", "Demo.xcworkspace", "-derivedDataPath", "/tmp/dd"
        ]))
        XCTAssertFalse(BuildLog.matches(commandHeader: header, job: shorter))
        let empty = try XCTUnwrap(BuildProcess(id: identity, parent: 42, arguments: ["xcodebuild", "build"]))
        XCTAssertFalse(BuildLog.matches(commandHeader: header, job: empty))
        let log = BuildLog(id: LogID(device: 1, inode: 1), path: "a", created: Date())
        let b = BuildLog(id: LogID(device: 1, inode: 2), path: "b", created: Date())
        let other = ProcessIdentity(pid: 145, startSeconds: 123, startMicroseconds: 10, executable: identity.executable)
        XCTAssertTrue(BuildScanner.uniqueMatches([identity: [log], other: [log]]).isEmpty)
        XCTAssertTrue(BuildScanner.uniqueMatches([identity: [log, b]]).isEmpty)
        XCTAssertEqual(BuildScanner.uniqueMatches([identity: [log], other: [b]]).count, 2)
    }

    func testScopedLogReaderRefusesIdenticalJobsFromTheSameWriter() throws {
        let args = ["xcodebuild", "-workspace", "Demo.xcworkspace", "-scheme", "Demo"]
        let other = ProcessIdentity(pid: 145, startSeconds: 123, startMicroseconds: 11, executable: identity.executable)
        let selected = try XCTUnwrap(BuildProcess(id: identity, parent: 42, arguments: args))
        let competing = try XCTUnwrap(BuildProcess(id: other, parent: 42, arguments: args))
        let differentWriter = try XCTUnwrap(BuildProcess(id: other, parent: 43, arguments: args))
        let differentDestination = try XCTUnwrap(BuildProcess(id: other, parent: 42, arguments: args + ["-destination", "platform=macOS"]))
        XCTAssertTrue(BuildScanner.mayReadLog(for: selected, among: [selected]))
        XCTAssertFalse(BuildScanner.mayReadLog(for: selected, among: [selected, competing]))
        XCTAssertTrue(BuildScanner.mayReadLog(for: selected, among: [selected, differentWriter]))
        XCTAssertTrue(BuildScanner.mayReadLog(for: selected, among: [selected, differentDestination]))
    }

    func testOldOpenDescriptorAndStaleTimestamp() {
        let id = LogID(device: 1, inode: 1)
        let path = "/tmp/build_sim_1970-01-01T00-02-03-000Z_pid42_1234abcd.log"
        let file = BuildLog(id: id, path: path, created: identity.start.addingTimeInterval(1))
        XCTAssertTrue(file.startsWith(identity))
        let old = BuildLog(id: id, path: path, created: identity.start.addingTimeInterval(-0.001))
        XCTAssertFalse(old.startsWith(identity))
        let delayed = BuildLog(id: id, path: path.replacingOccurrences(of: "02-03", with: "01-03"),
                               created: identity.start.addingTimeInterval(1))
        XCTAssertFalse(delayed.startsWith(identity))
    }

    func testRepeatedReadsAndPartialLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let prefix = "Ld output (in target 'A' from project 'Demo')\n    ignored\nCompile"
        try Data(prefix.utf8).write(to: url)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        let id = LogID(device: info.st_dev, inode: info.st_ino)
        var cursor = LogCursor(log: BuildLog(id: id, path: url.path, created: Date()))
        try cursor.poll()
        try cursor.poll()
        XCTAssertEqual(cursor.activity.steps, 1)
        XCTAssertEqual(cursor.activity.target, "A")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("C output (in target 'B' from project 'Demo')\n".utf8))
        try handle.close()
        try cursor.poll()
        XCTAssertEqual(cursor.activity.steps, 2)
        XCTAssertEqual(cursor.activity.stage, .compiling)
        XCTAssertEqual(cursor.activity.target, "B")
    }

    func testRejectsGroupsAndUnrelatedProcesses() {
        for pid in [0, -1, getpid()] {
            let stale = ProcessIdentity(pid: pid, startSeconds: 0, startMicroseconds: 0, executable: identity.executable)
            XCTAssertThrowsError(try ProcessTable.interrupt(stale))
        }
    }
}
