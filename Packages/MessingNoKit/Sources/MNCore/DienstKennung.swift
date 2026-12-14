import Foundation

/// The account identity of a service account, the same on the bridge and on the web page: the phone number or the
/// numeric user ID the service gives the account. It decides which web account is the web side of which bridge login
/// (user rule 8.11.2026: pair by account identity). Read only for the account itself, never a chat or a contact;
/// held only on this device and never logged, reported or shown.
///
/// Where each side names it (checked against the public sources, 8.11.2026):
/// - WhatsApp: mautrix-whatsapp uses the JID's user part, the phone number's digits, as the login ID
///   (`waid.MakeUserLoginID` of whatsmeow's `PairSuccess.ID`; the LID is `PairSuccess.LID`, never the login ID).
///   WhatsApp Web keeps the own WID as `localStorage["last-wid-md"]`, a JSON string `"<number>:<device>@c.us"`, and
///   the LID apart as `WALid` (WAWebUserPrefsLoginKeys; wppconnect `KEY_LAST_WID_MD`).
/// - Messenger: mautrix-meta's login ID is the account's FBID and must equal the cookie's user ID (`c_user`;
///   `cookies.GetUserID`, checked at login).
/// - Instagram has none (user report 9.11.2026, one account in three tiles): mautrix-meta takes the Instagram login ID
///   from `messagix` `ExtractFBID`, the Messenger-side FBID of the account (the `IsSelf` contact or `IGUserEIMU`), not
///   the `ds_user_id` the web page holds. The two never match, so reading `ds_user_id` called every Instagram web
///   account "another account" and vetoed the 1:1 pairing. Instagram pairs by link, name or 1:1.
/// - X: mautrix-twitter's login ID is the user ID the `twid` cookie carries as `u%3D<id>` (`twittermeow.GetCurrentUserID`).
/// - Telegram: mautrix-telegram's login ID is the user ID (`ids.MakeUserLoginID`); Telegram Web A keeps it as
///   `localStorage["user_auth"]`, JSON with `id` (telegram-tt `SESSION_LEGACY_USER_KEY`). A passcode-locked web
///   session encrypts it: then the identity is unknown.
/// Every other service gives the web page no such value this app can read: it pairs by link, name or 1:1 only.
public enum DienstKennung {
    /// Where a web page keeps its account identity.
    public enum Quelle: Equatable, Sendable {
        /// A cookie of one of these domains (suffix match).
        case cookie(name: String, domains: [String])
        /// A `localStorage` value of the page.
        case localStorage(schluessel: String)
    }

    /// The place to read on a service's page; nil for a service without a readable identity.
    public static func quelle(netzwerk: String) -> Quelle? {
        switch netzwerk {
        case "whatsapp": .localStorage(schluessel: "last-wid-md")
        case "messenger": .cookie(name: "c_user", domains: ["messenger.com", "facebook.com"])
        case "x": .cookie(name: "twid", domains: ["x.com", "twitter.com"])
        case "telegram": .localStorage(schluessel: "user_auth")
        default: nil
        }
    }

    /// The exact hosts whose page may name the identity kept in `localStorage` (review R2-2): a page the account view
    /// navigated to elsewhere has its own storage and must not decide a pairing. Exact host match, no suffix or prefix.
    public static func hosts(netzwerk: String) -> Set<String> {
        switch netzwerk {
        case "whatsapp": ["web.whatsapp.com"]
        case "messenger": ["www.messenger.com", "messenger.com", "www.facebook.com", "facebook.com"]
        case "x": ["x.com", "twitter.com"]
        case "telegram": ["web.telegram.org"]
        default: []
        }
    }

    /// True when a page on `host` belongs to the service.
    public static func gehoertZumDienst(netzwerk: String, host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return hosts(netzwerk: netzwerk).contains(host)
    }

    /// The identity a page on `host` named; nil for a page of another host.
    public static func ausWeb(netzwerk: String, wert: String?, host: String?) -> String? {
        guard gehoertZumDienst(netzwerk: netzwerk, host: host) else { return nil }
        return ausWeb(netzwerk: netzwerk, wert: wert)
    }

    /// True for a service whose bridge login ID is the account identity.
    public static func hatKennung(netzwerk: String) -> Bool { quelle(netzwerk: netzwerk) != nil }

    /// The identity a bridge login stands for: its login ID when the service uses the account identity as login ID.
    /// Nil for another service or an ID that is no such value.
    public static func ausLogin(netzwerk: String, loginID: String?) -> String? {
        guard hatKennung(netzwerk: netzwerk), let loginID else { return nil }
        return ziffern(loginID)
    }

    /// The identity from the raw value of `quelle(netzwerk:)`. Nil when the value holds none (not signed in).
    public static func ausWeb(netzwerk: String, wert: String?) -> String? {
        guard var text = wert?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        switch netzwerk {
        case "whatsapp":
            // A JSON string: "491700000001:12@c.us". The part before the device and the server is the number. Only the
            // phone server counts: WhatsApp Web keeps the LID apart (`WALid`, module WAWebUserPrefsLoginKeys), and the
            // bridge's login ID is never a LID (`waid.MakeUserLoginID` returns "" off `s.whatsapp.net`). A LID or any
            // other server here is unknown, not a contradiction.
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let at = text.firstIndex(of: "@") {
                guard text[text.index(after: at)...] == "c.us" || text[text.index(after: at)...] == "s.whatsapp.net" else {
                    return nil
                }
                text = String(text[..<at])
            }
            if let ende = text.firstIndex(of: ":") { text = String(text[..<ende]) }
            return ziffern(text)
        case "telegram":
            guard let daten = text.data(using: .utf8),
                  let objekt = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] else { return nil }
            if let zahl = objekt["id"] as? NSNumber { return ziffern(zahl.stringValue) }
            return ziffern(objekt["id"] as? String ?? "")
        case "x":
            text = text.replacingOccurrences(of: "u%3D", with: "").replacingOccurrences(of: "u=", with: "")
            return ziffern(text)
        default:
            return ziffern(text)
        }
    }

    /// The value only when it is a number (a leading "+" allowed): digits, as E.164 without the "+".
    private static func ziffern(_ text: String) -> String? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        if rest.first == "+" { rest = rest.dropFirst() }
        guard !rest.isEmpty, rest.allSatisfy(\.isASCII), rest.allSatisfy(\.isNumber) else { return nil }
        return String(rest)
    }
}
