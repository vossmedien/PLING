import Foundation
import MNCore

/// What a web account's own page last showed about its sign-in. An existing account is not a signed-in one: the
/// service may end the session on its side (Slack did on 16.11.2026, issue #73), and only the page says so.
public enum WebAnmeldeStand: String, Codable, Sendable, Equatable {
    /// No page of the account has said anything yet (never woken, or a service whose pages show no signal).
    case unbekannt
    /// The main page landed on the service's app page.
    case angemeldet
    /// The main page landed on the service's sign-in page or was redirected there.
    case abgemeldet
}

/// Reads the sign-in state from the address the account's main page shows, nothing else: no cookie, token, storage
/// value or page content is read. The rules follow where each service sends a page without session (checked on
/// 16.11.2026 with an empty, non-persistent store): Slack `/workspace-signin`, Instagram `/accounts/login`,
/// LinkedIn and Fiverr `/login`, X `/i/jf/onboarding/web`, XING and Kleinanzeigen a `login.` host. Services whose
/// page keeps its address without session (WhatsApp, Telegram, Teams, Reddit, ChatGPT) stay `unbekannt` instead of
/// being called signed in.
public enum WebAnmeldeRegel {
    /// Sign-in pages on the service's own host, as path prefixes (the whole first part, or a known deeper path), so a
    /// profile or channel that merely contains such a word is not a sign-in page.
    static let anmeldePfade: [String] = ["/login", "/signin", "/sign-in", "/sign_in", "/workspace-signin",
                                         "/get-started", "/authwall", "/einloggen", "/accounts/login",
                                         "/i/flow/login", "/i/jf/onboarding", "/index.php/login", "/auth/login",
                                         "/ssb/signin", "/u/login", "/uas/login", "/checkpoint",
                                         "/challenge", "/accounts/onetap"]
    /// First host labels of a service's own sign-in host (`login.xing.com`).
    static let anmeldeHostLabels: Set<String> = ["login", "signin", "auth"]
    /// Identity providers a service sends its main page to, per service. A link to such a page from another service
    /// is no sign-out.
    static let fremdeAnmeldeHosts: [String: Set<String>] = [
        "teams": ["login.microsoftonline.com", "login.live.com"],
        "chatgpt": ["auth.openai.com"],
    ]
    /// Pages only a signed-in account reaches, per service (path prefixes on the service's host).
    static let appPfade: [String: [String]] = [
        "slack": ["/client"],
        "discord": ["/channels"],
        "instagram": ["/direct"],
        "messenger": ["/t/", "/e2ee/"],
        "x": ["/messages", "/home", "/i/chat"],
        "linkedin": ["/messaging", "/feed"],
        "xing": ["/chats"],
        "kleinanzeigen": ["/m-nachrichten"],
        "fiverr": ["/inbox"],
        "mattermost": [],
        "custom": [],
        "nextcloud": [],
    ]
    /// Path parts only a signed-in self-hosted chat shows. A public Talk link (`/call/…`) opens without sign-in.
    static let appTeile: [String: [String]] = [
        "mattermost": ["/channels/", "/messages/"],
        "custom": ["/apps/spreed"],
        "nextcloud": ["/apps/spreed"],
    ]

    /// The state the address shows: `.abgemeldet` on a sign-in page, `.angemeldet` on an app page, `.unbekannt` on
    /// another page of the service itself, nil on a foreign page (the caller keeps what it knew).
    public static func stand(url: URL?, serviceID: String, kontoHost: String?) -> WebAnmeldeStand? {
        guard let url, let host = url.host?.lowercased(), url.scheme == "https" || url.scheme == "http" else { return nil }
        if fremdeAnmeldeHosts[serviceID]?.contains(host) == true { return .abgemeldet }
        guard let eigen = eigenerHost(host, serviceID: serviceID, kontoHost: kontoHost) else { return nil }
        let pfad = url.path.lowercased()
        if anmeldePfade.contains(where: { pfad == $0 || pfad.hasPrefix($0 + "/") }) { return .abgemeldet }
        if host != eigen, let erstes = host.split(separator: ".").first, anmeldeHostLabels.contains(String(erstes)) {
            return .abgemeldet
        }
        if appPfade[serviceID]?.contains(where: { pfad.hasPrefix($0) }) == true { return .angemeldet }
        if appTeile[serviceID]?.contains(where: { pfad.contains($0) }) == true { return .angemeldet }
        return .unbekannt
    }

    /// How long a sign-in must have stood before its loss is news. A page whose script needs longer than the
    /// confirmation to reach the sign-in would otherwise report a logout on every wake (review of #73).
    public static let meldeSchwelle: TimeInterval = 60

    /// Only a change from signed in to signed out is news: an account that never signed in is no loss.
    public static func meldet(vorher: WebAnmeldeStand, neu: WebAnmeldeStand) -> Bool {
        vorher == .angemeldet && neu == .abgemeldet
    }

    /// The service domain the host belongs to. A catalog hint also owns its registrable part (`web.whatsapp.com` →
    /// `whatsapp.com`); an account's own address only owns itself and its subdomains, so a company site next to a
    /// self-hosted chat is not the chat.
    private static func eigenerHost(_ host: String, serviceID: String, kontoHost: String?) -> String? {
        if let konto = kontoHost?.lowercased(), host == konto || host.hasSuffix("." + konto) { return konto }
        for hinweis in (ServiceCatalog.service(id: serviceID)?.hostHints ?? []).map({ $0.lowercased() }) {
            if host == hinweis || host.hasSuffix("." + hinweis) { return hinweis }
            let basis = hinweis.split(separator: ".").suffix(2).joined(separator: ".")
            if basis.contains("."), host == basis || host.hasSuffix("." + basis) { return hinweis }
        }
        return nil
    }
}

/// The last known sign-in state per account, kept across starts so a logout is noticed as a change and the rail
/// shows it before the page wakes. Holds the state word only, never a cookie, token or page value.
public final class WebAnmeldeMerker: @unchecked Sendable {
    public static let standard = WebAnmeldeMerker()
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "messingno.web.anmeldestand") {
        self.defaults = defaults
        self.key = key
    }

    public func stand(_ konto: UUID) -> WebAnmeldeStand {
        (defaults.dictionary(forKey: key)?[konto.uuidString] as? String).flatMap(WebAnmeldeStand.init) ?? .unbekannt
    }

    public func merke(_ stand: WebAnmeldeStand, konto: UUID) {
        var alle = defaults.dictionary(forKey: key) ?? [:]
        guard alle[konto.uuidString] as? String != stand.rawValue else { return }
        alle[konto.uuidString] = stand.rawValue
        defaults.set(alle, forKey: key)
    }

    public func vergiss(_ konto: UUID) {
        var alle = defaults.dictionary(forKey: key) ?? [:]
        guard alle.removeValue(forKey: konto.uuidString) != nil else { return }
        defaults.set(alle, forKey: key)
    }
}
