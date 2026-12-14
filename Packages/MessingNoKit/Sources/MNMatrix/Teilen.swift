import Foundation

// MARK: - Standort

/// A point on the map as MSC3488 wants it: `geo:<lat>,<lon>` with a comma, never a semicolon.
/// The value is also what Apple Maps and every bridge read, so the app keeps one rule for building and
/// reading instead of formatting numbers in views.
public struct GeoPunkt: Hashable, Sendable, Codable {
    public let breite: Double
    public let laenge: Double

    public init?(breite: Double, laenge: Double) {
        guard breite.isFinite, laenge.isFinite,
              (-90...90).contains(breite), (-180...180).contains(laenge) else { return nil }
        self.breite = breite
        self.laenge = laenge
    }

    /// `geo:52.516275,13.377704`; six decimals are about 10 cm and enough for every messenger.
    public var geoURI: String { "geo:\(Self.zahl(breite)),\(Self.zahl(laenge))" }

    /// Apple Maps understands `ll` together with an optional label (`q`). Both apps open the same URL.
    /// `URLComponents` encodes `&`, `=`, `+`, `?` and `#` inside the label; a description from another account
    /// therefore cannot add or replace a query item and send the reader to a different place than the pin.
    public func kartenURL(titel: String? = nil) -> URL? {
        var komponenten = URLComponents()
        komponenten.scheme = "https"
        komponenten.host = "maps.apple.com"
        var eintraege = [URLQueryItem(name: "ll", value: "\(Self.zahl(breite)),\(Self.zahl(laenge))")]
        if let titel {
            let sauber = Fremdtext.saeubere(titel, grenze: Fremdtext.standortGrenze)
            if !sauber.isEmpty { eintraege.append(URLQueryItem(name: "q", value: sauber)) }
        }
        komponenten.queryItems = eintraege
        return komponenten.url
    }

    /// A geo URI from any client: `geo:lat,lon`, with optional `;u=` and `?z=` parameters, also with spaces.
    /// Nil rather than a guessed point when the text is not a valid coordinate.
    public static func parse(_ uri: String) -> GeoPunkt? {
        let text = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("geo:") else { return nil }
        var rest = String(text.dropFirst(4))
        if let frage = rest.firstIndex(of: "?") { rest = String(rest[..<frage]) }
        if let semikolon = rest.firstIndex(of: ";") { rest = String(rest[..<semikolon]) }
        let teile = rest.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        // Exactly latitude, longitude and optionally altitude. More parts are a comma-decimal number or a
        // different syntax and must not be guessed into a plausible-looking point.
        guard teile.count == 2 || teile.count == 3 else { return nil }
        guard teile.allSatisfy({ !$0.isEmpty && Double($0).map(\.isFinite) == true }) else { return nil }
        guard let breite = Double(teile[0]), let laenge = Double(teile[1]) else { return nil }
        return GeoPunkt(breite: breite, laenge: laenge)
    }

    /// "52,516275° N · 13,377704° O" for a card under the map.
    public var text: String {
        let ns = breite >= 0 ? "N" : "S"
        let ow = laenge >= 0 ? "O" : "W"
        return "\(Self.zahl(abs(breite), stellen: 5))° \(ns) · \(Self.zahl(abs(laenge), stellen: 5))° \(ow)"
    }

    /// Locale-independent: a comma would break the geo URI on a German system.
    static func zahl(_ wert: Double, stellen: Int = 6) -> String {
        var text = String(format: "%.\(stellen)f", locale: Locale(identifier: "en_US_POSIX"), wert)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}

// MARK: - Kontakt (vCard)
/// When a received contact card may be fetched. The pinned SDK's file call writes the whole file to disk and
/// reports its size only afterwards; it does not stream. A hard 256-KB bound therefore needs a declared size:
/// a card without one (or one above the limit) is not fetched at all.
public enum KontaktAnhang {
    public static func darfLaden(deklariert: Int64?) -> Bool {
        guard let deklariert, deklariert > 0 else { return false }
        return deklariert <= Int64(Kontaktkarte.maxBytes)
    }
}

/// One contact as the bridges exchange it: a vCard file with a name and the fields the user kept.
/// vCard 3.0 is the common denominator WhatsApp, Signal and Apple Contacts read; vCard 4.0 incoming parses too.
public struct Kontaktkarte: Hashable, Sendable {
    /// A contact card is a few hundred bytes. Bound before reading, so a hostile or broken file cannot make the
    /// app load megabytes for a row the reader may not even open.
    public static let maxBytes = 256 * 1024
    /// The fields the card shows; saving a received card keeps the same set, so display and address book agree.
    public static let maxTelefon = 3
    public static let maxEmail = 2
    /// A file may carry several cards; a pocket address book is not a message attachment.
    public static let maxKarten = 20

    public var vorname: String
    public var nachname: String
    public var telefon: [String]
    public var email: [String]
    public var organisation: String
    /// Numbers and addresses the card does not show because of the caps above; the card says "und N weitere".
    public var telefonWeitere: Int
    public var emailWeitere: Int

    public init(vorname: String = "", nachname: String = "", telefon: [String] = [],
                email: [String] = [], organisation: String = "",
                telefonWeitere: Int = 0, emailWeitere: Int = 0) {
        self.vorname = vorname
        self.nachname = nachname
        self.telefon = telefon
        self.email = email
        self.organisation = organisation
        self.telefonWeitere = telefonWeitere
        self.emailWeitere = emailWeitere
    }

    public var name: String {
        let teile = [vorname, nachname].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return teile.isEmpty ? organisation : teile.joined(separator: " ")
    }

    public var istLeer: Bool {
        name.isEmpty && telefon.isEmpty && email.isEmpty
    }

    /// The file name the bridge uses; WhatsApp writes "<DisplayName>.vcf".
    public var dateiName: String {
        let roh = name.isEmpty ? "Kontakt" : name
        let sicher = roh.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(sicher).vcf"
    }

    /// vCard 3.0 with CRLF. Only what the user kept is written; an empty phone never becomes an empty field.
    public func vcard() -> String {
        var zeilen = ["BEGIN:VCARD", "VERSION:3.0"]
        let n = "\(Self.escape(nachname));\(Self.escape(vorname));;;"
        zeilen.append("N:\(n)")
        if !name.isEmpty { zeilen.append("FN:\(Self.escape(name))") }
        if !organisation.isEmpty { zeilen.append("ORG:\(Self.escape(organisation))") }
        for nummer in telefon where !nummer.isEmpty { zeilen.append("TEL;TYPE=CELL:\(Self.escape(nummer))") }
        for adresse in email where !adresse.isEmpty { zeilen.append("EMAIL;TYPE=INTERNET:\(Self.escape(adresse))") }
        zeilen.append("END:VCARD")
        return zeilen.joined(separator: "\r\n") + "\r\n"
    }

    /// Every card in a text. WhatsApp joins several cards with a newline, so the parser must not stop at the first.
    /// The text is bounded first (bytes, not characters) and the card list is capped; a file nobody checked cannot
    /// become an unbounded parse.
    public static func karten(aus text: String) -> [Kontaktkarte] {
        let zeilen = entfalte(bytePrefix(text, maxBytes: maxBytes))
        var karten: [Kontaktkarte] = []
        var aktuell: [String: [String]] = [:]
        var sammelt = false
        for zeile in zeilen {
            let upper = zeile.uppercased()
            if upper.hasPrefix("BEGIN:VCARD") {
                if karten.count >= maxKarten { break }
                sammelt = true
                aktuell = [:]
                continue
            }
            if upper.hasPrefix("END:VCARD") {
                if sammelt, let karte = baue(aktuell) { karten.append(karte) }
                sammelt = false
                aktuell = [:]
                continue
            }
            guard sammelt, let doppelpunkt = zeile.firstIndex(of: ":") else { continue }
            let kopf = String(zeile[..<doppelpunkt])
            let wert = String(zeile[zeile.index(after: doppelpunkt)...])
            // `item1.TEL;TYPE=CELL` → `TEL`
            let feld = kopf.split(separator: ";").first.map(String.init) ?? kopf
            let name = feld.split(separator: ".").last.map(String.init)?.uppercased() ?? feld.uppercased()
            aktuell[name, default: []].append(wert)
        }
        return karten
    }

    /// The first `maxBytes` UTF-8 bytes, decoded. A scalar cut at the boundary becomes U+FFFD instead of
    /// aborting the parse; the caller counts bytes, never characters.
    public static func bytePrefix(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        return String(decoding: text.utf8.prefix(maxBytes), as: UTF8.self)
    }

    /// A single card, nil when the text carries none.
    public static func karte(aus text: String) -> Kontaktkarte? { karten(aus: text).first }

    private static func baue(_ felder: [String: [String]]) -> Kontaktkarte? {
        var vorname = "", nachname = "", organisation = ""
        if let n = felder["N"]?.first {
            let teile = teile(n, bei: ";")
            nachname = entescape(teile.count > 0 ? teile[0] : "")
            vorname = entescape(teile.count > 1 ? teile[1] : "")
        }
        if vorname.isEmpty, nachname.isEmpty, let fn = felder["FN"]?.first {
            let name = entescape(fn)
            let teile = name.split(separator: " ", maxSplits: 1).map(String.init)
            if teile.count > 1 { vorname = teile[0]; nachname = teile[1] } else { vorname = name }
        }
        if let org = felder["ORG"]?.first {
            organisation = entescape(teile(org, bei: ";").first ?? "")
        }
        // A vCard is foreign text like any message: clean and cap every field before it reaches a view or the
        // address book.
        vorname = Fremdtext.saeubere(vorname, grenze: Fremdtext.kontaktGrenze)
        nachname = Fremdtext.saeubere(nachname, grenze: Fremdtext.kontaktGrenze)
        organisation = Fremdtext.saeubere(organisation, grenze: Fremdtext.kontaktGrenze)
        let alleTelefon = (felder["TEL"] ?? []).map {
            Fremdtext.saeubere(entescape($0), grenze: Fremdtext.nummerGrenze)
        }.filter { !$0.isEmpty }
        let alleEmail = (felder["EMAIL"] ?? []).map {
            Fremdtext.saeubere(entescape($0), grenze: Fremdtext.nummerGrenze)
        }.filter { !$0.isEmpty }
        let karte = Kontaktkarte(vorname: vorname, nachname: nachname,
                                 telefon: Array(alleTelefon.prefix(maxTelefon)),
                                 email: Array(alleEmail.prefix(maxEmail)),
                                 organisation: organisation,
                                 telefonWeitere: max(0, alleTelefon.count - maxTelefon),
                                 emailWeitere: max(0, alleEmail.count - maxEmail))
        return karte.istLeer && alleTelefon.isEmpty && alleEmail.isEmpty ? nil : karte
    }

    /// A folded line continues on the next one; vCard 2.1/3.0 fold after 75 octets, 4.0 anywhere.
    private static func entfalte(_ text: String) -> [String] {
        var zeilen: [String] = []
        for roh in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if roh.hasPrefix(" ") || roh.hasPrefix("\t"), !zeilen.isEmpty {
                zeilen[zeilen.count - 1] += String(roh.dropFirst())
            } else {
                zeilen.append(roh)
            }
        }
        return zeilen
    }

    /// Escaping for vCard 3.0: backslash, semicolon, comma and line break.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Splits a vCard value at an unescaped separator: `A\; B;C` has two fields, not three.
    static func teile(_ text: String, bei trenner: Character) -> [String] {
        var teile: [String] = []
        var aktuell = ""
        var index = text.startIndex
        while index < text.endIndex {
            let zeichen = text[index]
            if zeichen == "\\" {
                aktuell.append(zeichen)
                let naechster = text.index(after: index)
                if naechster < text.endIndex {
                    aktuell.append(text[naechster])
                    index = text.index(after: naechster)
                    continue
                }
                index = naechster
                continue
            }
            if zeichen == trenner {
                teile.append(aktuell)
                aktuell = ""
            } else {
                aktuell.append(zeichen)
            }
            index = text.index(after: index)
        }
        teile.append(aktuell)
        return teile
    }

    static func entescape(_ text: String) -> String {
        var ergebnis = ""
        var index = text.startIndex
        while index < text.endIndex {
            let zeichen = text[index]
            if zeichen == "\\", text.index(after: index) < text.endIndex {
                let naechstes = text[text.index(after: index)]
                switch naechstes {
                case "n", "N": ergebnis.append("\n")
                case "\\", ";", ",": ergebnis.append(naechstes)
                default: ergebnis.append(naechstes)
                }
                index = text.index(index, offsetBy: 2)
                continue
            }
            ergebnis.append(zeichen)
            index = text.index(after: index)
        }
        return ergebnis.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Umfrage

/// One poll as MSC3381 carries it: the question, the answers, the kind and the votes per sender.
/// The state rules live here, so the card, the vote and the tests read the same decision.
public struct Umfrage: Hashable, Sendable {
    public struct Option: Hashable, Sendable, Identifiable {
        public let id: String
        public let text: String

        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    public let frage: String
    public let optionen: [Option]
    /// 1 for a single choice, more for a multi-choice poll.
    public let maxAuswahl: Int
    /// `m.poll.undisclosed`: results stay hidden until the reader voted or the poll ended.
    public let verdeckt: Bool
    /// Answer id → senders who chose it: the SDK's `votes` shape (matrix-sdk-ui `PollResult.votes`).
    public let stimmen: [String: [String]]
    public let ende: Date?
    public let bearbeitet: Bool

    public init(frage: String, optionen: [Option], maxAuswahl: Int = 1, verdeckt: Bool = false,
                stimmen: [String: [String]] = [:], ende: Date? = nil, bearbeitet: Bool = false) {
        self.frage = Fremdtext.saeubere(frage, grenze: Fremdtext.umfrageGrenze)
        // A hostile or broken poll can carry hundreds of answers or the same id twice. The card shows at most
        // twelve, each id once, each text bounded; duplicate ids would otherwise break the list identity.
        var gesehen = Set<String>()
        var sauber: [Option] = []
        for option in optionen.prefix(12) where !gesehen.contains(option.id) {
            gesehen.insert(option.id)
            sauber.append(Option(id: option.id,
                                 text: Fremdtext.saeubere(option.text, grenze: Fremdtext.umfrageGrenze)))
        }
        self.optionen = sauber
        self.maxAuswahl = max(1, min(maxAuswahl, max(1, sauber.count)))
        self.verdeckt = verdeckt
        self.stimmen = stimmen
        self.ende = ende
        self.bearbeitet = bearbeitet
    }

    public var mehrfach: Bool { maxAuswahl > 1 }

    public func istBeendet(jetzt: Date = Date()) -> Bool {
        guard let ende else { return false }
        return ende <= jetzt
    }

    public func eigeneStimmen(_ userID: String) -> [String] {
        optionen.map(\.id).filter { stimmen[$0]?.contains(userID) == true }
    }

    /// A disclosed poll shows results at once; an undisclosed one only after the reader voted or it ended.
    /// A reader who already voted must be able to change the vote, so the own selection is always visible.
    public func ergebnisseSichtbar(fuer userID: String, jetzt: Date = Date()) -> Bool {
        !verdeckt || istBeendet(jetzt: jetzt) || !eigeneStimmen(userID).isEmpty
    }

    /// Distinct senders who chose at least one answer; a retracted vote counts nobody.
    public var abstimmende: Int { Set(stimmen.values.flatMap { $0 }).count }

    public func stimmenzahl(_ optionID: String) -> Int { stimmen[optionID]?.count ?? 0 }

    /// Share of the voting people, 0…1. Zero voters is zero, not a division by zero.
    public func anteil(_ optionID: String) -> Double {
        guard abstimmende > 0 else { return 0 }
        return Double(stimmenzahl(optionID)) / Double(abstimmende)
    }

    /// The new selection to send, or the reason the tap changes nothing. An empty selection retracts the vote.
    public enum Stimmwechsel: Equatable, Sendable {
        case auswahl([String])
        case zuViele(Int)
        case beendet
    }

    public func stimmwechsel(_ optionID: String, eigene: [String], jetzt: Date = Date()) -> Stimmwechsel {
        guard !istBeendet(jetzt: jetzt) else { return .beendet }
        guard optionen.contains(where: { $0.id == optionID }) else { return .auswahl(eigene) }
        if eigene.contains(optionID) {
            return .auswahl(eigene.filter { $0 != optionID })
        }
        if maxAuswahl == 1 { return .auswahl([optionID]) }
        guard eigene.count < maxAuswahl else { return .zuViele(maxAuswahl) }
        return .auswahl(eigene + [optionID])
    }

    /// A new poll needs a question, 2…12 distinct non-empty answers and a selection bound inside them.
    public enum Fehler: String, Equatable, Sendable {
        case frageFehlt = "Bitte eine Frage eingeben."
        case zuWenigeOptionen = "Eine Umfrage braucht mindestens zwei Antworten."
        case zuVieleOptionen = "Mehr als 12 Antworten nimmt der Dienst nicht an."
        case leereOption = "Jede Antwort braucht Text."
        case doppelteOption = "Antworten müssen verschieden sein."
        case falscheAuswahl = "Die Auswahl passt nicht zu den Antworten."
    }

    public static func pruefe(frage: String, optionen: [String], maxAuswahl: Int) -> Fehler? {
        let frage = frage.trimmingCharacters(in: .whitespacesAndNewlines)
        if frage.isEmpty { return .frageFehlt }
        let sauber = optionen.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if sauber.count < 2 { return .zuWenigeOptionen }
        if sauber.count > 12 { return .zuVieleOptionen }
        if sauber.count != optionen.filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).count {
            return .leereOption
        }
        if Set(sauber).count != sauber.count { return .doppelteOption }
        if maxAuswahl < 1 || maxAuswahl > sauber.count { return .falscheAuswahl }
        return nil
    }
}

// MARK: - Was der Dienst wirklich kann

/// The location permission as the app sees it, without CoreLocation in the rule.
public enum StandortFreigabe: Equatable, Sendable {
    case unbekannt, erlaubt, verweigert
}

/// When the app may start locating. The coordinate is only fetched after the user tapped "Aktueller Standort",
/// never merely because the sheet opened with a permission already granted.
public enum StandortRegel {
    public static func startetOrtung(laeuft: Bool, freigabe: StandortFreigabe) -> Bool {
        laeuft && freigabe == .erlaubt
    }
}

/// The three additions of this branch, the same names the attachment menu uses.
public enum TeilenArt: String, CaseIterable, Sendable, Identifiable {
    case kontakt, standort, umfrage

    public var id: String { rawValue }

    public var titel: String {
        switch self {
        case .kontakt: "Kontakt"
        case .standort: "Standort"
        case .umfrage: "Umfrage"
        }
    }

    public var symbol: String {
        switch self {
        case .kontakt: "person.crop.circle"
        case .standort: "mappin.and.ellipse"
        case .umfrage: "chart.bar.doc.horizontal"
        }
    }
}

/// What one room's service can do with one kind of content. `moeglich == false` carries the honest reason,
/// so the menu can say why it does not offer it instead of failing after the tap.
public struct TeilenFaehigkeit: Equatable, Sendable {
    public let art: TeilenArt
    public let senden: Bool
    public let empfehlung: String

    public init(art: TeilenArt, senden: Bool, empfehlung: String) {
        self.art = art
        self.senden = senden
        self.empfehlung = empfehlung
    }
}

/// Capability rules from the pinned bridge sources (docs/TEILEN.md). A room's own `com.beeper.room_features`
/// wins where the bridge advertises the flag; a missing flag keeps the per-service default.
public enum TeilenKatalog {
    /// Whether a service passes an `m.location` through. WhatsApp, Telegram and Meta do; Signal converts it to a
    /// text link; Slack rejects it; X, Reddit, Discord and LinkedIn have no location in their DMs.
    public static func kannStandort(_ netzwerk: Network) -> Bool {
        switch netzwerk {
        case .whatsapp, .telegram, .messenger, .instagram, .signal, .matrix: true
        case .slack, .x, .reddit, .discord, .linkedin, .nextcloudtalk: false
        }
    }

    /// Whether a service carries `m.poll.start`/`m.poll.response`. Telegram, WhatsApp and Signal do; Meta skips
    /// poll metadata entirely; Slack, X, Reddit, Discord and LinkedIn have no polls in their chats.
    public static func kannUmfrage(_ netzwerk: Network) -> Bool {
        switch netzwerk {
        case .whatsapp, .telegram, .signal, .matrix: true
        case .messenger, .instagram, .slack, .x, .reddit, .discord, .linkedin, .nextcloudtalk: false
        }
    }

    /// Ending a poll needs the service to understand `m.poll.end`. Only Matrix does here; WhatsApp and Signal
    /// advertise `PollEnd` as unsupported, the others carry no poll at all.
    public static func kannUmfrageBeenden(_ netzwerk: Network) -> Bool {
        netzwerk == .matrix
    }

    /// A hidden-results poll (`m.poll.undisclosed`). WhatsApp and Signal advertise it as unsupported.
    public static func kannVerdeckteUmfrage(_ netzwerk: Network) -> Bool {
        netzwerk == .matrix
    }

    /// The most answers the service takes. Matches the bridges' `PollMaxOptions` (Telegram and WhatsApp 12,
    /// Signal 10); Matrix itself has no limit here.
    public static func maxOptionen(_ netzwerk: Network) -> Int {
        switch netzwerk {
        case .signal: 10
        case .whatsapp, .telegram: 12
        default: 12
        }
    }

    /// The room's own limit wins only when it is a positive number: `poll_max_options: 0` is "no limit given",
    /// not "zero answers". The result is always usable (2…12), so the create sheet can never offer 0.
    public static func maxOptionen(_ netzwerk: Network, bridge: BridgeRoomFeatures?) -> Int {
        let standard = maxOptionen(netzwerk)
        let vomDienst = bridge?.pollMaxOptions ?? 0
        return max(2, min(vomDienst > 0 ? vomDienst : standard, 12))
    }

    public static func faehigkeit(_ art: TeilenArt, netzwerk: Network,
                                  bridge: BridgeRoomFeatures? = nil) -> TeilenFaehigkeit {
        switch art {
        case .kontakt:
            // A vCard goes out as `m.file` with `text/vcard`; every bridge uploads a file. The card view only
            // appears where the service also sends a contact card back (WhatsApp, Signal).
            return .init(art: .kontakt, senden: true,
                         empfehlung: netzwerk == .matrix
                             ? "Der Kontakt geht als vCard-Datei in den Raum."
                             : "Der Kontakt geht als vCard-Datei an \(netzwerk.displayName). Empfangene Kontaktkarten zeigen WhatsApp und Signal als Karte.")
        case .standort:
            let erlaubt = bridge?.locationMessage ?? kannStandort(netzwerk)
            if !erlaubt {
                return .init(art: .standort, senden: false,
                             empfehlung: "\(netzwerk.displayName) überträgt in diesem Chat keinen Standort.")
            }
            if netzwerk == .signal {
                return .init(art: .standort, senden: true,
                             empfehlung: "Signal zeigt den Standort als Text mit Kartenlink, nicht als Karte.")
            }
            return .init(art: .standort, senden: true,
                         empfehlung: "Der Standort geht als Karte mit Pin an \(netzwerk.displayName).")
        case .umfrage:
            let erlaubt = bridge?.poll ?? kannUmfrage(netzwerk)
            if !erlaubt {
                return .init(art: .umfrage, senden: false,
                             empfehlung: "\(netzwerk.displayName) überträgt in diesem Chat keine Umfragen.")
            }
            let max = maxOptionen(netzwerk, bridge: bridge)
            let beenden = bridge?.pollEnd ?? kannUmfrageBeenden(netzwerk)
            var text = "Umfragen mit bis zu \(max) Antworten erreichen \(netzwerk.displayName)."
            if !beenden { text += " Beenden geht nur in Pling/Chats ohne Dienst." }
            return .init(art: .umfrage, senden: true, empfehlung: text)
        }
    }

    public static func faehigkeiten(netzwerk: Network, bridge: BridgeRoomFeatures? = nil) -> [TeilenFaehigkeit] {
        TeilenArt.allCases.map { faehigkeit($0, netzwerk: netzwerk, bridge: bridge) }
    }

    /// The reasons a disabled entry shows, one line per kind the service cannot take. Empty when all three work.
    /// Mac puts each line into the menu item's help, iPhone into the attachment dialog's message.
    public static func hinweise(netzwerk: Network, bridge: BridgeRoomFeatures? = nil) -> [String] {
        TeilenArt.allCases.compactMap { art in
            let faehigkeit = faehigkeit(art, netzwerk: netzwerk, bridge: bridge)
            return faehigkeit.senden ? nil : "\(art.titel): \(faehigkeit.empfehlung)"
        }
    }
}
