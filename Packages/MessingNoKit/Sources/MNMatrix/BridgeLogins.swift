import Foundation
import MNCore

/// One login of a bridged service. The bridge creates a login per account (`user_login.id`) and its own personal
/// filtering space (`personal_filtering_spaces`), whose `m.space.child` events name exactly this login's rooms.
/// The app never invents a login: every entry here comes from the bridge's `whoami` or from such a space.
public struct BridgeLogin: Hashable, Sendable, Identifiable {
    public let network: Network
    /// The bridge's login ID: `whoami.logins[].id`, `user_login.id` and the space's `channel.receiver`.
    public let loginID: String
    /// `whoami.logins[].name` as the service calls the account (phone number, workspace, profile name).
    public let remoteName: String?
    /// The login's personal filtering space, when the bridge already created one.
    public let spaceRoomID: String?
    /// A name the user chose on this account. It replaces the shortened service name everywhere.
    public var customName: String?
    /// Added when two logins of one service carry the same name, so "Arbeit" and "Arbeit 2" stay apart.
    public var suffix: String?
    /// The bridge lists the login with the state `BAD_CREDENTIALS` or `LOGGED_OUT` (`whoami.logins[].state`): the
    /// service ended it, and only a new pairing brings it back. Such a login does not count as active.
    public var abgemeldet: Bool

    public init(network: Network, loginID: String, remoteName: String? = nil, spaceRoomID: String? = nil,
                customName: String? = nil, suffix: String? = nil, abgemeldet: Bool = false) {
        self.network = network
        self.loginID = loginID
        self.remoteName = remoteName
        self.spaceRoomID = spaceRoomID
        self.customName = customName
        self.suffix = suffix
        self.abgemeldet = abgemeldet
    }

    /// Stable key for storage and filters. The login ID alone is not enough: two bridges may reuse one.
    public var key: String { "\(network.rawValue)/\(loginID)" }

    /// The key is the identity: one bridge login per network and login ID.
    public var id: String { key }

    /// What tells two logins of the same service apart: the user's name, else the service's own name, shortened.
    /// A phone number comes last: a workspace or profile name wins while one exists. Foreign text is cleaned first.
    public var shortName: String {
        let base: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = Fremdtext.saeubere(customName, grenze: BridgeLoginNames.nameLimit)
        } else if let gewaehlt = Kontokennung.bevorzugt(eigener: nil, dienst: remoteName, ersatz: loginID) {
            base = Self.shortened(Fremdtext.saeubere(gewaehlt, grenze: 60)) ?? "Konto"
        } else {
            base = "Konto"
        }
        return suffix.map { "\(base) \($0)" } ?? base
    }

    public var displayName: String { "\(network.displayName) · \(shortName)" }

    /// The one or two letters a tile shows next to the service glyph. A phone number has no letters, so its last two
    /// digits tell two accounts apart.
    public var badge: String {
        let letters = shortName.filter(\.isLetter).prefix(2)
        if !letters.isEmpty { return letters.uppercased() }
        let digits = shortName.filter(\.isNumber)
        if digits.count >= 2 { return String(digits.suffix(2)) }
        return String(shortName.prefix(2)).uppercased()
    }

    /// "Kontoname/Workspace/Telefonnummer gekürzt": a phone number keeps its last four digits, a name is cut after
    /// twelve characters, an e-mail address loses its domain. Nil only for empty input.
    public static func shortened(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let digits = text.filter(\.isNumber)
        let looksLikeNumber = !digits.isEmpty && text.allSatisfy { $0.isNumber || "+-() /".contains($0) }
        if looksLikeNumber {
            return "…" + String(digits.suffix(4))
        }
        if let at = text.firstIndex(of: "@"), at != text.startIndex {
            return shortened(String(text[..<at]))
        }
        // A workspace or server name ("chat.example.org") reads best without its domain.
        if let dot = text.firstIndex(of: "."), text.distance(from: text.startIndex, to: dot) >= 3 {
            return shortened(String(text[..<dot]))
        }
        if text.count <= 12 { return text }
        return String(text.prefix(11)) + "…"
    }
}

/// One entry of the service filter and the rail: a whole service (the old, login-less entry) or one of its logins.
public struct ServiceLoginRef: Hashable, Sendable, Comparable {
    public var network: Network
    /// Nil is the network's existing entry: with one login it holds that login's chats, without one the legacy rooms.
    public var loginID: String?

    public init(network: Network, loginID: String? = nil) {
        self.network = network
        self.loginID = loginID
    }

    public var isWholeService: Bool { loginID == nil }

    /// Per-room predicate for a badge or a folder: a login entry holds the rooms the bridge attributed to it, a
    /// whole-service entry every room of its network. `InboxModel.loginMatches` is the list rule and adds the rooms
    /// of a single-login service that no space has attributed yet; `InboxModel.loginFor` assigns those to that login,
    /// so both rules agree on real data.
    public func matches(_ room: RoomSummary) -> Bool {
        guard room.network == network else { return false }
        guard let loginID else { return true }
        return room.loginID == loginID
    }

    public static func < (lhs: ServiceLoginRef, rhs: ServiceLoginRef) -> Bool {
        if lhs.network != rhs.network { return lhs.network.rawValue < rhs.network.rawValue }
        return (lhs.loginID ?? "") < (rhs.loginID ?? "")
    }
}

/// Which login a room belongs to when no personal filtering space names it.
///
/// The Slack bridge switches personal filtering spaces off for itself (`connector.Init` sets
/// `Config.PersonalFilteringSpaces = false`), so its rooms never appear in such a space. Its own identifiers still
/// carry the workspace: a login is `<team>-<user>` and a portal's `m.bridge.network.id` is the team portal ID
/// (`bridgev2` fills `network.id` from the top-level parent). One login per team is the normal case; two logins of
/// the same team stay unassigned rather than guessed.
public enum LoginAttribution {
    /// The login of this team, when exactly one known login carries it.
    public static func login(forTeam team: String?, logins: [BridgeLogin]) -> String? {
        guard let team, !team.isEmpty else { return nil }
        let matches = logins.filter { $0.loginID == team || $0.loginID.hasPrefix(team + "-") }
        return matches.count == 1 ? matches[0].loginID : nil
    }
}

/// Login names the user set, kept per Matrix account. The bridge's own name arrives with `whoami` on every device;
/// only the override needs a place of its own, and account data carries it to the other devices when the server
/// accepts the write. A failed write stays local, the name is never lost silently.
public enum BridgeLoginNames {
    public static let eventType = "org.example.pling.source.loginnames"
    /// Longest accepted name. Longer input is cut here, also on its way to the other devices.
    public static let nameLimit = 40

    static func defaultsKey(account: String) -> String { "messingno.bridgeLoginNames.\(account)" }

    /// Key → name from the local store of one Matrix account. Names of another account on the same Mac never leak in.
    public static func loadLocal(_ defaults: UserDefaults, account: String) -> [String: String] {
        defaults.dictionary(forKey: defaultsKey(account: account)) as? [String: String] ?? [:]
    }

    public static func saveLocal(_ names: [String: String], _ defaults: UserDefaults, account: String) {
        defaults.set(names, forKey: defaultsKey(account: account))
    }

    /// True for a key this build understands: `<network>/<loginID>`, nothing else.
    static func isValidKey(_ key: String) -> Bool {
        let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, Network(rawValue: String(parts[0])) != nil else { return false }
        return true
    }

    /// The account data body. A plain object of `network/loginID` → name; an empty string is the tombstone of a name
    /// the user deleted, so the other device does not bring it back. No room, no message.
    public static func encode(_ names: [String: String]) -> String? {
        var cleaned: [String: String] = [:]
        for (key, value) in names where isValidKey(key) {
            cleaned[key] = Fremdtext.saeubere(value, grenze: nameLimit)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Foreign text from another device is cleaned here; unknown keys and overlong names are dropped, not trusted.
    public static func decode(_ content: String?) -> [String: String] {
        guard let content, let data = content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var cleaned: [String: String] = [:]
        for (key, value) in object {
            guard isValidKey(key), let text = value as? String else { continue }
            cleaned[key] = Fremdtext.saeubere(text, grenze: nameLimit)
        }
        return cleaned
    }
}
