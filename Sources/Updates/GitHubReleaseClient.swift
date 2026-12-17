import Foundation

enum ProjectInfo {
    static let slug = "apricityjin/XcodeBuildMonitor"
    static let repository = URL(string: "https://github.com/\(slug)")!
    static let releases = repository.appendingPathComponent("releases")
    static let latestRelease = releases.appendingPathComponent("latest")
}

enum ReleaseProblem: String, Codable, Sendable {
    case noPublicRelease, rateLimited, connection, invalidResponse, invalidTag
}

enum ReleaseCheck: Equatable, Codable, Sendable {
    case release(tag: String)
    case failed(ReleaseProblem)
}

struct GitHubReleaseClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> URLResponse
    let send: Transport

    static let live: Self = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: RedirectsDisabled(), delegateQueue: nil)
        return Self { request in
            let (_, response) = try await session.data(for: request)
            return response
        }
    }()

    func latest() async -> ReleaseCheck {
        var request = URLRequest(url: ProjectInfo.latestRelease)
        request.httpMethod = "HEAD"
        request.setValue("XcodeBuildMonitor", forHTTPHeaderField: "User-Agent")
        do {
            guard let http = try await send(request) as? HTTPURLResponse, http.url == ProjectInfo.latestRelease
            else { return .failed(.invalidResponse) }
            switch http.statusCode {
            case 301, 302, 303, 307, 308:
                return Self.release(from: http.value(forHTTPHeaderField: "Location"))
            case 401, 404:
                return .failed(.noPublicRelease)
            case 429:
                return .failed(.rateLimited)
            case 403 where http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                || http.value(forHTTPHeaderField: "Retry-After") != nil:
                return .failed(.rateLimited)
            default:
                return .failed(.invalidResponse)
            }
        } catch {
            return .failed(.connection)
        }
    }

    private static func release(from location: String?) -> ReleaseCheck {
        let prefix = "/\(ProjectInfo.slug)/releases/tag/"
        guard let location, let target = URLComponents(string: location),
              (target.scheme?.lowercased() == "https" && target.host?.lowercased() == "github.com")
                || (target.scheme == nil && target.host == nil),
              target.user == nil, target.password == nil, target.port == nil,
              target.query == nil, target.fragment == nil,
              target.percentEncodedPath.hasPrefix(prefix)
        else { return .failed(.invalidResponse) }
        guard let tag = String(target.percentEncodedPath.dropFirst(prefix.count)).removingPercentEncoding,
              let version = ReleaseVersion(tag), version.prerelease.isEmpty
        else { return .failed(.invalidTag) }
        return .release(tag: tag)
    }
}

private final class RedirectsDisabled: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
