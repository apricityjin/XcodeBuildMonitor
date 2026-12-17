import XCTest

final class UpdatesTests: XCTestCase {
    func testVersionPrecedenceAndMarketingVersion() throws {
        func version(_ value: String) throws -> ReleaseVersion {
            try XCTUnwrap(ReleaseVersion(value), value)
        }
        let ascending = [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta",
            "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0",
            "v1.0.10", "V1.1.0", "1000000000000000000000000.0.0"
        ]
        for (left, right) in zip(ascending, ascending.dropFirst()) {
            XCTAssertTrue(try version(left) < version(right), "\(left) < \(right)")
        }
        XCTAssertEqual(try version("1.0"), try version("v1.0.0+mac.01"))
        for malformed in ["", "v", "latest", "v01.0.0", "1.0.0.0", "1.0.0-", "1.0.0+", "1.0.0+abc+def",
                          "1.0.0-beta.01", "1.0.0-中文", "1..0", "1.0.0+one."] {
            XCTAssertNil(ReleaseVersion(malformed), malformed)
        }
    }

    func testAnonymousLatestReleaseRequest() async {
        let latest = GitHubReleaseClient { request in
            XCTAssertEqual(request.url, ProjectInfo.latestReleaseAPI)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return Self.reply(request, code: 200,
                              body: #"{"tag_name":"v1.10.0","prerelease":false,"draft":false,"html_url":"https://example.invalid"}"#)
        }
        let result = await latest.latest()
        XCTAssertEqual(result, .release(tag: "v1.10.0"))
        XCTAssertEqual(ProjectInfo.releases.absoluteString, "https://github.com/apricityjin/XcodeBuildMonitor/releases")
    }

    func testResponseFailuresDoNotPretendToBeLatest() async {
        let cases: [(Int, [String: String], String, ReleaseProblem)] = [
            (404, [:], "", .noPublicRelease),
            (403, [:], "", .noPublicRelease),
            (403, ["X-RateLimit-Remaining": "0"], "", .rateLimited),
            (429, [:], "", .rateLimited),
            (503, [:], "", .invalidResponse),
            (200, [:], "bad JSON", .invalidResponse),
            (200, [:], #"{"tag_name":"unstable","prerelease":false,"draft":false}"#, .invalidTag),
            (200, [:], #"{"tag_name":"v2.0.0-rc.1","prerelease":false,"draft":false}"#, .invalidTag),
            (200, [:], #"{"tag_name":"v2.0.0","prerelease":true,"draft":false}"#, .invalidResponse),
            (200, [:], #"{"tag_name":"v2.0.0","prerelease":false,"draft":true}"#, .invalidResponse)
        ]
        for (code, headers, body, expected) in cases {
            let client = GitHubReleaseClient { Self.reply($0, code: code, headers: headers, body: body) }
            let result = await client.latest()
            XCTAssertEqual(result, .failed(expected))
        }
        let client = GitHubReleaseClient { _ in throw URLError(.notConnectedToInternet) }
        let result = await client.latest()
        XCTAssertEqual(result, .failed(.connection))
    }

    @MainActor
    func testAutomaticOptOutManualCheckAndPersistentTTL() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fetcher = Fetcher()
        let clock = FakeClock()
        let updates = Updates(defaults: defaults, currentVersion: "1.0", now: { clock.time }, fetch: {
            await fetcher.fetch()
        })
        XCTAssertTrue(updates.automaticallyChecks)
        updates.setAutomatic(false)
        XCTAssertFalse(updates.automaticallyChecks)
        XCTAssertNil(updates.checkAutomaticallyIfDue())
        let initialCount = await fetcher.count
        XCTAssertEqual(initialCount, 0)

        let manual = try XCTUnwrap(updates.checkNow())
        XCTAssertNil(updates.checkNow(), "Don’t run concurrent checks")
        await manual.value
        XCTAssertEqual(updates.last?.checkedAt, clock.time)
        XCTAssertEqual(updates.updateTag, "v1.1.0")

        let reloaded = Updates(defaults: defaults, currentVersion: "1.1.0", now: { clock.time }, fetch: {
            await fetcher.fetch()
        })
        XCTAssertFalse(reloaded.automaticallyChecks)
        XCTAssertEqual(reloaded.latestTag, "v1.1.0")
        XCTAssertEqual(reloaded.relation, .current)
        XCTAssertNil(reloaded.updateTag)
        reloaded.setAutomatic(true)
        XCTAssertNil(reloaded.checkAutomaticallyIfDue())
        clock.time.addTimeInterval(24 * 60 * 60)
        let automatic = try XCTUnwrap(reloaded.checkAutomaticallyIfDue())
        await automatic.value
        let total = await fetcher.count
        XCTAssertEqual(total, 2)
    }

    @MainActor
    func testDisablingCancelsInFlightAutomaticCheck() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fetcher = Fetcher(wait: true)
        let updates = Updates(defaults: defaults, currentVersion: "1.0", fetch: { await fetcher.fetch() })
        let inFlight = try XCTUnwrap(updates.checkAutomaticallyIfDue())
        await fetcher.waitForStart()
        XCTAssertTrue(updates.isChecking)
        updates.setAutomatic(false)
        await inFlight.value
        XCTAssertFalse(updates.isChecking)
        XCTAssertNil(updates.last)
        XCTAssertNil(updates.updateTag)
        XCTAssertNil(updates.checkAutomaticallyIfDue())
    }

    @MainActor
    func testMissingReleaseHasTimestampButIsNotCurrent() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = FakeClock()
        let updates = Updates(defaults: defaults, currentVersion: "1.0", now: { clock.time }, fetch: {
            .failed(.noPublicRelease)
        })
        let first = try XCTUnwrap(updates.checkAutomaticallyIfDue())
        await first.value
        XCTAssertNil(updates.relation)
        XCTAssertNil(updates.updateTag)
        XCTAssertEqual(updates.last, .init(checkedAt: clock.time, result: .failed(.noPublicRelease)))
        XCTAssertNil(updates.checkAutomaticallyIfDue())
    }

    private static func reply(_ request: URLRequest, code: Int, headers: [String: String] = [:],
                              body: String) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code,
                                         httpVersion: "HTTP/1.1", headerFields: headers)!)
    }
}

@MainActor
private final class FakeClock {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
}

private actor Fetcher {
    let wait: Bool
    private(set) var count = 0
    private var started: CheckedContinuation<Void, Never>?

    init(wait: Bool = false) { self.wait = wait }

    func fetch() async -> ReleaseCheck {
        count += 1
        started?.resume()
        started = nil
        if wait { try? await Task.sleep(for: .seconds(30)) }
        return .release(tag: "v1.1.0")
    }

    func waitForStart() async {
        if count > 0 { return }
        await withCheckedContinuation { started = $0 }
    }
}
