import XCTest

final class HistoryProjectGroupTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func directory(_ name: String, under parent: URL? = nil) throws -> URL {
        let url = (parent ?? root).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to file: String, under parent: URL) throws {
        try Data(text.utf8).write(to: parent.appendingPathComponent(file))
    }

    private func repository(_ name: String) throws -> URL {
        let repo = try directory(name)
        let git = try directory(".git", under: repo)
        _ = try directory("objects", under: git)
        try write("ref: refs/heads/main\n", to: "HEAD", under: git)
        return repo
    }

    private func linked(_ main: URL, relative: Bool = false) throws -> URL {
        let alternate = try directory("Linked Checkout")
        let admin = try directory(".git/worktrees/slot", under: main)
        let pointer = relative ? "../Main Repo/.git/worktrees/slot" : admin.path
        let backlink = relative ? "../../../../Linked Checkout/.git" : alternate.appendingPathComponent(".git").path
        try write("gitdir: \(pointer)\n", to: ".git", under: alternate)
        try write(backlink + "\n", to: "gitdir", under: admin)
        try write("../..\n", to: "commondir", under: admin)
        return alternate
    }

    func testAbsoluteAndRelativeLinkedWorktreesKeepFullRelativeProjectIdentity() throws {
        for relative in [false, true] {
            let main = try repository("Main Repo")
            let link = try linked(main, relative: relative)
            let app = try directory("Apps/Demo.xcodeproj", under: main)
            let sameApp = try directory("Apps/Demo.xcodeproj", under: link)
            let other = try directory("Tools/Demo.xcodeproj", under: link)
            let workspace = try directory("Apps/Demo.xcworkspace", under: link)
            let group = HistoryProjectGroup.key(for: app.path)
            XCTAssertTrue(group.hasPrefix("git:"))
            XCTAssertEqual(group, HistoryProjectGroup.key(for: sameApp.path))
            XCTAssertNotEqual(group, HistoryProjectGroup.key(for: other.path))
            XCTAssertNotEqual(group, HistoryProjectGroup.key(for: workspace.path))
            if !relative {
                try FileManager.default.removeItem(at: main)
                try FileManager.default.removeItem(at: link)
            }
        }
    }

    func testCopiesDifferentRepositoriesSymlinkAliasesAndMissingPaths() throws {
        let main = try repository("Main Repo")
        let link = try linked(main)
        let standalone = try repository("Independent Repo")
        let app = try directory("Demo.xcodeproj", under: main)
        let linkedApp = try directory("Demo.xcodeproj", under: link)
        let independentApp = try directory("Demo.xcodeproj", under: standalone)

        let copy = root.appendingPathComponent("Copied Linked Checkout")
        try FileManager.default.copyItem(at: link, to: copy)
        let copiedApp = copy.appendingPathComponent("Demo.xcodeproj")
        let alias = root.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: link)
        let aliasApp = alias.appendingPathComponent("Demo.xcodeproj")
        let missing = root.appendingPathComponent("Missing Repo/Demo.xcodeproj").path

        let group = HistoryProjectGroup.key(for: app.path)
        XCTAssertEqual(group, HistoryProjectGroup.key(for: linkedApp.path))
        XCTAssertEqual(group, HistoryProjectGroup.key(for: aliasApp.path))
        XCTAssertNotEqual(group, HistoryProjectGroup.key(for: independentApp.path))
        XCTAssertNotEqual(group, HistoryProjectGroup.key(for: copiedApp.path))
        XCTAssertFalse(HistoryProjectGroup.key(for: copiedApp.path).hasPrefix("git:"))
        XCTAssertEqual(HistoryProjectGroup.key(for: missing), missing)
        XCTAssertEqual(HistoryProjectGroup.key(for: "Demo.xcodeproj"), "Demo.xcodeproj")

        let loose = try directory("Untracked.xcworkspace")
        let looseAlias = root.appendingPathComponent("Untracked Alias.xcworkspace")
        try FileManager.default.createSymbolicLink(at: looseAlias, withDestinationURL: loose)
        XCTAssertEqual(HistoryProjectGroup.key(for: loose.path), HistoryProjectGroup.key(for: looseAlias.path))
    }

    func testRejectsMismatchedCommonDirectoryAndStopsAtMalformedNestedRepository() throws {
        let main = try repository("Main Repo")
        let link = try linked(main)
        let other = try repository("Other Repo")
        let app = try directory("Demo.xcodeproj", under: main)
        let sameApp = try directory("Demo.xcodeproj", under: link)
        let group = HistoryProjectGroup.key(for: app.path)
        try write(other.appendingPathComponent(".git").path + "\n", to: ".git/worktrees/slot/commondir", under: main)
        XCTAssertNotEqual(group, HistoryProjectGroup.key(for: sameApp.path))
        XCTAssertFalse(HistoryProjectGroup.key(for: sameApp.path).hasPrefix("git:"))

        let nested = try directory("Nested", under: main)
        let nestedApp = try directory("Demo.xcodeproj", under: nested)
        try write(String(repeating: "a", count: 8_193), to: ".git", under: nested)
        XCTAssertFalse(HistoryProjectGroup.key(for: nestedApp.path).hasPrefix("git:"))
    }

    func testHistoryProjectsGroupAtReadTimeWithoutRewritingRecords() throws {
        let main = try repository("Main Repo")
        let link = try linked(main)
        let project = try directory("Demo.xcodeproj", under: main)
        let linkedProject = try directory("Demo.xcodeproj", under: link)
        let historyDirectory = root.appendingPathComponent(".xbm")
        let store = BuildHistoryStore(directory: historyDirectory)
        let rows = [project, linkedProject].map {
            BuildHistoryRecord(id: UUID(), projectName: "Demo", projectKey: $0.path, command: nil,
                               startedAt: Date(), duration: 0, result: .succeeded, errors: [])
        }
        let recorded = try store.update(adding: rows)
        let file = historyDirectory.appendingPathComponent("history.json")
        let before = try Data(contentsOf: file)
        var history = BuildHistory(directory: historyDirectory)
        _ = history.observe([], cursors: [:], now: Date())
        XCTAssertEqual(history.snapshot.records, recorded)
        XCTAssertEqual(history.snapshot.projectGroups.count, 2)
        XCTAssertEqual(history.snapshot.projectGroups[project.path], history.snapshot.projectGroups[linkedProject.path])
        XCTAssertEqual(try Data(contentsOf: file), before)
    }
}
