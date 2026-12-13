import Foundation

/// Keeps a request on the site it started on. The parser already rejects foreign icon URLs, but
/// `URLSession` follows redirects by itself, so the promise "no third-party service" would only cover
/// the first URL. This delegate rejects every redirect that leaves the site or downgrades to plain
/// HTTP, and the pure decision is testable without a network.
public final class SameSiteRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let base: URL

    public init(base: URL) {
        self.base = base
    }

    /// Same host or a subdomain of it; never https → http.
    public static func allowsRedirect(from base: URL, to target: URL) -> Bool {
        guard let scheme = target.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = target.host?.lowercased(), let baseHost = base.host?.lowercased() else { return false }
        guard host == baseHost || host.hasSuffix("." + baseHost) else { return false }
        if base.scheme?.lowercased() == "https", scheme != "https" { return false }
        return true
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        guard let target = request.url,
              Self.allowsRedirect(from: task.originalRequest?.url ?? base, to: target) else { return nil }
        return request
    }
}
