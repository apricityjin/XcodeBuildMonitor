import Darwin
import XCTest

@MainActor
final class DiagnosticLogTests: XCTestCase {
    private struct Fixture {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "xbm.tests.diagnostics.\(UUID().uuidString)"
        var root: URL { temporary.appendingPathComponent(".xbm") }
        var logFolder: URL { root.appendingPathComponent("diagnostics") }
        var current: URL { logFolder.appendingPathComponent("diagnostics.log") }

        init() throws {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        }

        func defaults() throws -> UserDefaults { try XCTUnwrap(UserDefaults(suiteName: suite)) }
        func clean() {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    func testUnconfiguredDefaultsOnAndExplicitOffSurvivesReopening() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let defaults = try fixture.defaults()
        XCTAssertNil(defaults.object(forKey: DiagnosticLog.preferenceKey))
        let logger = DiagnosticLog(defaults: try fixture.defaults(), directory: fixture.root)

        let noFiles = await logger.availableFiles()
        XCTAssertEqual(noFiles, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
        let defaultWrite = await logger.record(.appStarted)
        XCTAssertTrue(defaultWrite)
        let initial = try Data(contentsOf: fixture.current)
        XCTAssertTrue(String(decoding: initial, as: UTF8.self).contains(" app_started\n"))

        let turnedOff = await logger.setEnabled(false)
        XCTAssertTrue(turnedOff)
        XCTAssertFalse(defaults.bool(forKey: DiagnosticLog.preferenceKey))
        let stopped = await logger.record(.panelOpened)
        XCTAssertFalse(stopped)

        let reopened = DiagnosticLog(defaults: try fixture.defaults(), directory: fixture.root)
        let resumed = await reopened.record(.appStarted)
        let files = await reopened.availableFiles()
        XCTAssertFalse(resumed)
        XCTAssertEqual(files?.map(\.lastPathComponent), ["diagnostics.log"])
        XCTAssertEqual(try Data(contentsOf: fixture.current), initial)

        let turnedBackOn = await reopened.setEnabled(true)
        let newWrite = await reopened.record(.pageShown(.history))
        XCTAssertTrue(turnedBackOn)
        XCTAssertTrue(newWrite)
        let content = try String(contentsOf: fixture.current, encoding: .utf8)
        XCTAssertTrue(content.contains(" logging_enabled\n"))
        XCTAssertTrue(content.contains(" page_shown page=history\n"))
        XCTAssertFalse(content.contains(" panel_opened\n"))
    }

    func testDisabledAlreadyDoesNotCreateLogDirectory() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let defaults = try fixture.defaults()
        defaults.set(false, forKey: DiagnosticLog.preferenceKey)
        let logger = DiagnosticLog(defaults: try fixture.defaults(), directory: fixture.root)
        let written = await logger.record(.historyCleanup(count: 5, succeeded: true))
        XCTAssertFalse(written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
    }

    func testPrivatePermissionsAndBoundedTwoFileRotationWithFixedPayloads() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let logger = DiagnosticLog(defaults: try fixture.defaults(), directory: fixture.root, byteLimit: 256)
        let beginning = await logger.record(.updateCheck(automatic: true, succeeded: false))
        XCTAssertTrue(beginning)
        for count in 1...24 {
            let written = await logger.record(.historyCleanup(count: count, succeeded: true), at: Date(timeIntervalSince1970: 123))
            XCTAssertTrue(written)
        }
        let listing = await logger.availableFiles()
        let files = try XCTUnwrap(listing)
        XCTAssertEqual(files.map(\.lastPathComponent), ["diagnostics.log", "diagnostics.previous.log"])
        var info = stat()
        for folder in [fixture.root, fixture.logFolder] {
            XCTAssertEqual(stat(folder.path, &info), 0)
            XCTAssertEqual(info.st_mode & 0o777, 0o700)
        }
        var retainedRows: [String] = []
        var storedBytes = 0
        for file in files {
            XCTAssertEqual(stat(file.path, &info), 0)
            XCTAssertEqual(info.st_mode & 0o777, 0o600)
            let data = try Data(contentsOf: file)
            XCTAssertLessThanOrEqual(data.count, 256)
            storedBytes += data.count
            retainedRows += String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        }
        XCTAssertLessThanOrEqual(storedBytes, 512)
        XCTAssertFalse(retainedRows.isEmpty)
        XCTAssertTrue(retainedRows.allSatisfy {
            $0.range(of: #"^1970-01-01T00:02:03Z history_cleanup count=[0-9]+ succeeded=true$"#,
                     options: .regularExpression) != nil
        })
        XCTAssertTrue(retainedRows.contains { $0.contains(" count=24 ") })
        XCTAssertFalse(retainedRows.contains { $0.contains(" count=1 ") || $0.contains("update_check") })
    }

    func testLinksCannotExposeOrModifyOtherFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let foreign = fixture.temporary.appendingPathComponent("other")
        try Data("unchanged\n".utf8).write(to: foreign)
        try FileManager.default.createDirectory(at: fixture.logFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.root.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.logFolder.path)
        let logger = DiagnosticLog(defaults: try fixture.defaults(), directory: fixture.root)
        try FileManager.default.createSymbolicLink(at: fixture.current, withDestinationURL: foreign)
        let wroteThroughSymlink = await logger.record(.panelOpened)
        let exposed = await logger.availableFiles()
        XCTAssertFalse(wroteThroughSymlink)
        XCTAssertEqual(exposed, [])

        try FileManager.default.removeItem(at: fixture.current)
        try FileManager.default.linkItem(at: foreign, to: fixture.current)
        let wroteThroughHardLink = await logger.record(.panelOpened)
        XCTAssertFalse(wroteThroughHardLink)
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "unchanged\n")
    }
}
