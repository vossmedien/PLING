import Foundation
import MNCore

/// One rail/service-row tile: a service with its native login and/or its web account. A network with a web account
/// and a bridge login yields exactly one tile; an account that cannot be paired keeps its own tile and its name.
public struct DienstEintrag: Identifiable, Hashable, Sendable {
    /// The rail slot this tile is stored under: the native entry when there is one, else the web account.
    public var id: String
    /// The pairing key: the network's raw value, or `web:<serviceID>` for a web page with no bridge network
    /// (Teams, ChatGPT …). Two accounts share a tile only under the same key.
    public var dienstSchluessel: String
    /// Nil for a web service this build has no bridge network for. Then the tile is web-only by definition.
    public var network: Network?
    /// The native side, when the bridge knows this service. A whole-service entry has `loginID == nil`.
    public var nativ: ServiceLoginRef?
    public var konto: Account?
    /// Older stored copies of the same web account (linked to the same login). They are part of this tile and
    /// never a tile of their own; their rail slots move onto this one.
    public var weitereKonten: [Account]
    /// Both sides belong together by a proof (identity, link or equal name), not by the 1:1 assumption. Only then
    /// does the web account's rail slot move onto the login's: a guessed pair must not take the web tile's place.
    public var paarungBelegt: Bool

    public init(id: String, dienstSchluessel: String, network: Network?,
                nativ: ServiceLoginRef? = nil, konto: Account? = nil, weitereKonten: [Account] = [],
                paarungBelegt: Bool = false) {
        self.id = id
        self.dienstSchluessel = dienstSchluessel
        self.network = network
        self.nativ = nativ
        self.konto = konto
        self.weitereKonten = weitereKonten
        self.paarungBelegt = paarungBelegt
    }

    public var hatNativ: Bool { nativ != nil }
    public var hatWeb: Bool { konto != nil }
    /// Both sides exist: the tile offers Chat and Web.
    public var hatBeideSeiten: Bool { hatNativ && hatWeb }
}

/// Builds the tiles from what the app already has: the filterable service entries and the stored web accounts. The
/// pairing itself is `DienstPaarungRegel` in MNCore, so Mac and iPhone cannot drift apart.
public enum DienstKacheln {
    /// - Parameters:
    ///   - eintraege: the service entries the rail may show (already filtered by profile and bridge state).
    ///   - konten: every stored web account. An account with no bridge network still gets its own tile.
    ///   - verknuepft: a pairing the user made by hand, login ID or account ID → link. Empty today; the rule accepts it.
    ///   - nativName: what the service calls a native account ("Arbeit", "…4567"). Only names pair several accounts.
    ///   - eindeutig: the network's login list is known and holds at most one active login. Only then may a web
    ///     account pair with a login without a link or a matching name; `eintraege` lacks logins without chats.
    ///   - webKennung: the account identity each web page named (`DienstKennung`), read on this device only. A login's
    ///     identity follows from its login ID.
    public static func bauen(eintraege: [ServiceLoginRef], konten: [Account],
                             verknuepft: [String: String] = [:],
                             nativName: (ServiceLoginRef) -> String? = { _ in nil },
                             eindeutig: (String) -> Bool = { _ in false },
                             webKennung: [UUID: String] = [:]) -> [DienstEintrag] {
        var dienstKonten: [DienstKonto] = []
        var eintragProKonto: [String: ServiceLoginRef] = [:]
        var kontoProKennung: [String: Account] = [:]

        for eintrag in ohneRestEintrag(eintraege, eindeutig: eindeutig) {
            let kennung = eintrag.loginID ?? ""
            let schluessel = "nativ:\(eintrag.network.rawValue):\(kennung)"
            dienstKonten.append(DienstKonto(
                seite: .nativ,
                netzwerk: eintrag.network.rawValue,
                kennung: kennung,
                name: nativName(eintrag),
                verknuepft: verknuepft[schluessel],
                kontoKennung: DienstKennung.ausLogin(netzwerk: eintrag.network.rawValue, loginID: eintrag.loginID)))
            eintragProKonto[schluessel] = eintrag
        }
        // Oldest first: of several copies of one web account the rule keeps the newest in front.
        for konto in konten.enumerated().sorted(by: { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) })
            .map(\.element) {
            let network = Network(serviceID: konto.serviceID, host: konto.startURL?.host)
            let dienst = network?.rawValue ?? "web:\(konto.serviceID)"
            let kennung = konto.id.uuidString
            let schluessel = "web:\(dienst):\(kennung)"
            dienstKonten.append(DienstKonto(
                seite: .web,
                netzwerk: dienst,
                kennung: kennung,
                name: Self.eigenerName(konto, network: network),
                verknuepft: verknuepft[schluessel],
                kontoKennung: webKennung[konto.id]))
            kontoProKennung[schluessel] = konto
        }

        return DienstPaarungRegel.kacheln(dienstKonten, eindeutig: eindeutig).compactMap { paarung in
            let nativKey = paarung.nativ.map { "nativ:\($0.netzwerk):\($0.kennung)" }
            let webKey = paarung.web.map { "web:\($0.netzwerk):\($0.kennung)" }
            let eintrag = nativKey.flatMap { eintragProKonto[$0] }
            let konto = webKey.flatMap { kontoProKennung[$0] }
            guard eintrag != nil || konto != nil else { return nil }
            let id: String
            switch (eintrag, konto) {
            case (let eintrag?, _):
                id = eintrag.loginID.map { RailSlot.login(eintrag.network, $0).id } ?? RailSlot.service(eintrag.network).id
            case (_, let konto?):
                id = RailSlot.account(konto.id).id
            case (nil, nil):
                return nil
            }
            let weitere = paarung.weitereWeb.compactMap { kontoProKennung["web:\($0.netzwerk):\($0.kennung)"] }
            return DienstEintrag(id: id, dienstSchluessel: paarung.netzwerk,
                                network: Network(rawValue: paarung.netzwerk),
                                nativ: eintrag, konto: konto, weitereKonten: weitere,
                                paarungBelegt: paarung.paarungBelegt)
        }
    }

    /// Drops the login-less entry of a service whose login list holds exactly one login: a chat without a login fact
    /// is that login's chat (`InboxModel.loginFor` states the same rule), so it is no account and no tile of its own
    /// (user report 9.11.2026: one Instagram account in three tiles, one of them a single chat whose row was attributed
    /// before the login list arrived). Several logins keep the entry for the chats no login claims.
    static func ohneRestEintrag(_ eintraege: [ServiceLoginRef], eindeutig: (String) -> Bool) -> [ServiceLoginRef] {
        eintraege.filter { eintrag in
            guard eintrag.loginID == nil, eindeutig(eintrag.network.rawValue) else { return true }
            return eintraege.filter { $0.network == eintrag.network && $0.loginID != nil }.count != 1
        }
    }

    /// What a web tile is called: its own name, else its service with "Web" ("Slack Web"), so a web account the rule
    /// could not pair reads as the web side of that service, not as the service itself.
    public static func webName(_ konto: Account) -> String {
        if let eigener = eigenerName(konto) { return eigener }
        let network = Network(serviceID: konto.serviceID, host: konto.startURL?.host)
        return "\(network?.displayName ?? konto.service?.name ?? konto.displayName) Web"
    }

    /// The line under a web tile when its service has several tiles: its own name, else the first part of its address
    /// when that tells it apart from the service's other web accounts ("labor-eins" for two Slack workspaces), else
    /// "Web".
    public static func webUnterscheidung(_ konto: Account, neben andere: [Account]) -> String {
        if let eigener = eigenerName(konto) { return eigener }
        func kurz(_ konto: Account) -> String? {
            guard let teil = konto.startURL?.host?.split(separator: ".").first.map(String.init),
                  !["www", "web", "app"].contains(teil.lowercased()) else { return nil }
            return teil
        }
        if let eigenerHost = kurz(konto), !andere.contains(where: { $0.id != konto.id && kurz($0) == eigenerHost }),
           andere.contains(where: { $0.id != konto.id }) {
            return eigenerHost
        }
        return "Web"
    }

    /// The web account's own name; nil when it only repeats its service.
    public static func eigenerName(_ konto: Account) -> String? {
        eigenerName(konto, network: Network(serviceID: konto.serviceID, host: konto.startURL?.host))
    }

    /// The web account's name when it says something about the account. The name the app gave it on creation
    /// ("WhatsApp", "WhatsApp Web") only repeats the service: such an account is the service's account.
    static func eigenerName(_ konto: Account, network: Network?) -> String? {
        let schluessel = DienstPaarungRegel.kontenSchluessel(konto.displayName)
        let dienstNamen = [konto.service?.name, network?.displayName].compactMap { $0 }
        let standard = Set(dienstNamen.flatMap { [$0, "\($0) Web"] }.map { DienstPaarungRegel.kontenSchluessel($0) })
        return schluessel.isEmpty || standard.contains(schluessel) ? nil : konto.displayName
    }
}

public extension Array where Element == DienstEintrag {
    /// The account name under a tile is only needed when the service has more than one account: two tiles of one
    /// service must be told apart, a single one reads best as just the service. The rule from "Stumm/Kontoname".
    func zeigtKontonamen(_ kachel: DienstEintrag?) -> Bool {
        guard let kachel else { return false }
        return filter { $0.dienstSchluessel == kachel.dienstSchluessel }.count > 1
    }
}
