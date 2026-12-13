import Foundation
import MNCore

/// Recognises a Nextcloud by its public `status.php`, for addresses that do not name the product. The request
/// carries no cookies and no credentials, so it cannot read anything from the account; it only asks which
/// product answers at the installation root.
public enum NextcloudTalkProbe {
    /// A short, cookie-free request. Servers that do not answer in time keep their address unchanged.
    public static func isNextcloud(at url: URL, timeout: TimeInterval = 3) async -> Bool {
        guard let status = NextcloudTalk.statusURL(for: url) else { return false }
        var request = URLRequest(url: status)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        if let scheme = status.scheme?.lowercased(), scheme == "http", !Account.allowsCleartext(status) { return false }
        do {
            let (data, response) = try await session.data(for: request, delegate: SameSiteRedirectGuard(base: status))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            return NextcloudTalk.isNextcloudStatus(data)
        } catch {
            return false
        }
    }
}
