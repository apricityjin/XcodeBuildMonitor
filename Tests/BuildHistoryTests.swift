import Darwin
import XCTest

final class BuildHistoryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var folder: URL { root.appendingPathComponent(".xbm", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent("history.json") }
    private let start = Date(timeIntervalSince1970: 123)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func job(_ pid: pid_t, folder: String, micros: Int = 0) throws -> BuildProcess {
        let id = ProcessIdentity(pid: pid, startSeconds: 123, startMicroseconds: micros, executable: "/usr/bin/xcodebuild")
        return try XCTUnwrap(BuildProcess(id: id, parent: 77, arguments: [
            "xcodebuild", "-project", "Demo.xcodeproj", "-scheme", "A scheme", "BUILD_TOKEN=hidden", "build"
        ], workingDirectory: folder))
    }

    private func cursor(_ output: String) throws -> LogCursor {
        let url = root.appendingPathComponent(UUID().uuidString)
        try Data(output.utf8).write(to: url)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        let log = BuildLog(id: LogID(device: info.st_dev, inode: info.st_ino), path: url.path, created: start)
        var cursor = LogCursor(log: log, reportsSourceFiles: true)
        try cursor.poll()
        return cursor
    }

    func testPerProjectFinalTailTimingAndDeletionAfterRestart() throws {
        var history = BuildHistory(directory: folder)
        let a = try job(42, folder: "/work/first")
        let b = try job(43, folder: "/work/second", micros: 500_000)
        let error = "/fixture/My App/main.swift:1:2: error: type mismatch"
        let failure = try cursor("""
        \(error)
        \(error)
             \u{60}- error: type mismatch
        2 | error: source snippet only
        main.swift:1: warning: not a compiler error: sample
        main.swift:1: note: details
        error: token=hidden
        ** BUILD FAI
        """)
        let cursors = [
            a.id: try cursor("error: discarded on success\n** BUILD SUCCEEDED **\n"),
            b.id: failure
        ]
        let end = start.addingTimeInterval(8)
        _ = history.observe([a, b], cursors: cursors, now: start.addingTimeInterval(2))
        _ = history.observe([b, a], cursors: cursors, now: start.addingTimeInterval(3))
        XCTAssertEqual(history.observe([], cursors: cursors, now: end), [a.id, b.id])
        XCTAssertTrue(history.snapshot.records.isEmpty)
        let writer = try FileHandle(forWritingTo: URL(fileURLWithPath: failure.log.path))
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("LED **".utf8))
        try writer.close()
        XCTAssertTrue(history.observe([], cursors: cursors, now: end.addingTimeInterval(1)).isEmpty)
        XCTAssertFalse(history.snapshot.storageFailed)
        let rows = history.snapshot.records
        XCTAssertEqual(rows.map(\.projectName), ["Demo", "Demo"])
        XCTAssertEqual(rows.map(\.projectKey), ["/work/second/Demo.xcodeproj", "/work/first/Demo.xcodeproj"])
        XCTAssertEqual(rows.map(\.duration), [7.5, 8])
        XCTAssertEqual(rows.map(\.result), [.failed, .succeeded])
        XCTAssertEqual(rows.map(\.errors), [[error, "error: [redacted]"], []])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("hidden"))
        var info = stat()
        XCTAssertEqual(stat(folder.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(stat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        var restarted = BuildHistory(directory: folder)
        _ = restarted.observe([], cursors: [:], now: end)
        XCTAssertEqual(restarted.snapshot.records, rows)
        let good = try XCTUnwrap(rows.first { $0.result == .succeeded })
        let bad = try XCTUnwrap(rows.first { $0.result == .failed })
        restarted.delete([bad.id])
        XCTAssertEqual(restarted.snapshot.records, [good])
        XCTAssertEqual(try BuildHistoryStore(directory: folder).update(adding: []), [good])
    }

    func testMissingLogTransientMissAndReusedPIDAreNotSuccess() throws {
        var history = BuildHistory(directory: folder)
        let old = try job(101, folder: "/first")
        let new = try job(101, folder: "/second", micros: 300)
        _ = history.observe([old], cursors: [:], now: start)
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(1))
        _ = history.observe([old], cursors: [:], now: start.addingTimeInterval(2))
        XCTAssertTrue(history.snapshot.records.isEmpty)
        _ = history.observe([new], cursors: [:], now: start.addingTimeInterval(3))
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(4))
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(5))
        XCTAssertEqual(history.snapshot.records.map(\.result), [.unknown, .unknown])
        XCTAssertEqual(Set(history.snapshot.records.map(\.id)).count, 2)
        XCTAssertEqual(history.snapshot.records.last?.duration, 3)
    }

    func testOnlyMatchingTerminalMarkersAndBoundedErrors() {
        var diagnostics = BuildDiagnostics()
        diagnostics.consume("error: invalid command\n** CLEAN SUCCEEDED **\n** BUILD SUCCEEDED ** extra")
        XCTAssertEqual(diagnostics.result(for: .build), .unknown)
        XCTAssertEqual(diagnostics.result(for: .clean), .succeeded)
        diagnostics.consume("** BUILD SUCCEEDED **\r\n")
        XCTAssertEqual(diagnostics.result(for: .build), .succeeded)
        XCTAssertEqual(diagnostics.result(for: .test), .unknown)
        diagnostics.consume("** TEST INTERRUPTED **\n")
        XCTAssertEqual(diagnostics.result(for: .test), .stopped)
        diagnostics.consume("clang: \u{1B}[31mfatal error:\u{1B}[0m required header missing\n")
        XCTAssertTrue(diagnostics.errors.contains("clang: fatal error: required header missing"))
        for n in 0..<50 { diagnostics.consume("error: \(n)" + String(repeating: "x", count: 3_000)) }
        XCTAssertEqual(diagnostics.errors.count, 40)
        XCTAssertLessThanOrEqual(diagnostics.errors.map { $0.utf8.count }.max() ?? 0, 2_048)
    }

    func testKernelExitRequiresGrantedStatusAndHandlesWaitStatus() {
        var event = kevent64_s()
        event.fflags = UInt32(NOTE_EXIT)
        XCTAssertNil(BuildExitEvents.result(for: event), "An absent status can appear as zero")
        event.fflags = UInt32(NOTE_EXITSTATUS)
        XCTAssertNil(BuildExitEvents.result(for: event))
        event.fflags |= UInt32(NOTE_EXIT)
        XCTAssertEqual(BuildExitEvents.result(for: event), .succeeded)
        event.data = 65 << 8
        XCTAssertEqual(BuildExitEvents.result(for: event), .failed)
        event.data = Int64(SIGINT)
        XCTAssertEqual(BuildExitEvents.result(for: event), .stopped)
        event.data = Int64(SIGKILL)
        XCTAssertEqual(BuildExitEvents.result(for: event), .unknown)
        event.data = 0
        event.flags = UInt16(EV_ERROR)
        XCTAssertNil(BuildExitEvents.result(for: event))
    }

    func testKernelExitWinsExceptExplicitMCPInterruptionAndLeavesUnloggedErrorsEmpty() throws {
        var history = BuildHistory(directory: folder)
        let ok = try job(31, folder: "/plain/pass")
        let bad = try job(32, folder: "/plain/fail")
        let mcp = try job(33, folder: "/mcp")
        let old = try job(32, folder: "/old", micros: 100)
        let stopped = try job(34, folder: "/stopped")
        let fallback = try job(35, folder: "/fallback")
        let cursors = [
            mcp.id: try cursor("** BUILD SUCCEEDED **\n"),
            stopped.id: try cursor("** BUILD INTERRUPTED **\n"),
            fallback.id: try cursor("error: compile failed\n** BUILD FAILED **\n")
        ]
        let live = [ok, bad, mcp, old, stopped, fallback]
        _ = history.observe(live, cursors: cursors, now: start)
        _ = history.observe(live, cursors: cursors, now: start.addingTimeInterval(1),
                            exits: [ok.id: .succeeded, bad.id: .failed, mcp.id: .failed, stopped.id: .failed])
        _ = history.observe([], cursors: cursors, now: start.addingTimeInterval(2))
        _ = history.observe([], cursors: cursors, now: start.addingTimeInterval(3))
        let records = Dictionary(uniqueKeysWithValues: history.snapshot.records.map { ($0.projectKey, $0) })
        XCTAssertEqual(records["/plain/pass/Demo.xcodeproj"]?.result, .succeeded)
        XCTAssertEqual(records["/plain/fail/Demo.xcodeproj"]?.result, .failed)
        XCTAssertEqual(records["/plain/fail/Demo.xcodeproj"]?.errors, [])
        XCTAssertEqual(records["/mcp/Demo.xcodeproj"]?.result, .failed)
        XCTAssertEqual(records["/stopped/Demo.xcodeproj"]?.result, .stopped)
        XCTAssertEqual(records["/fallback/Demo.xcodeproj"]?.result, .failed)
        XCTAssertEqual(records["/fallback/Demo.xcodeproj"]?.errors, ["error: compile failed"])
        XCTAssertEqual(records["/old/Demo.xcodeproj"]?.result, .unknown)
    }

    func testShellQuotingAndCredentialRedaction() throws {
        XCTAssertEqual(HistoryPrivacy.command(["xcodebuild", "-scheme", "A 'B' $(touch demo)", "", "build"]),
                       #"xcodebuild -scheme 'A '\''B'\'' $(touch demo)' '' build"#)
        let command = try XCTUnwrap(HistoryPrivacy.command([
            "/usr/bin/xcodebuild", "-authenticationKeyPath", "/hidden/AuthKey.p8",
            "-authenticationKeyIssuerID", "hidden-issuer", "-authenticationKeyID", "hidden-key",
            "OTHER_SWIFT_FLAGS=-DAPI_TOKEN=hidden", "API_KEY=hidden", "--password=hidden",
            "https://user:hidden@example.invalid", "build"
        ]))
        XCTAssertFalse(command.contains("hidden"))
        XCTAssertTrue(command.hasSuffix(" build"))
        XCTAssertNil(HistoryPrivacy.command(["not-a-build", "build"]))
        XCTAssertNil(HistoryPrivacy.command(["xcodebuild", String(repeating: "x", count: 70_000)]))
    }

    func testIndependentInstancesMergeDeduplicateAndDeleteWithoutClobbering() throws {
        let first = BuildHistoryStore(directory: folder)
        let second = BuildHistoryStore(directory: folder)
        let a = BuildHistoryRecord(id: UUID(), projectName: "A", projectKey: "/a", command: nil,
                                   startedAt: start, duration: 1, result: .failed, errors: ["error: rejected"])
        let b = BuildHistoryRecord(id: UUID(), projectName: "B", projectKey: "/b", command: nil,
                                   startedAt: start.addingTimeInterval(2), duration: 2, result: .succeeded, errors: [])
        XCTAssertEqual(try first.update(adding: [a]), [a])
        XCTAssertEqual(try second.update(adding: [a, b]), [b, a])
        XCTAssertEqual(try first.update(adding: [], deleting: [a.id]), [b])
        XCTAssertEqual(try second.update(adding: [b]), [b])
    }

    func testSecondInstanceUpgradesUnknownWithoutDowngradingConfirmedOutcome() throws {
        let old = BuildHistoryStore(directory: folder)
        let new = BuildHistoryStore(directory: folder)
        let id = UUID()
        func row(_ state: BuildHistoryResult, errors: [String] = []) -> BuildHistoryRecord {
            BuildHistoryRecord(id: id, projectName: "A", projectKey: "/a", command: nil,
                               startedAt: start, duration: 1, result: state, errors: errors)
        }
        let unknown = row(.unknown)
        let failure = row(.failed, errors: ["error: rejected"])
        XCTAssertEqual(try old.update(adding: [unknown]), [unknown])
        XCTAssertEqual(try new.update(adding: [failure]), [failure])
        XCTAssertEqual(try old.update(adding: [unknown, row(.succeeded)]), [failure])
        XCTAssertEqual(try old.update(adding: [], deleting: [id]), [])
    }

    private func row(_ result: BuildHistoryResult, project: String = "/first", offset: TimeInterval = 0) -> BuildHistoryRecord {
        BuildHistoryRecord(id: UUID(), projectName: "Demo", projectKey: project + "/Demo.xcodeproj",
                           command: "xcodebuild", startedAt: start.addingTimeInterval(offset),
                           duration: 2, result: result, errors: result == .failed ? ["error: fixture"] : [])
    }

    func testSingleDeletionAcceptsAnyResultAndEmptySelectionDoesNothing() throws {
        let rows = [row(.succeeded), row(.failed), row(.unknown), row(.stopped)]
        let store = BuildHistoryStore(directory: folder)
        _ = try store.update(adding: rows)
        var history = BuildHistory(directory: folder)
        _ = history.observe([], cursors: [:], now: start)
        var expected = Set(rows.map(\.id))
        history.delete([])
        XCTAssertEqual(Set(history.snapshot.records.map(\.id)), expected)
        for record in rows {
            history.delete([record.id])
            expected.remove(record.id)
            XCTAssertEqual(Set(history.snapshot.records.map(\.id)), expected)
            XCTAssertFalse(history.snapshot.storageFailed)
        }
        XCTAssertEqual(try store.update(adding: []), [])
    }

    func testConfirmedProjectAndAllBatchesPreserveNewRecordsAndSameNameProjects() throws {
        let store = BuildHistoryStore(directory: folder)
        let otherInstance = BuildHistoryStore(directory: folder)
        let first = row(.succeeded)
        let second = row(.failed)
        let sameNameDifferentProject = row(.unknown, project: "/second", offset: 1)
        _ = try store.update(adding: [first, second, sameNameDifferentProject])

        var history = BuildHistory(directory: folder)
        _ = history.observe([], cursors: [:], now: start)
        let confirmedProjectIDs = Set(history.snapshot.records.filter { $0.projectKey == first.projectKey }.map(\.id))
        let newBuildInSameProject = row(.stopped, offset: 2)
        _ = try otherInstance.update(adding: [newBuildInSameProject])
        history.delete(confirmedProjectIDs)
        XCTAssertEqual(history.snapshot.records, [newBuildInSameProject, sameNameDifferentProject])

        let confirmedAllIDs = Set(history.snapshot.records.map(\.id))
        let afterConfirmation = row(.succeeded, offset: 3)
        _ = try otherInstance.update(adding: [afterConfirmation])
        history.delete(confirmedAllIDs)
        XCTAssertEqual(history.snapshot.records, [afterConfirmation])

        var reopened = BuildHistory(directory: folder)
        _ = reopened.observe([], cursors: [:], now: start)
        XCTAssertEqual(reopened.snapshot.records, [afterConfirmation])
        reopened.delete([afterConfirmation.id])
        XCTAssertEqual(try store.update(adding: []), [])
    }

    func testLockFailureLeavesBatchUntouchedUntilExplicitRetry() throws {
        let store = BuildHistoryStore(directory: folder)
        let rows = [row(.failed, offset: 1), row(.succeeded)]
        _ = try store.update(adding: rows)
        var history = BuildHistory(directory: folder)
        _ = history.observe([], cursors: [:], now: start)
        let before = try Data(contentsOf: file)
        let ids = Set(rows.map(\.id))
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(lock, 0)
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        history.delete(ids)
        XCTAssertTrue(history.snapshot.storageFailed)
        XCTAssertEqual(history.snapshot.records, rows)
        XCTAssertEqual(try Data(contentsOf: file), before)

        XCTAssertEqual(flock(lock, LOCK_UN), 0)
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(1))
        XCTAssertEqual(try store.update(adding: []), rows)
        history.delete(ids)
        XCTAssertFalse(history.snapshot.storageFailed)
        XCTAssertEqual(try store.update(adding: []), [])
    }

    func testPendingWriteRetriesAfterAnotherInstanceUnlocks() throws {
        var history = BuildHistory(directory: folder)
        _ = history.observe([try job(79, folder: "/work")], cursors: [:], now: start)
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(lock, 0)
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(1))
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(2))
        XCTAssertTrue(history.snapshot.storageFailed)
        XCTAssertEqual(history.snapshot.records.count, 1)
        XCTAssertEqual(flock(lock, LOCK_UN), 0)
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(3))
        XCTAssertFalse(history.snapshot.storageFailed)
        XCTAssertEqual(history.snapshot.records.count, 1)
        XCTAssertEqual(try BuildHistoryStore(directory: folder).update(adding: []), history.snapshot.records)
    }

    func testCorruptionIsVisibleAndNeverOverwritten() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let corrupt = Data("not a valid history".utf8)
        try corrupt.write(to: file)
        var history = BuildHistory(directory: folder)
        _ = history.observe([try job(71, folder: "/work")], cursors: [:], now: start)
        XCTAssertTrue(history.snapshot.storageFailed)
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(2))
        _ = history.observe([], cursors: [:], now: start.addingTimeInterval(3))
        XCTAssertTrue(history.snapshot.storageFailed)
        XCTAssertEqual(history.snapshot.records.count, 1)
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }

    func testNoFollowingLinksOrOpeningOtherFiles() throws {
        let manager = FileManager.default
        let destination = root.appendingPathComponent("other")
        let store = BuildHistoryStore(directory: folder)
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: folder, withDestinationURL: destination)
        XCTAssertThrowsError(try store.update(adding: []))
        try manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let external = destination.appendingPathComponent("other.json")
        try Data("[]".utf8).write(to: external)
        try manager.createSymbolicLink(at: file, withDestinationURL: external)
        XCTAssertThrowsError(try store.update(adding: []))
        try manager.removeItem(at: file)
        try manager.linkItem(at: external, to: file)
        XCTAssertThrowsError(try store.update(adding: []))
        XCTAssertEqual(try Data(contentsOf: external), Data("[]".utf8))
    }
}
