import Foundation

enum ProjectInfo {
    static let slug = "apricityjin/XcodeBuildMonitor"
    static let repository = URL(string: "https://github.com/\(slug)")!
    static let releases = repository.appendingPathComponent("releases")
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
}

enum ReleaseProblem: String, Codable, Sendable {
    case noPublicRelease, rateLimited, connection, invalidResponse, invalidTag
}

enum ReleaseCheck: Equatable, Codable, Sendable {
    case release(tag: String)
    case failed(ReleaseProblem)
}

struct GitHubReleaseClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let send: Transport

    private struct Release: Decodable {
        let tag_name: String
        let prerelease: Bool
        let draft: Bool
    }

    static let live: Self = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        return Self { request in try await session.data(for: request) }
    }()

    func latest() async -> ReleaseCheck {
        var request = URLRequest(url: ProjectInfo.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("XcodeBuildMonitor", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { return .failed(.invalidResponse) }
            switch http.statusCode {
            case 200:
                guard let release = try? JSONDecoder().decode(Release.self, from: data),
                      !release.prerelease, !release.draft else { return .failed(.invalidResponse) }
                guard let version = ReleaseVersion(release.tag_name), version.prerelease.isEmpty
                else { return .failed(.invalidTag) }
                return .release(tag: release.tag_name)
            case 401, 404:
                return .failed(.noPublicRelease)
            case 429:
                return .failed(.rateLimited)
            case 403:
                if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || http.value(forHTTPHeaderField: "Retry-After") != nil {
                    return .failed(.rateLimited)
                }
                return .failed(.noPublicRelease)
            default:
                return .failed(.invalidResponse)
            }
        } catch {
            return .failed(.connection)
        }
    }
}
