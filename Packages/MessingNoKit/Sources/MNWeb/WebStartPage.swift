import Foundation
import MNCore

/// Where a web account starts and whether its view is already there.
///
/// The start page comes from the account (a self-hosted address the person typed) or, when the account names
/// none, from the service catalog - so a service that later starts in Talk (Nextcloud) only changes its entry
/// in `ServiceCatalog`, not this rule. Scheme, query and fragment are ignored when comparing, because a service
/// may redirect `http` to `https` or append parameters while staying on the same page.
public enum WebStartPage {
    public static func target(for account: Account) -> URL? { account.startURL }

    public static func isAtStart(current: URL?, start: URL?) -> Bool {
        guard let current, let start,
              let now = normalized(current), let home = normalized(start) else { return false }
        return now == home
    }

    static func normalized(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/" }
        let port = url.port.map { ":\($0)" } ?? ""
        return host + port + path
    }
}
