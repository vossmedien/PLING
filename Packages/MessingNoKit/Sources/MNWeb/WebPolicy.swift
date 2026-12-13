import Foundation
import MNCore

/// A notification a web page tried to show, captured by the injected hook.
public struct WebNotification: Equatable, Sendable {
    public let title: String
    public let body: String
    public let tag: String?

    /// Parses the message posted by `WebScripts.notificationHook`; nil for other messages.
    public init?(message: Any) {
        guard let dict = message as? [String: Any], dict["kind"] as? String == "notification" else { return nil }
        let title = (dict["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        self.title = String(title.prefix(200))
        self.body = String((dict["body"] as? String ?? "").prefix(1000))
        self.tag = dict["tag"] as? String
    }

    public init(title: String, body: String, tag: String? = nil) {
        self.title = title
        self.body = body
        self.tag = tag
    }
}

/// Why a page asked for a new window.
public enum PopupTrigger: Equatable, Sendable {
    /// Script (`window.open`): an OAuth/bootstrap window that needs `window.opener` and must share the session.
    case script
    /// A link the user clicked (`target=_blank`): a same-service link may replace the page, a foreign one leaves.
    case userLink
}

/// Decides where a navigation that asks for a new window should go.
public enum PopupRoute: Equatable, Sendable {
    /// Keep in an in-app popup sharing the account's session (logins, OAuth, calls).
    case inAppPopup
    /// Load in the account's own view (user-clicked links of the same service).
    case sameView
    /// Hand to the default browser (everything else, e.g. shared links).
    case externalBrowser
}

public enum WebPolicy {
    /// Identity providers used by "Mit Google/Apple anmelden" buttons. They belong in the account's own
    /// popup: only there do `window.opener`, the callback and the resulting cookie share one store.
    static let authHosts = [
        "login.microsoftonline.com", "login.microsoft.com", "login.live.com", "accounts.google.com",
        "appleid.apple.com", "idmsa.apple.com", "facebook.com", "www.facebook.com", "auth.openai.com",
        "login.xing.com", "login.kleinanzeigen.de",
    ]

    /// A script-opened own-host window must stay a popup. Loading it in the account view (the old rule for
    /// same-service links) destroys the opener relationship, so an OAuth popup could never hand its result
    /// back to the page that started it.
    public static func route(for url: URL?, service: Service?, accountHost: String?,
                             trigger: PopupTrigger = .script) -> PopupRoute {
        guard let url, url.scheme != "about" else { return .inAppPopup } // about:blank popups (calls, OAuth bootstraps)
        guard url.scheme == "https" || url.scheme == "http", let host = url.host?.lowercased() else { return .externalBrowser }
        if authHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return .inAppPopup }
        let ownHosts = (service?.hostHints ?? []) + [accountHost].compactMap { $0?.lowercased() }
        if ownHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return trigger == .userLink ? .sameView : .inAppPopup
        }
        return .externalBrowser
    }

    /// Every navigation inside a login popup, not only the one that opened it. The popup carries `window.opener`
    /// (the service page) and the account's cookie store, so it may only stay on the service's own hosts, an
    /// identity provider, or the provider domain it started from. Anything else goes to the system browser and
    /// the popup closes — that also drops the opener link.
    public static func allowsPopupNavigation(_ url: URL?, service: Service?, accountHost: String?,
                                             popupHost: String?) -> Bool {
        guard let url else { return true }               // about:blank bootstrap of an OAuth flow
        if url.scheme == "about" { return true }
        guard url.scheme == "https" || url.scheme == "http", let host = url.host?.lowercased() else { return false }
        // The account's own hosts come first: a custom account may itself live on mail.google.com or docs.google.com.
        let ownHosts = (service?.hostHints ?? []) + [accountHost].compactMap { $0?.lowercased() }
        if ownHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if isUserContentHost(host) { return false }      // e.g. sites.google.com: other people's pages
        if authHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        // A provider page may walk through its own domain (accounts.google.com -> myaccount.google.com).
        // Two labels are a deliberate ceiling: it can be too broad for suffixes like "co.uk"; the upgrade path
        // is a public-suffix list, which the app does not need while logins stay on these few hosts.
        if let start = popupHost?.lowercased(), let base = registrableDomain(start) {
            return registrableDomain(host) == base
        }
        return false
    }

    /// Hosts that serve pages written by other people. They belong to a provider's domain, but a login popup must
    /// not keep the opener and the account's cookies there — a user page could steer the service tab.
    static let userContentHosts = [
        "sites.google.com", "docs.google.com", "drive.google.com", "groups.google.com",
        "photos.google.com", "keep.google.com", "mail.google.com", "calendar.google.com",
    ]

    static func isUserContentHost(_ host: String) -> Bool {
        userContentHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// What the popup's navigation delegate does with one navigation.
    public enum PopupNavigation: Equatable, Sendable {
        case allow
        /// Hand to the system browser (only for schemes that a browser may open) and close the popup.
        case leaveToBrowser
    }

    /// Only main-frame navigations are the popup's own page. A subframe (captcha, SSO widget, CDN) never gets the
    /// opener or a window, so it must not be judged as a foreign destination. `nil` means "new window" and is
    /// still judged.
    public static func popupNavigation(_ url: URL?, service: Service?, accountHost: String?,
                                       popupHost: String?, targetIsMainFrame: Bool?) -> PopupNavigation {
        if targetIsMainFrame == false { return .allow }
        return allowsPopupNavigation(url, service: service, accountHost: accountHost, popupHost: popupHost)
            ? .allow : .leaveToBrowser
    }

    /// Schemes the app may hand to the system. `file:` would start a local app, `blob:`/`data:` are page-internal,
    /// and a service's own scheme belongs to that service.
    public static func canOpenExternally(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto", "tel"].contains(scheme)
    }

    /// Google refuses its OAuth endpoint in embedded web views. Its error page is the only signal the app reads;
    /// the page content stays untouched. Returns the note for the header, or nil for every other page.
    public static func googleRefusalHint(host: String?, title: String) -> String? {
        guard let host = host?.lowercased(),
              host == "accounts.google.com" || host.hasSuffix(".accounts.google.com") else { return nil }
        let text = title.lowercased()
        guard text.contains("fehler") || text.contains("error") || text.contains("blocked") || text.contains("abgelehnt")
        else { return nil }
        return "Google lehnt die Anmeldung in der App ab. Melde dich im Browser an."
    }

    /// Last two labels of a host, or nil for a single label such as `localhost`.
    static func registrableDomain(_ host: String) -> String? {
        let parts = host.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        return parts.suffix(2).joined(separator: ".")
    }
}
