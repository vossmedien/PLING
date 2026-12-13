import Foundation

/// Which side of a service a tile opens by default.
public enum DienstAnsicht: String, Codable, Sendable, CaseIterable {
    case chat
    case web
}

/// One account of one service, as the pairing rule sees it: the bridge login or the web account. The rule itself
/// knows neither bridges nor web views, so both platforms can use it and it can be tested without either.
public struct DienstKonto: Hashable, Sendable {
    public enum Seite: String, Codable, Sendable {
        case nativ
        case web
    }

    public var seite: Seite
    /// The service in the app's own spelling ("instagram", "nextcloudtalk", …). Only accounts of one service pair.
    public var netzwerk: String
    /// Stable identity on its own side: the bridge login ID, or the web account's UUID string.
    public var kennung: String
    /// What the service calls the account. Tells several accounts of one service apart. Nil (or empty) for an
    /// account whose name says nothing about the account, such as a web account still called after its service.
    public var name: String?
    /// A pairing the user made by hand. The same value on both sides pairs them even when the names differ.
    public var verknuepft: String?
    /// The account identity (`DienstKennung`): phone number digits or the service's user ID, known on the bridge side
    /// from the login ID and on the web side from the page. Nil when unknown. Never shown, logged or reported.
    public var kontoKennung: String?

    public init(seite: Seite, netzwerk: String, kennung: String, name: String? = nil, verknuepft: String? = nil,
                kontoKennung: String? = nil) {
        self.seite = seite
        self.netzwerk = netzwerk
        self.kennung = kennung
        self.name = name
        self.verknuepft = verknuepft
        self.kontoKennung = kontoKennung
    }
}

/// One tile: a service account and, when both sides belong together, the other side of the same account.
public struct DienstPaarung: Hashable, Sendable {
    public var netzwerk: String
    public var nativ: DienstKonto?
    public var web: DienstKonto?
    /// Further web accounts that are provably the same account as `web`: the same account identity, or linked to the
    /// same login (older builds stored a new linked copy per sign-in). They share the tile, never a tile of their own.
    public var weitereWeb: [DienstKonto]
    /// The pairing has a proof: the account identity, a link the user gave, or an equal account name. A tile two
    /// sides were only assumed for (rule 4, 1:1) is not `belegt`: it shows one tile but must not move the web slot.
    public var paarungBelegt: Bool

    public init(netzwerk: String, nativ: DienstKonto? = nil, web: DienstKonto? = nil, weitereWeb: [DienstKonto] = [],
                paarungBelegt: Bool = false) {
        self.netzwerk = netzwerk
        self.nativ = nativ
        self.web = web
        self.weitereWeb = weitereWeb
        self.paarungBelegt = paarungBelegt
    }

    /// Both sides exist: the tile offers Chat and Web.
    public var hatBeideSeiten: Bool { nativ != nil && web != nil }
}

/// The one place that decides which web account and which bridge login are the same service. Both the Mac rail and
/// the iPhone service row ask this rule instead of deduplicating by service name on their own.
public enum DienstPaarungRegel {
    /// The link value of a web account the user separated from its login: it never pairs by itself again.
    public static let getrennt = "-"
    /// The link value of a web account whose page named another account than its linked login (review R2-1). Like
    /// `getrennt` for links, names and the 1:1 rule, but the identity rule still pairs it once the page names a login's
    /// identity again. Set by the app, never by the user.
    public static let anderesKonto = "≠"

    /// A link value that pairs with nothing by itself.
    static func ohnePartner(_ link: String?) -> Bool { link == getrennt || link == anderesKonto }

    /// Groups accounts into tiles: exactly one tile per account, and a login gets at most one web account (user rule
    /// 8.11.2026: pair 1:1; every further web account is an account of its own). Better a visible separate tile than
    /// a wrong merge:
    ///
    /// 1. The account identity (`kontoKennung`, see `DienstKennung`): a web account whose page names the same phone
    ///    number or user ID as a login is that login's web side. Several web accounts with the same identity are
    ///    one account (copies); the newest leads, the others ride on its tile.
    /// 2. A link the user (or "Im Web anmelden" on a tile) made, unless both identities are known and differ (review
    ///    R2-1: the web view now holds another account than the linked login). Several web accounts linked to the same login are that
    ///    login's web account (copies an older build stored per sign-in); the newest leads. Nothing else proves that
    ///    two web accounts are one: an equal default name ("WhatsApp Web", "Slack") never does, so two Slack
    ///    workspaces or two Mattermost servers stay two tiles.
    /// 3. Matching account names pair, unless both identities are known and differ.
    /// 4. When `eindeutig` says the service's login list is known and holds at most one active login, and the service
    ///    has exactly one web account, the two pair, unless both identities are known and differ. A login without
    ///    chats is not in the input, so without that knowledge nothing is guessed. The pairing is never stored: when
    ///    the service gains a second login or web account, the tile splits again.
    /// 5. Everything else stands alone, and the tile offers "Web-Konto zuordnen …". "Verknüpfung trennen"
    ///    (`getrennt`) keeps a web account out of every rule.
    ///
    /// The input order is kept: a tile appears where its first account appeared.
    public static func kacheln(_ konten: [DienstKonto], eindeutig: (String) -> Bool = { _ in false }) -> [DienstPaarung] {
        var belegt = Array(repeating: false, count: konten.count)
        var partner = [Int: Int]()
        /// Pairs with a proof: an identity, a link or an equal name. Only these may move a web slot onto the tile.
        var bewiesen = Set<Int>()

        func paare(_ a: Int, _ b: Int, belegt beweis: Bool) {
            partner[a] = b
            partner[b] = a
            belegt[a] = true
            belegt[b] = true
            if beweis {
                bewiesen.insert(a)
                bewiesen.insert(b)
            }
        }
        /// Two accounts whose identities are both known and differ are two accounts, whatever their names say.
        /// The identity each account stands for: its own, or for the leading copy of a group the identity a copy named.
        var wirksameKennung = konten.map(\.kontoKennung)
        func widersprechen(_ a: Int, _ b: Int) -> Bool {
            guard let eins = wirksameKennung[a], let zwei = wirksameKennung[b] else { return false }
            return eins != zwei
        }

        // A web account the user separated stays alone: no rule may pair it.
        for (index, konto) in konten.enumerated() where konto.seite == .web && konto.verknuepft == getrennt {
            belegt[index] = true
        }

        // Copies: web accounts of one service that are one account: the same identity, or linked to the same login
        // while no two known identities contradict (review R3-1: a copy whose page has not named its identity yet
        // stays with the one that did, so the rail does not gain a tile until the second page loads). The newest
        // stands for all; the others ride on its tile and take part in no pairing.
        var kopieVon = [Int: Int]()
        var gruppen: [String: [Int]] = [:]
        var reihenfolge: [String] = []
        func aufnehmen(_ index: Int, in schluessel: String) {
            if gruppen[schluessel] == nil { reihenfolge.append(schluessel) }
            gruppen[schluessel, default: []].append(index)
        }
        let freieWeb = konten.indices.filter { konten[$0].seite == .web && !belegt[$0] }
        for index in freieWeb {
            guard let kennung = konten[index].kontoKennung else { continue }
            aufnehmen(index, in: konten[index].netzwerk + "\u{1F}k\u{1F}" + kennung)
        }
        for index in freieWeb where konten[index].kontoKennung == nil {
            guard let link = konten[index].verknuepft, !ohnePartner(link) else { continue }
            let netzwerk = konten[index].netzwerk
            // Identity groups holding a web account with the same link: exactly one is the account it belongs to.
            let mitLink = Set(reihenfolge.filter { schluessel in
                schluessel.hasPrefix(netzwerk + "\u{1F}k\u{1F}")
                    && (gruppen[schluessel] ?? []).contains { konten[$0].verknuepft == link }
            })
            if mitLink.count == 1, let ziel = mitLink.first {
                aufnehmen(index, in: ziel)
            } else if mitLink.isEmpty {
                aufnehmen(index, in: netzwerk + "\u{1F}v\u{1F}" + link)
            }
            // Several identities behind one link contradict each other: nothing proves which one this copy is.
        }
        for schluessel in reihenfolge {
            gruppen[schluessel]?.sort()
        }
        for schluessel in reihenfolge {
            guard let gruppe = gruppen[schluessel], gruppe.count > 1 else { continue }
            let fuehrend = gruppe[gruppe.count - 1]
            for index in gruppe where index != fuehrend {
                kopieVon[index] = fuehrend
                belegt[index] = true
            }
            if wirksameKennung[fuehrend] == nil { wirksameKennung[fuehrend] = gruppe.lazy.compactMap { konten[$0].kontoKennung }.first }
        }

        // 1. The same account identity on both sides.
        for index in konten.indices where !belegt[index] && konten[index].seite == .nativ {
            guard let kennung = wirksameKennung[index] else { continue }
            if let web = konten.indices.first(where: {
                !belegt[$0] && konten[$0].seite == .web && konten[$0].netzwerk == konten[index].netzwerk
                    && wirksameKennung[$0] == kennung
            }) {
                paare(index, web, belegt: true)
            }
        }

        // 2. A link pairs its two sides.
        for (index, konto) in konten.enumerated() where konto.verknuepft != nil && !ohnePartner(konto.verknuepft) {
            guard !belegt[index], let link = konto.verknuepft else { continue }
            if let partnerIndex = konten.indices.first(where: {
                $0 != index && !belegt[$0] && konten[$0].netzwerk == konto.netzwerk
                    && konten[$0].seite != konto.seite && konten[$0].verknuepft == link
                    && !widersprechen(index, $0)
            }) {
                paare(index, partnerIndex, belegt: true)
            }
        }

        // 3. Several accounts of one service: a matching name still pairs, a different one keeps its own tile.
        for index in konten.indices where !belegt[index] {
            let konto = konten[index]
            // Only a native account looks for a web partner; a web account waits for its native pass.
            guard konto.seite == .nativ else { continue }
            let schluessel = kontenSchluessel(konto.name)
            guard !schluessel.isEmpty else { continue }
            if let partnerIndex = konten.indices.first(where: {
                $0 != index && !belegt[$0] && konten[$0].netzwerk == konto.netzwerk
                    && konten[$0].seite != konto.seite && kontenSchluessel(konten[$0].name) == schluessel
                    && !widersprechen(index, $0) && konten[$0].verknuepft != anderesKonto
            }) {
                paare(index, partnerIndex, belegt: true)
            }
        }

        // 4. One login and one web account of a service with a known login list: the same account, 1:1. A copy is no
        // second account, nor is one the user separated (that one is explicitly another); a paired one is.
        for netzwerk in uniqueValues(konten.map(\.netzwerk)) where eindeutig(netzwerk) {
            let web = konten.indices.filter {
                konten[$0].netzwerk == netzwerk && konten[$0].seite == .web && kopieVon[$0] == nil
                    && !ohnePartner(konten[$0].verknuepft)
            }
            let nativ = konten.indices.filter { konten[$0].netzwerk == netzwerk && konten[$0].seite == .nativ }
            guard web.count == 1, let nativIndex = einziger(nativ, in: konten), !belegt[web[0]], !belegt[nativIndex],
                  !widersprechen(nativIndex, web[0]) else { continue }
            paare(nativIndex, web[0], belegt: false)
        }

        // 5. What is left stands alone; paired accounts become one tile at the place of their first side. A copy of
        // a web account is no tile: it rides on the tile of the copy that leads.
        var ergebnis: [DienstPaarung] = []
        var stelle = [Int: Int]() // web account index → its tile
        var gesetzt = Array(repeating: false, count: konten.count)
        for index in konten.indices where !gesetzt[index] && kopieVon[index] == nil {
            gesetzt[index] = true
            let konto = konten[index]
            guard let partnerIndex = partner[index], !gesetzt[partnerIndex] else {
                var kachel = DienstPaarung(netzwerk: konto.netzwerk)
                if konto.seite == .nativ { kachel.nativ = konto } else { kachel.web = konto; stelle[index] = ergebnis.count }
                ergebnis.append(kachel)
                continue
            }
            gesetzt[partnerIndex] = true
            let anderes = konten[partnerIndex]
            var kachel = DienstPaarung(netzwerk: konto.netzwerk, paarungBelegt: bewiesen.contains(index))
            if konto.seite == .nativ { kachel.nativ = konto; kachel.web = anderes } else { kachel.web = konto; kachel.nativ = anderes }
            stelle[konto.seite == .web ? index : partnerIndex] = ergebnis.count
            ergebnis.append(kachel)
        }
        for (index, fuehrend) in kopieVon.sorted(by: { $0.key < $1.key }) {
            guard let platz = stelle[fuehrend] else { continue }
            ergebnis[platz].weitereWeb.append(konten[index])
        }
        return ergebnis
    }

    /// The only native entry, or the only named one beside a nameless remainder; nil when there is a choice.
    private static func einziger(_ nativ: [Int], in konten: [DienstKonto]) -> Int? {
        if nativ.count == 1 { return nativ[0] }
        let benannt = nativ.filter { !kontenSchluessel(konten[$0].name).isEmpty }
        return benannt.count == 1 && nativ.count == 2 ? benannt[0] : nil
    }

    /// What tells two accounts apart. Case, spaces, an e-mail domain and a shortened workspace name do not; a phone
    /// number and the shortened "…1234" form of it do not either.
    public static func kontenSchluessel(_ raw: String?) -> String {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else {
            return ""
        }
        if let at = text.firstIndex(of: "@"), at != text.startIndex { text = String(text[..<at]) }
        if let dot = text.firstIndex(of: "."), text.distance(from: text.startIndex, to: dot) >= 3 {
            text = String(text[..<dot])
        }
        let zeichen = text.filter { $0.isLetter || $0.isNumber }
        guard !zeichen.isEmpty else { return "" }
        if text.hasPrefix("…") || zeichen.allSatisfy(\.isNumber) { return String(zeichen.suffix(4)) }
        return zeichen
    }

    /// The setting key of one account. A login key wins over the whole service, so a second account can differ.
    public static func einstellungsSchluessel(netzwerk: String, kennung: String? = nil) -> String {
        guard let kennung, !kennung.isEmpty else { return netzwerk }
        return "\(netzwerk)/\(kennung)"
    }

    /// Only a native account looks for a web partner; a web account waits for its native pass.
    private static func uniqueValues<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }
}
