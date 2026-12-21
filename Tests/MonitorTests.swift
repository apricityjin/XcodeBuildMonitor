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

    func testRedirectMustBeFreshAndExclusiveToTheVerifiedBuild() {
        let other = ProcessIdentity(pid: identity.pid + 1, startSeconds: identity.startSeconds,
                                    startMicroseconds: 12, executable: identity.executable)
        let logID = LogID(device: 1, inode: 1)
        let fresh = BuildLog(id: logID, path: "/tmp/redirect.log",
                             created: identity.start.addingTimeInterval(-0.1), isRedirected: true)
        let old = BuildLog(id: logID, path: fresh.path,
                           created: identity.start.addingTimeInterval(-6), isRedirected: true)
        let append = BuildLog(id: logID, path: fresh.path, created: fresh.created)
        XCTAssertTrue(BuildScanner.mayReadRedirected(fresh, for: identity, owners: [identity]))
        XCTAssertFalse(BuildScanner.mayReadRedirected(fresh, for: identity, owners: [identity, other]))
        XCTAssertFalse(BuildScanner.mayReadRedirected(fresh, for: identity, owners: [other]))
        XCTAssertFalse(BuildScanner.mayReadRedirected(old, for: identity, owners: [identity]))
        XCTAssertFalse(BuildScanner.mayReadRedirected(append, for: identity, owners: [identity]))
    }

    func testRedirectCannotReadAReplacedOrHardLinkedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("build.log")
        let alias = dir.appendingPathComponent("alias.log")
        try Data("synthetic xcodebuild output".utf8).write(to: url)
        var file = stat()
        XCTAssertEqual(stat(url.path, &file), 0)
        let log = BuildLog(id: LogID(device: file.st_dev, inode: file.st_ino), path: url.path,
                           created: Date(), isRedirected: true)
        XCTAssertNotNil(log.open())
        XCTAssertEqual(link(url.path, alias.path), 0)
        XCTAssertNil(log.open())
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: alias)
        XCTAssertNil(log.open())
    }

    func testCompileCountersSeeEarlierAndSplitRecordsOnce() {
        var counts = BuildTokenCounter(["\nCompileC ", "\nSwiftCompile "], lineStart: true)
        for part in ["Comp", "ileC X\n SwiftCompile skipped\nSwift", "Compile Y\nCompileC ", "Z\n"] {
            counts.consume(Data(part.utf8))
        }
        XCTAssertEqual(counts.counts, [2, 1])
    }

    func testPlanCountsDescriptionsNotEscapedArguments() {
        var counts = BuildTokenCounter([#""commands":{"#, #""description":"CompileC "#])
        let json = #"""
        {"commands":{"a":{"description":"CompileC X","args":["\"description\":\"CompileC fake"]},"b":{"description":"Ld X"}}}
        """#
        for byte in json.utf8 { counts.consume(Data([byte])) }
        XCTAssertEqual(counts.counts, [1, 1])
    }

    func testPlanUsesOnlyTheBuildsVerifiedDerivedDataAndKeepsSwiftSeparate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sig = "0123456789abcdef0123456789abcdef"
        let plan = dir.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/\(sig).xcbuilddata")
        try FileManager.default.createDirectory(at: plan, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"commands":{"a":{"description":"CompileC A"},"b":{"description":"CompileC B"}}}"#.utf8)
            .write(to: plan.appendingPathComponent("manifest.json"))
        let url = dir.appendingPathComponent("build.log")
        try Data("""
        Build description signature: \(sig)
        Build description path: \(plan.path)
        CompileC A.o A.m normal arm64 objective-c
        SwiftCompile normal arm64 Compiling B.swift
        \n
        """.utf8).write(to: url)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        let log = BuildLog(id: LogID(device: info.st_dev, inode: info.st_ino), path: url.path, created: Date())
        func progress(with derivedPath: String) throws -> Activity {
            let job = try XCTUnwrap(BuildProcess(id: identity, parent: 42,
                arguments: ["xcodebuild", "-derivedDataPath", derivedPath]))
            var cursor = LogCursor(log: log, reportsSourceFiles: true)
            cursor.attachPlanning(to: job)
            try cursor.poll()
            return cursor.activity
        }
        let valid = try progress(with: dir.path)
        XCTAssertEqual(valid.clangObserved, 1)
        XCTAssertEqual(valid.clangPlanned, 2)
        XCTAssertEqual(valid.swiftObserved, 1)
        XCTAssertNil(try progress(with: dir.appendingPathComponent("other").path).clangPlanned)
    }

    func testRepeatedReadsAndPartialLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let prefix = "Ld output (in target 'A' from project 'Demo')\n    ignored\nCompile"
        try Data(prefix.utf8).write(to: url)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        let id = LogID(device: info.st_dev, inode: info.st_ino)
        var cursor = LogCursor(log: BuildLog(id: id, path: url.path, created: Date()), reportsSourceFiles: true)
        try cursor.poll()
        try cursor.poll()
        XCTAssertEqual(cursor.activity.steps, 1)
        XCTAssertEqual(cursor.activity.target, "A")
        XCTAssertNil(cursor.activity.latestCompiledFile)
        XCTAssertEqual(cursor.activity.compileTasks, 0)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("C Out/B.o Src/B.m normal arm64 objective-c (in target 'B' from project 'Demo')\n".utf8))
        try handle.close()
        try cursor.poll()
        XCTAssertEqual(cursor.activity.steps, 2)
        XCTAssertEqual(cursor.activity.stage, .compiling)
        XCTAssertEqual(cursor.activity.target, "B")
        XCTAssertEqual(cursor.activity.latestCompiledFile, "B.m")
        XCTAssertEqual(cursor.activity.compileTasks, 1)
    }

    func testAppCountsOnlyNamedCompilerRecordsAcrossTargets() {
        let log = #"""
        CompileC "derived dir/First.o" "/fixture/Obj C/First View.mm" normal arm64 objective-c++ (in target 'UI' from project 'Demo')
        PhaseScriptExecution Build Data (in target 'Scripts' from project 'Demo')
        CompileC derived/Second.o /fixture/With\ Spaces/Second\ Model.m normal arm64 objective-c (in target 'Model' from project 'Demo')
        CodeSign result (in target 'Signing' from project 'Demo')
        """#
        var app = Activity()
        app.consume(log, reportsSourceFiles: true)
        XCTAssertEqual(app.latestCompiledFile, "Second Model.m")
        XCTAssertEqual(app.compileTasks, 2)
        XCTAssertEqual(app.steps, 4)
        XCTAssertEqual(app.target, "Signing")
        XCTAssertEqual(app.stage, .signingAndValidating)

        var cli = Activity()
        cli.consume(log)
        XCTAssertEqual(cli.steps, app.steps)
        XCTAssertEqual(cli.stage, app.stage)
        XCTAssertNil(cli.latestCompiledFile)
        XCTAssertEqual(cli.compileTasks, 0)
    }

    func testSwiftHeadlineReportsOneBatchAndSkipsUnnamedChildren() {
        var activity = Activity()
        activity.consume(#"""
        SwiftCompile normal arm64 Compiling\ First.swift,\ /fixture/Swift\ Sources/Last\ View.swift (in target 'Features' from project 'Demo')
        SwiftCompile normal arm64 (in target 'Features' from project 'Demo')
        SwiftEmitModule normal arm64 Emitting\ module\ for\ Demo (in target 'Features' from project 'Demo')
          SwiftCompile normal arm64 Compiling\ NotAHeadline.swift (in target 'Demo' from project 'Demo')
        SwiftCompile normal arm64 Compiling\ /fixture/Unreadable.o (in target 'Other' from project 'Demo')
        CompileC derived/NotASource.o /fixture/CompiledObject.o normal arm64 objective-c (in target 'Other' from project 'Demo')
        """#, reportsSourceFiles: true)
        XCTAssertEqual(activity.latestCompiledFile, "Last View.swift")
        XCTAssertEqual(activity.compileTasks, 1)
        XCTAssertEqual(activity.stage, .compiling)

        activity.consume(#"CompileSwift normal arm64 Compiling "/a fixture/Quoted File.swift" (in target 'Package' from project 'Demo')"#,
                         reportsSourceFiles: true)
        XCTAssertEqual(activity.latestCompiledFile, "Quoted File.swift")
        XCTAssertEqual(activity.compileTasks, 2)
    }

    func testAssemblyAndNoFileRecordsAreNotConfusedWithOutputFiles() {
        var activity = Activity()
        activity.consume("""
        SwiftCompile normal arm64 (in target 'Swift' from project 'Demo')
        CompileC Build/Artifact.o Build/Artifact.o normal arm64 objective-c (in target 'C' from project 'Demo')
        ProcessPCH Build/Prefix.pch (in target 'C' from project 'Demo')
        """, reportsSourceFiles: true)
        XCTAssertEqual(activity.compileTasks, 0)
        XCTAssertNil(activity.latestCompiledFile)
        XCTAssertEqual(activity.stage, .compiling)

        activity.consume("CompileC Build/Start.o Src/Start.S normal arm64 assembler (in target 'C' from project 'Demo')",
                         reportsSourceFiles: true)
        XCTAssertEqual(activity.compileTasks, 1)
        XCTAssertEqual(activity.latestCompiledFile, "Start.S")
    }

    func testSourceProgressSkipsPartialFirstLineOfBoundedTail() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let history = "CompileC Out/Old.o Src/Old.m normal arm64 objective-c\nleading bytes "
        let tail = "CompileC Out/False.o Src/False.m normal arm64 objective-c\n"
            + "CompileC Out/Latest.o Src/Latest.m normal arm64 objective-c\n"
        var data = Data(history.utf8)
        data.append(contentsOf: tail.utf8)
        data.append(Data(repeating: 32, count: 1_048_576 - tail.utf8.count - 1))
        data.append(10)
        try data.write(to: url)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        var cursor = LogCursor(log: BuildLog(id: LogID(device: info.st_dev, inode: info.st_ino),
                                             path: url.path, created: Date()), reportsSourceFiles: true)
        try cursor.poll()
        XCTAssertEqual(cursor.activity.latestCompiledFile, "Latest.m")
        XCTAssertEqual(cursor.activity.compileTasks, 1)
        try cursor.poll()
        XCTAssertEqual(cursor.activity.compileTasks, 1)
    }

    func testRejectsGroupsAndUnrelatedProcesses() {
        for pid in [0, -1, getpid()] {
            let stale = ProcessIdentity(pid: pid, startSeconds: 0, startMicroseconds: 0, executable: identity.executable)
            XCTAssertThrowsError(try ProcessTable.interrupt(stale))
        }
    }
}
