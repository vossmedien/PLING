import Foundation
import MNCore

/// What follows from a tile's two sides: slot moves, counters, link offers and what a removal touches. The app only
/// applies these results, so each rule is stated once and tested without a view.
public extension DienstEintrag {
    /// The unread number of the tile. A tile with a native side counts its chats and nothing else, so opening a chat
    /// and "Alles als gelesen markieren" bring it to zero. Its web page shows the same account, and the service's own
    /// counter also holds what the app cannot read away: a chat the bridge has no room for, a reaction, a followed
    /// chat whose receipt stays private, a notification that is no message. Added on top, that left a number nothing
    /// in the app could clear (#78). A web-only tile has no chats; there the page's counter is the number.
    func ungelesen(nativ: (ServiceLoginRef) -> Int, web: (UUID) -> Int) -> Int {
        if let eintrag = self.nativ { return nativ(eintrag) }
        return webKontoIDs.reduce(0) { $0 + web($1) }
    }

    /// Every web account this tile shows: the leading one and its copies.
    var webKontoIDs: Set<UUID> { Set(([konto].compactMap { $0 } + weitereKonten).map(\.id)) }

    /// The slot move that keeps this tile's place when its native side leaves: the tile falls back to its web slot.
    /// Empty when the tile has no pair to split.
    var trennAbbildung: [String: String] {
        guard hatBeideSeiten, let konto else { return [:] }
        return [id: RailSlot.account(konto.id).id]
    }
}

public enum DienstKachelRegeln {
    /// Web slot → tile slot for every web account that is part of a tile it does not name: the web side of a proven
    /// pair and every older copy of a web account. Applying it once moves their place and folder membership onto the
    /// tile they belong to. A pair the rule only assumed (rule 4, 1:1) is left out: the web tile keeps its place for the
    /// day the tile splits again (review N-1).
    public static func zusammenfuehrung(_ kacheln: [DienstEintrag]) -> [String: String] {
        var mapping: [String: String] = [:]
        for kachel in kacheln {
            var konten = kachel.weitereKonten
            if kachel.paarungBelegt, let eigenes = kachel.konto { konten.append(eigenes) }
            for konto in konten {
                let alt = RailSlot.account(konto.id).id
                if alt != kachel.id { mapping[alt] = kachel.id }
            }
        }
        return mapping
    }

    /// The web accounts whose page counter adds to no unread number: those on a tile with a native side
    /// (`DienstEintrag.ungelesen`). The tile, its folder, the Dock and the menu bar leave them out alike.
    public static func webOhneZaehler(_ kacheln: [DienstEintrag]) -> Set<UUID> {
        kacheln.reduce(into: Set<UUID>()) { ohne, kachel in
            if kachel.hatNativ { ohne.formUnion(kachel.webKontoIDs) }
        }
    }

    /// The unread sum of a folder: every service and login once, plus the web counter of each web-only tile. A web
    /// account on a tile with a native side adds nothing, wherever its own slot still stands.
    public static func ordnerUngelesen(slotIDs: [String], kacheln: [DienstEintrag],
                                       nativ: ([ServiceLoginRef]) -> Int, web: (UUID) -> Int) -> Int {
        var eintraege: [ServiceLoginRef] = []
        var konten = Set<UUID>()
        for id in slotIDs {
            guard let slot = RailSlot(id: id) else { continue }
            switch slot {
            case .service(let network): eintraege.append(ServiceLoginRef(network: network))
            case .login(let network, let loginID): eintraege.append(ServiceLoginRef(network: network, loginID: loginID))
            case .account(let kontoID): konten.insert(kontoID)
            case .messages: break
            }
            if let kachel = kacheln.first(where: { $0.id == id }) { konten.formUnion(kachel.webKontoIDs) }
        }
        return nativ(eintraege) + konten.subtracting(webOhneZaehler(kacheln)).reduce(0) { $0 + web($1) }
    }

    /// The tiles this one can be linked with by hand ("Web-Konto zuordnen …"): the other side of the same service that
    /// has no partner yet. A web account whose page named its account identity is left out: the identity already
    /// decided it is another account than every login it did not pair with.
    public static func verknuepfbar(mit kachel: DienstEintrag, in kacheln: [DienstEintrag],
                                    webKennung: [UUID: String] = [:]) -> [DienstEintrag] {
        guard !kachel.hatBeideSeiten else { return [] }
        return kacheln.filter {
            $0.id != kachel.id && $0.dienstSchluessel == kachel.dienstSchluessel && !$0.hatBeideSeiten
                && ($0.hatNativ != kachel.hatNativ) && !beideBekannt(kachel, $0, webKennung)
        }
    }

    /// Both a web side and a native side of these two tiles name their account identity: then they are known to be
    /// two accounts (the same identity would have paired them).
    private static func beideBekannt(_ a: DienstEintrag, _ b: DienstEintrag, _ webKennung: [UUID: String]) -> Bool {
        guard let konto = a.konto ?? b.konto, let nativ = a.nativ ?? b.nativ, webKennung[konto.id] != nil else { return false }
        return DienstKennung.ausLogin(netzwerk: nativ.network.rawValue, loginID: nativ.loginID) != nil
    }

    /// The name of a tile's row in the settings list. With one tile of the service the service stands alone; with
    /// several, each row names its account — the bridge login, or the web account. A web-only tile must not read as
    /// the service itself: next to "Backseed - …" a second row "Slack" hid which account it was, while the first
    /// row's state line spoke of another web account than that row (build 1824, #73).
    /// - Parameters:
    ///   - dienst: the service's display name ("Slack").
    ///   - mehrere: the service has more than one tile, so the rows need telling apart.
    ///   - nativ: the bridge login's own name, nil for a login-less entry and for a web-only tile.
    ///   - web: the web account's own name (`DienstKacheln.webName`).
    public static func zeilenName(dienst: String, mehrere: Bool, nativ: String?, web: String?) -> String {
        guard mehrere else { return dienst }
        return nativ ?? web ?? dienst
    }

    /// The login that appeared since the connect sheet opened, if exactly one did.
    public static func neuesLogin(vorher: Set<String>, jetzt: [BridgeLogin]) -> BridgeLogin? {
        let neu = jetzt.filter { !vorher.contains($0.loginID) }
        return neu.count == 1 ? neu[0] : nil
    }
}

/// "Nativ verbinden …" on a web tile: the one connect attempt whose new login belongs to this web account. It lives
/// only as long as that attempt: a cancelled or closed dialog drops it, so a later unrelated login is never linked.
public struct NativVormerkung: Equatable, Sendable {
    public var konto: UUID
    public var dienst: String
    public var network: Network
    public var bekannteLogins: Set<String>

    public init(konto: UUID, dienst: String, network: Network, bekannteLogins: Set<String>) {
        self.konto = konto
        self.dienst = dienst
        self.network = network
        self.bekannteLogins = bekannteLogins
    }

    /// What survives the closing of the connect dialog: only a note of an attempt that ended in a login.
    public func nachDialog(erfolgreich: Bool) -> NativVormerkung? { erfolgreich ? self : nil }
}

/// Everything one remove choice does to a tile. The rail executes the plan; the plan itself is a plain value.
public struct DienstEntfernenPlan: Equatable, Sendable {
    public var webKonto: UUID?
    /// The login to end. Nil with `ganzerDienst` ends the whole service entry.
    public var login: ServiceLoginRef?
    public var ganzerDienst: Bool
    /// Slot moves to apply before anything is removed, so the surviving side keeps place and folder.
    public var slotAbbildung: [String: String]
    /// The explicit destructive choice: the native side leaves its rooms and drops this device's data instead of
    /// only hiding them. Without it, ending the native side hides the chats until the same login returns.
    public var datenLoeschen = false

    public static func bauen(_ seite: DienstEntfernenSeite, kachel: DienstEintrag?, nativEntfernbar: Bool,
                             datenLoeschen: Bool = false) -> DienstEntfernenPlan {
        let betrifft = DienstEntfernenRegel.betrifft(seite)
        var plan = DienstEntfernenPlan(webKonto: nil, login: nil, ganzerDienst: false, slotAbbildung: [:])
        if betrifft.web { plan.webKonto = kachel?.konto?.id }
        if betrifft.nativ, nativEntfernbar {
            plan.datenLoeschen = datenLoeschen
            if let nativ = kachel?.nativ, nativ.loginID != nil { plan.login = nativ } else { plan.ganzerDienst = true }
            // Only the native side leaves: the web side stays on its own tile at the same place.
            if !betrifft.web { plan.slotAbbildung = kachel?.trennAbbildung ?? [:] }
        }
        return plan
    }
}
