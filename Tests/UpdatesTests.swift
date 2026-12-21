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
        for (location, tag) in [
            ("https://github.com/\(ProjectInfo.slug)/releases/tag/v1.10.0", "v1.10.0"),
            ("/\(ProjectInfo.slug)/releases/tag/v1.12.0%2Bmac.1", "v1.12.0+mac.1")
        ] {
            let latest = GitHubReleaseClient { request in
                XCTAssertEqual(request.url?.absoluteString, "https://github.com/apricityjin/XcodeBuildMonitor/releases/latest")
                XCTAssertEqual(request.httpMethod, "HEAD")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"))
                return Self.reply(request, code: 302, headers: ["Location": location])
            }
            let result = await latest.latest()
            XCTAssertEqual(result, .release(tag: tag))
        }
    }

    func testRedirectsCannotChangeHostRepositoryOrEndpoint() async {
        let path = "/\(ProjectInfo.slug)/releases/tag/v2.0.0"
        for location in [
            "https://github.com.evil.invalid" + path,
            "https://github.com@evil.invalid" + path,
            "https://user@github.com" + path,
            "https://github.com:443" + path,
            "http://github.com" + path,
            "//github.com" + path,
            "https://github.com/other/XcodeBuildMonitor/releases/tag/v2.0.0",
            "/\(ProjectInfo.slug)-fork/releases/tag/v2.0.0",
            "/\(ProjectInfo.slug)/releases/latest",
            "/\(ProjectInfo.slug)/releases/download/v2.0.0",
            "/login",
            path + "?bad=1",
            path + "#bad"
        ] {
            let client = GitHubReleaseClient { Self.reply($0, code: 302, headers: ["Location": location]) }
            let result = await client.latest()
            XCTAssertEqual(result, .failed(.invalidResponse), location)
        }
        let expected = "https://github.com" + path
        let followed = GitHubReleaseClient { _ in
            HTTPURLResponse(url: URL(string: expected)!, statusCode: 302, httpVersion: "HTTP/1.1",
                            headerFields: ["Location": expected])!
        }
        let result = await followed.latest()
        XCTAssertEqual(result, .failed(.invalidResponse), "The response must be from the initial HEAD, not a followed URL")
    }

    func testResponseFailuresDoNotPretendToBeLatest() async {
        let tagPrefix = "/\(ProjectInfo.slug)/releases/tag/"
        let cases: [(Int, [String: String], ReleaseProblem)] = [
            (404, [:], .noPublicRelease),
            (403, [:], .invalidResponse),
            (403, ["X-RateLimit-Remaining": "0"], .rateLimited),
            (403, ["Retry-After": "60"], .rateLimited),
            (429, [:], .rateLimited),
            (503, [:], .invalidResponse),
            (200, ["Location": tagPrefix + "v2.0.0"], .invalidResponse),
            (302, [:], .invalidResponse),
            (302, ["Location": tagPrefix + "unstable"], .invalidTag),
            (302, ["Location": tagPrefix + "v2.0.0-rc.1"], .invalidTag),
            (302, ["Location": tagPrefix + "v2.0.0%2Fextra"], .invalidTag),
            (302, ["Location": tagPrefix + "v2.0.0/extra"], .invalidTag)
        ]
        for (code, headers, expected) in cases {
            let client = GitHubReleaseClient { Self.reply($0, code: code, headers: headers) }
            let result = await client.latest()
            XCTAssertEqual(result, .failed(expected), "\(code) \(headers)")
        }
        let client = GitHubReleaseClient { _ in throw URLError(.notConnectedToInternet) }
        let result = await client.latest()
        XCTAssertEqual(result, .failed(.connection))
    }

    @MainActor
    func testInstallationNeedsReadyUpdaterButNotTheGitHubReleaseCheck() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let unavailable = Updates(defaults: defaults, fetch: { .failed(.connection) })
        XCTAssertFalse(unavailable.canInstallUpdate)
        unavailable.installUpdate()

        var ready = false
        var starts = 0
        let updates = Updates(defaults: defaults, installation: .init(
            canStart: { ready }, start: { starts += 1 }
        ), fetch: { .failed(.rateLimited) })
        XCTAssertFalse(updates.canInstallUpdate)
        updates.installUpdate()
        XCTAssertEqual(starts, 0)
        var recordedChecks = 0
        updates.onCheckFinished = { automatic, succeeded in
            XCTAssertFalse(automatic)
            XCTAssertFalse(succeeded)
            recordedChecks += 1
        }
        let check = try XCTUnwrap(updates.checkNow())
        await check.value
        XCTAssertNil(updates.updateTag)

        ready = true
        XCTAssertTrue(updates.canInstallUpdate)
        updates.installUpdate()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(recordedChecks, 1)
        XCTAssertEqual(updates.last?.result, .failed(.rateLimited))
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

        let reloaded = Updates(defaults: defaults, currentVersion: "1.0", now: { clock.time }, fetch: {
            await fetcher.fetch()
        })
        XCTAssertFalse(reloaded.automaticallyChecks)
        XCTAssertEqual(reloaded.latestTag, "v1.1.0")
        XCTAssertEqual(reloaded.relation, .newerRelease)
        XCTAssertEqual(reloaded.updateTag, "v1.1.0")
        reloaded.setAutomatic(true)
        XCTAssertNil(reloaded.checkAutomaticallyIfDue())
        clock.time.addTimeInterval(24 * 60 * 60)
        let automatic = try XCTUnwrap(reloaded.checkAutomaticallyIfDue())
        await automatic.value
        let total = await fetcher.count
        XCTAssertEqual(total, 2)
    }

    @MainActor
    func testUpgradeRefreshesBeforeTTLInsteadOfShowingAnOlderPublicRelease() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = FakeClock()
        let old = Updates(defaults: defaults, currentVersion: "0.4.1", now: { clock.time },
                          fetch: { .release(tag: "v0.4.1") })
        let first = try XCTUnwrap(old.checkNow())
        await first.value
        clock.time.addTimeInterval(60)

        let upgraded = Updates(defaults: defaults, currentVersion: "0.4.2", now: { clock.time },
                               fetch: { .release(tag: "v0.4.2") })
        XCTAssertNil(upgraded.latestTag)
        XCTAssertNil(upgraded.relation)
        let refresh = try XCTUnwrap(upgraded.checkAutomaticallyIfDue())
        await refresh.value
        XCTAssertEqual(upgraded.latestTag, "v0.4.2")
        XCTAssertEqual(upgraded.relation, .current)
        XCTAssertNil(upgraded.checkAutomaticallyIfDue())
    }

    @MainActor
    func testLegacyStaleCacheDoesNotRefreshIfAutoCheckIsOff() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = FakeClock()
        let legacy = Updates.Record(checkedAt: clock.time, result: .release(tag: "v0.4.1"))
        defaults.set(try JSONEncoder().encode(legacy), forKey: "lastGitHubReleaseCheck")
        defaults.set(false, forKey: "automaticallyChecksForUpdates")
        let upgraded = Updates(defaults: defaults, currentVersion: "0.4.2", now: { clock.time },
                               fetch: { .release(tag: "v0.4.2") })
        XCTAssertNil(upgraded.last)
        XCTAssertNil(upgraded.checkAutomaticallyIfDue())
        let refresh = try XCTUnwrap(upgraded.checkNow())
        await refresh.value
        XCTAssertEqual(upgraded.relation, .current)
        XCTAssertFalse(upgraded.automaticallyChecks)
    }

    @MainActor
    func testDisablingCancelsInFlightAutomaticCheck() async throws {
        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fetcher = Fetcher(wait: true)
        let updates = Updates(defaults: defaults, currentVersion: "1.0", fetch: { await fetcher.fetch() })
        updates.onCheckFinished = { _, _ in XCTFail("Cancelled checks must not be reported as completed") }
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
        XCTAssertEqual(updates.last, .init(checkedAt: clock.time, result: .failed(.noPublicRelease), checkedFromVersion: "1.0"))
        XCTAssertNil(updates.checkAutomaticallyIfDue())
    }

    @MainActor
    func testLastKnownReleaseSurvivesFailedCheckAndRelaunch() async throws {
        struct LegacyRecord: Encodable {
            let checkedAt: Date
            let result: ReleaseCheck
        }

        let suite = "XcodeBuildMonitor.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = FakeClock()
        let old = LegacyRecord(checkedAt: clock.time, result: .release(tag: "v1.1.0"))
        defaults.set(try JSONEncoder().encode(old), forKey: "lastGitHubReleaseCheck")

        let updates = Updates(defaults: defaults, currentVersion: "1.0", now: { clock.time }, fetch: {
            .failed(.rateLimited)
        })
        XCTAssertEqual(updates.last?.checkedAt, old.checkedAt)
        XCTAssertEqual(updates.latestTag, "v1.1.0")
        XCTAssertEqual(updates.updateTag, "v1.1.0")
        XCTAssertNil(updates.checkAutomaticallyIfDue())

        clock.time.addTimeInterval(25)
        let failed = try XCTUnwrap(updates.checkNow())
        await failed.value
        XCTAssertEqual(updates.last?.checkedAt, clock.time)
        XCTAssertEqual(updates.last?.result, .failed(.rateLimited))
        XCTAssertEqual(updates.latestTag, "v1.1.0")
        XCTAssertNil(updates.relation)
        XCTAssertNil(updates.updateTag)

        let reloaded = Updates(defaults: defaults, currentVersion: "1.0", now: { clock.time }, fetch: {
            .release(tag: "v1.2.0")
        })
        XCTAssertEqual(reloaded.last, updates.last)
        XCTAssertEqual(reloaded.latestTag, "v1.1.0")
        XCTAssertNil(reloaded.checkAutomaticallyIfDue())
        clock.time.addTimeInterval(25)
        let recovered = try XCTUnwrap(reloaded.checkNow())
        await recovered.value
        XCTAssertEqual(reloaded.last?.checkedAt, clock.time)
        XCTAssertEqual(reloaded.latestTag, "v1.2.0")
        XCTAssertEqual(reloaded.updateTag, "v1.2.0")
    }

    private static func reply(_ request: URLRequest, code: Int, headers: [String: String] = [:]) -> URLResponse {
        HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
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
