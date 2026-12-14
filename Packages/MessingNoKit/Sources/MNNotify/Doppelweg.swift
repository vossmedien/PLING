import Foundation

/// What one report says about its message, for the comparison between the two ways one service can report on the Mac:
/// its web page (`WebNotification`, a tile's web side) and its bridge (the room list, the tile's native side). A tile
/// with both sides gets every message twice, 0.1 to 0.5 s apart (#34, 12 Nov 2026). The two reports share no id: the
/// page names its chat by a tag of its own, the room list by room and server time. What they do share is the service,
/// the text and the chat's name.
///
/// Only hashes of this process, held in memory for seconds: no text or name is stored, logged or written anywhere.
public struct Wegmeldung: Equatable, Sendable {
    public enum Weg: String, Sendable {
        case web, nativ
    }

    /// The network's raw value. Two reports of different services never belong together.
    let dienst: String
    let weg: Weg
    let texte: Set<Int>
    let namen: Set<Int>

    /// A web page's notice. Without a service the app has a bridge network for there is no second way, so nil.
    public static func web(dienst: String?, titel: String, text: String) -> Wegmeldung? {
        guard let dienst, !dienst.isEmpty else { return nil }
        return Wegmeldung(dienst: dienst, weg: .web, texte: textformen(text), namen: namensformen([titel]))
    }

    /// A report from the room list (a message or a reaction hint). `text` is the sender's line as it stands in the
    /// row, before „Nachrichtentext in Mitteilungen“ cuts it; empty where there is none to compare.
    public static func nativ(dienst: String, absender: String, raum: String, text: String) -> Wegmeldung {
        Wegmeldung(dienst: dienst, weg: .nativ, texte: textformen(text), namen: namensformen([absender, raum]))
    }

    /// How much of a text counts. A page or a row that cuts a long text still shows its beginning.
    static let textlaenge = 32

    /// The text itself and what follows a leading „Name: “: a page writes a group message as „Kontakt 3: Hallo“,
    /// the row keeps the sender apart.
    static func textformen(_ text: String) -> Set<Int> {
        let ganz = einheitlich(text)
        var formen = [ganz]
        if let trenner = ganz.range(of: ": ") { formen.append(String(ganz[trenner.upperBound...])) }
        return Set(formen.filter { !$0.isEmpty }.map { abdruck(String($0.prefix(textlaenge))) })
    }

    static func namensformen(_ namen: [String]) -> Set<Int> {
        Set(namen.map(einheitlich).filter { !$0.isEmpty }.map(abdruck))
    }

    /// One spelling for the comparison: composed characters, lower case, single spaces.
    static func einheitlich(_ wert: String) -> String {
        wert.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Swift's per-process hash: enough to compare within one run, useless outside it.
    static func abdruck(_ wert: String) -> Int {
        var hasher = Hasher()
        hasher.combine(wert)
        return hasher.finalize()
    }
}

/// The reports of the last seconds that were shown. A new report whose twin waits here takes it: one shown report
/// meets exactly one from the other way, so two messages with the same text still leave two notifications. A report
/// never meets one of its own way: a page that reuses its tag, or the same „Ok“ twice in the room list, is not a twin.
///
/// Twin by text: same service, other way, the same beginning of the text, within `textFenster`. Twin by name: the
/// page's title is the sender or the room, within `namenFenster`; that covers what has no comparable text (a photo
/// the page calls otherwise, a preview that is still being decrypted).
///
/// What the twin means is the service's decision (`NotificationService.post`): the room list's report is the one that
/// stays, the page's goes or never shows.
///
/// Ceiling: a message only the page reports and a different one only the room list reports, same service, same text
/// (or same chat name within seconds), count as one. Each way alone never loses anything.
public struct Doppelweg: Sendable {
    public static let textFenster: TimeInterval = 30
    public static let namenFenster: TimeInterval = 5
    /// Far above what two ways report within `textFenster`.
    static let grenze = 64

    public enum Ergebnis: String, Equatable, Sendable {
        /// The other way already showed this message, found by its text / by its chat's name.
        case text, name
        /// First report of its message. `nachbar`: the other way reported something for this service within
        /// `namenFenster` that did not match, the sign of a pair this rule does not recognise.
        case neu, nachbar
    }

    /// The shown report a new one belongs to.
    public struct Zwilling: Equatable, Sendable {
        /// The system identifier it was shown under.
        public let kennung: String
        let lauf: Int
        /// Whether the system had already accepted it. A twin still on its way may yet be refused.
        public let angenommen: Bool
    }

    public struct Befund: Equatable, Sendable {
        public let ergebnis: Ergebnis
        /// This report's own number, when it is no twin and now waits for one.
        let lauf: Int?
        public let zwilling: Zwilling?
    }

    private struct Eintrag {
        let lauf: Int
        let meldung: Wegmeldung
        let kennung: String
        let zeit: Date
        /// Still waiting for its twin. A report that met its twin stays in the list until its time is over: it tells
        /// which report is the newest under an identifier.
        var frei = true
        var angenommen = false
    }

    private var eintraege: [Eintrag] = []
    private var naechster = 0

    public init() {}

    /// `kennung` is the system identifier this report is shown under if it is no twin.
    public mutating func pruefe(_ meldung: Wegmeldung, kennung: String, jetzt: Date) -> Befund {
        eintraege.removeAll { abs(jetzt.timeIntervalSince($0.zeit)) > Self.textFenster }
        let gegenueber = eintraege.indices.filter {
            eintraege[$0].frei && eintraege[$0].meldung.dienst == meldung.dienst && eintraege[$0].meldung.weg != meldung.weg
        }
        let nah = gegenueber.filter { abs(jetzt.timeIntervalSince(eintraege[$0].zeit)) <= Self.namenFenster }
        if let treffer = gegenueber.first(where: { !eintraege[$0].meldung.texte.isDisjoint(with: meldung.texte) }) {
            return Befund(ergebnis: .text, lauf: nil, zwilling: paare(treffer))
        }
        if let treffer = nah.first(where: { !eintraege[$0].meldung.namen.isDisjoint(with: meldung.namen) }) {
            return Befund(ergebnis: .name, lauf: nil, zwilling: paare(treffer))
        }
        naechster += 1
        eintraege.append(Eintrag(lauf: naechster, meldung: meldung, kennung: kennung, zeit: jetzt))
        if eintraege.count > Self.grenze { eintraege.removeFirst(eintraege.count - Self.grenze) }
        return Befund(ergebnis: nah.isEmpty ? .neu : .nachbar, lauf: naechster, zwilling: nil)
    }

    private mutating func paare(_ stelle: Int) -> Zwilling {
        eintraege[stelle].frei = false
        let eintrag = eintraege[stelle]
        return Zwilling(kennung: eintrag.kennung, lauf: eintrag.lauf, angenommen: eintrag.angenommen)
    }

    /// The system accepted the report: it is on screen.
    public mutating func nimmAn(lauf: Int) {
        guard let stelle = eintraege.firstIndex(where: { $0.lauf == lauf }) else { return }
        eintraege[stelle].angenommen = true
    }

    /// The system refused the report: it is not on screen, so it is no twin for the other way and not the newest
    /// under its identifier.
    public mutating func vergiss(lauf: Int) {
        eintraege.removeAll { $0.lauf == lauf }
    }

    /// The report that was to take the twin's place was refused: the twin stays on screen and waits again, so a
    /// repeat of that report finds it.
    public mutating func gibFrei(_ zwilling: Zwilling) {
        guard let stelle = eintraege.firstIndex(where: { $0.lauf == zwilling.lauf }) else { return }
        eintraege[stelle].frei = true
    }

    /// Whether the twin is still what its identifier shows. The system keeps one notification per identifier: once
    /// a page has reported a newer message under the same tag, removing the identifier would remove that one.
    public func istNeuester(_ zwilling: Zwilling) -> Bool {
        !eintraege.contains { $0.kennung == zwilling.kennung && $0.lauf > zwilling.lauf }
    }
}
