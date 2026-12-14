import Foundation

/// Turns typed shortcuts into emoji: the Skype/Teams brackets, the classic smileys and the Slack/GitHub short names.
/// One rule for Mac and iPhone, so both fields behave the same. The short names come from `emoji-kuerzel.json` and
/// always point at an emoji of the existing catalogue; there is no second emoji list.
///
/// A shortcut only turns into an emoji at a word boundary (space, punctuation or sending), never inside a URL, an
/// e-mail address, a code span or a time like `12:30`. `(1)` and words stay untouched.
public enum SmileyWandler {
    /// The preference „Smileys automatisch umwandeln“. On unless the user turns it off.
    public static let einstellungSchluessel = "messingno.smileys.umwandeln"

    public struct Ersetzung: Sendable, Equatable {
        /// The whole field before this replacement.
        public let vorher: String
        /// The whole field after this replacement.
        public let nachher: String
        /// The typed shortcut, for example `:)`.
        public let kuerzel: String
        public let emoji: String

        /// What one Backspace directly after the replacement restores: the shortcut without the character that
        /// completed the word boundary.
        public var rueckgaengig: String { String(vorher.dropLast()) }
    }

    public struct Ergebnis: Sendable, Equatable {
        public let text: String
        public let ersetzungen: [Ersetzung]
        public var letzte: Ersetzung? { ersetzungen.last }
        public var hatErsetzt: Bool { !ersetzungen.isEmpty }
    }

    /// One entry of the typed table. `brauchtLinksRand` keeps letter shortcuts like `xD` out of the middle of words.
    struct Eintrag {
        let kuerzel: String
        let emoji: String
        let brauchtLinksRand: Bool
    }

    /// The documented shortcut list. Longer forms come first, so `:-)` wins over `:)`.
    static let tabelle: [Eintrag] = [
        // Skype/Teams brackets, the common ones only.
        Eintrag(kuerzel: "(y)", emoji: "👍", brauchtLinksRand: true),
        Eintrag(kuerzel: "(Y)", emoji: "👍", brauchtLinksRand: true),
        Eintrag(kuerzel: "(n)", emoji: "👎", brauchtLinksRand: true),
        Eintrag(kuerzel: "(N)", emoji: "👎", brauchtLinksRand: true),
        Eintrag(kuerzel: "(h)", emoji: "❤️", brauchtLinksRand: true),
        Eintrag(kuerzel: "(H)", emoji: "❤️", brauchtLinksRand: true),
        Eintrag(kuerzel: "(k)", emoji: "😘", brauchtLinksRand: true),
        Eintrag(kuerzel: "(K)", emoji: "😘", brauchtLinksRand: true),
        // Classic smileys, documented in docs/EMOJI.md.
        Eintrag(kuerzel: ":'-(", emoji: "😢", brauchtLinksRand: false),
        Eintrag(kuerzel: ":'(", emoji: "😢", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-)", emoji: "🙂", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-D", emoji: "😁", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-d", emoji: "😁", brauchtLinksRand: false),
        Eintrag(kuerzel: ";-)", emoji: "😉", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-(", emoji: "🙁", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-P", emoji: "😛", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-p", emoji: "😛", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-O", emoji: "😮", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-o", emoji: "😮", brauchtLinksRand: false),
        Eintrag(kuerzel: ":-*", emoji: "😘", brauchtLinksRand: true),
        Eintrag(kuerzel: ":)", emoji: "🙂", brauchtLinksRand: false),
        Eintrag(kuerzel: ":D", emoji: "😁", brauchtLinksRand: false),
        Eintrag(kuerzel: ":d", emoji: "😁", brauchtLinksRand: false),
        Eintrag(kuerzel: ";)", emoji: "😉", brauchtLinksRand: false),
        Eintrag(kuerzel: ":(", emoji: "🙁", brauchtLinksRand: false),
        Eintrag(kuerzel: ":P", emoji: "😛", brauchtLinksRand: false),
        Eintrag(kuerzel: ":p", emoji: "😛", brauchtLinksRand: false),
        Eintrag(kuerzel: ":O", emoji: "😮", brauchtLinksRand: false),
        Eintrag(kuerzel: ":o", emoji: "😮", brauchtLinksRand: false),
        Eintrag(kuerzel: ":*", emoji: "😘", brauchtLinksRand: true),
        Eintrag(kuerzel: "xD", emoji: "😆", brauchtLinksRand: true),
        Eintrag(kuerzel: "XD", emoji: "😆", brauchtLinksRand: true),
        Eintrag(kuerzel: "xd", emoji: "😆", brauchtLinksRand: true),
        Eintrag(kuerzel: "<3", emoji: "❤️", brauchtLinksRand: true),
    ]

    /// Longest first, so overlapping forms resolve to the more specific one.
    private static let sortiert: [Eintrag] = tabelle.sorted { $0.kuerzel.count > $1.kuerzel.count }

    /// Short name -> emoji. Loaded once from the bundled JSON; entries whose emoji is not in the catalogue are skipped.
    public static let kuerzelIndex: [String: String] = {
        guard let url = Bundle.module.url(forResource: "emoji-kuerzel", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let roh = try? JSONDecoder().decode([String: String].self, from: data) else {
            assertionFailure("emoji-kuerzel.json fehlt im Bundle")
            return [:]
        }
        let bekannt = Set(EmojiKatalog.alle.map(\.zeichen))
        var index: [String: String] = [:]
        for (name, emoji) in roh where bekannt.contains(emoji) {
            index[name.lowercased()] = emoji
        }
        return index
    }()

    /// The short names once, sorted by name. Suggestions and labels walk this list instead of sorting on every call.
    public static let kuerzelSortiert: [(name: String, emoji: String)] =
        kuerzelIndex.sorted { $0.key < $1.key }.map { (name: $0.key, emoji: $0.value) }

    /// All short names per emoji, so the catalogue search can rank an exact name like `herz` or `daumen` first
    /// without building a second search. One name list per emoji, sorted.
    public static let namenIndex: [String: [String]] = {
        var index: [String: [String]] = [:]
        for (name, emoji) in kuerzelIndex {
            index[emoji, default: []].append(name)
        }
        for key in index.keys { index[key]?.sort() }
        return index
    }()

    /// The text that leaves with a message or an attachment caption: sending counts as a word boundary, so a trailing
    /// `:)` turns into an emoji too. One entry for every send path; with the setting off the text stays as typed.
    public static func fuerSenden(_ text: String, aktiv: Bool) -> String {
        aktiv ? umwandeln(text, ende: true).text : text
    }

    /// Converts every shortcut that has reached a word boundary. With `ende` the end of the text counts as a
    /// boundary, which is what sending uses; while typing the caret sits at the end and no boundary is there yet.
    /// `nurAmEnde` converts exactly the last shortcut ending at the caret (or before the boundary the user just
    /// typed), so typing in the middle of a message never rewrites an earlier shortcut.
    public static func umwandeln(_ text: String, ende: Bool = false, nurAmEnde: Bool = false) -> Ergebnis {
        if nurAmEnde {
            guard let treffer = letzteErsetzungAmEnde(in: text, ende: ende) else {
                return Ergebnis(text: text, ersetzungen: [])
            }
            var aktuell = text
            aktuell.replaceSubrange(treffer.bereich, with: treffer.emoji)
            return Ergebnis(text: aktuell,
                            ersetzungen: [Ersetzung(vorher: text, nachher: aktuell,
                                                    kuerzel: treffer.kuerzel, emoji: treffer.emoji)])
        }
        var aktuell = text
        var ersetzungen: [Ersetzung] = []
        while let treffer = ersteErsetzung(in: aktuell, ende: ende) {
            let vorher = aktuell
            aktuell.replaceSubrange(treffer.bereich, with: treffer.emoji)
            ersetzungen.append(Ersetzung(vorher: vorher, nachher: aktuell,
                                         kuerzel: treffer.kuerzel, emoji: treffer.emoji))
        }
        return Ergebnis(text: aktuell, ersetzungen: ersetzungen)
    }

    /// What the suggestion list offers while the user types `:dau…`: short names first, then the German and English
    /// keywords of the catalogue. The emoji always comes from the existing catalogue.
    public static func vorschlaege(fuer eingabe: String, max anzahl: Int = 6) -> [EmojiVorschlag] {
        let begriff = eingabe.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !begriff.isEmpty, anzahl > 0 else { return [] }
        var out: [EmojiVorschlag] = []
        var gesehen = Set<String>()

        func add(_ emoji: String, name: String, treffer: EmojiVorschlag.Treffer) {
            guard !gesehen.contains(emoji) else { return }
            gesehen.insert(emoji)
            out.append(EmojiVorschlag(emoji: emoji, name: name, treffer: treffer))
        }

        // A short name that starts with the typed text is the most direct hit (`:thum` -> thumbsup).
        for eintrag in kuerzelSortiert where eintrag.name.hasPrefix(begriff) {
            add(eintrag.emoji, name: eintrag.name, treffer: .name)
            if out.count >= anzahl { return out }
        }
        for eintrag in kuerzelSortiert where !eintrag.name.hasPrefix(begriff) && eintrag.name.contains(begriff) {
            add(eintrag.emoji, name: eintrag.name, treffer: .name)
            if out.count >= anzahl { return out }
        }
        for emoji in EmojiKatalog.suche(begriff) {
            let stichwort = EmojiKatalog.stichworte(fuer: emoji).first { $0.contains(begriff) } ?? begriff
            add(emoji, name: name(fuer: emoji) ?? stichwort, treffer: .stichwort)
            if out.count >= anzahl { return out }
        }
        return out
    }

    /// The first short name that points at this emoji, for the suggestion list's label.
    public static func name(fuer emoji: String) -> String? {
        kuerzelSortiert.first { $0.emoji == emoji }?.name
    }

    /// The short name the user is typing at the very end (`:dau`), or nil when the text does not end in one.
    public static func offenesKuerzel(in text: String) -> String? {
        // The colon can be at most 30 characters behind the cursor. Keep original
        // indices for the preceding letter, digit or URL delimiter.
        guard let doppelpunkt = text.suffix(31).lastIndex(of: ":") else { return nil }
        let name = text[text.index(after: doppelpunkt)...]
        // One letter after the colon is a typed smiley (`:D`, `:P`, `:o`), not a short name: a list there made
        // Return take its first entry instead of sending.
        guard name.count >= 2, name.count <= 30,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" || $0 == "-" }) else { return nil }
        // A typed smiley (`:-D`, `:-P`, `:-o`) is no short name: its list put the first hit (🙃) in on Return. A
        // short name starts with a letter or digit, `+1` aside.
        guard let erstes = name.first, erstes.isLetter || erstes.isNumber || erstes == "+",
              !tabelle.contains(where: { $0.kuerzel == ":" + name }) else { return nil }
        if doppelpunkt > text.startIndex {
            let davor = text[text.index(before: doppelpunkt)]
            // `12:30` and `https://` are no short names.
            guard !davor.isNumber, !davor.isLetter, davor != ":", davor != "/" else { return nil }
        }
        return String(name)
    }

    private struct Treffer {
        let bereich: Range<String.Index>
        let kuerzel: String
        let emoji: String
    }

    private static func ersteErsetzung(in text: String, ende: Bool) -> Treffer? {
        let gesperrt = gesperrteBereiche(in: text)
        var index = text.startIndex
        while index < text.endIndex {
            if istStartzeichen(text[index]),
               !gesperrt.contains(where: { $0.contains(index) }),
               let treffer = treffer(an: index, in: text, ende: ende, gesperrt: gesperrt) {
                return treffer
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// The last shortcut that ends at the caret: at the end of the text (a short name) or right before the single
    /// boundary character the user just typed. Used while typing, so an earlier shortcut elsewhere stays untouched.
    private static func letzteErsetzungAmEnde(in text: String, ende: Bool) -> Treffer? {
        guard !text.isEmpty else { return nil }
        let letzter = text.index(before: text.endIndex)
        // A shortcut ending at the caret starts within the longest possible token (`:name:` with 30 characters), so
        // only the tail has to be matched instead of the whole message on every keystroke.
        var start = text.endIndex
        for _ in 0..<32 {
            guard start > text.startIndex else { break }
            start = text.index(before: start)
        }
        // Fast path: confirm a candidate shortcut ends at the caret or right before the trailing boundary before
        // scanning for code spans or URLs. Ordinary typing without a trailing shortcut returns nil in O(1).
        guard let kandidat = sucheAmEnde(in: text, ab: start, letzter: letzter, ende: ende, gesperrt: []) else {
            return nil
        }
        let gesperrt = gesperrteBereicheAmEnde(in: text, ab: start)
        if gesperrt.isEmpty { return kandidat }
        return sucheAmEnde(in: text, ab: start, letzter: letzter, ende: ende, gesperrt: gesperrt)
    }

    private static func sucheAmEnde(in text: String, ab start: String.Index, letzter: String.Index,
                                    ende: Bool, gesperrt: [Range<String.Index>]) -> Treffer? {
        var bester: Treffer?
        var index = start
        while index < text.endIndex {
            if istStartzeichen(text[index]),
               !gesperrt.contains(where: { $0.contains(index) }),
               let treffer = treffer(an: index, in: text, ende: ende, gesperrt: gesperrt),
               treffer.bereich.upperBound == text.endIndex || treffer.bereich.upperBound == letzter {
                bester = treffer
                // A short name ends exactly at the caret; nothing later can end there as well.
                if treffer.bereich.upperBound == text.endIndex { return treffer }
            }
            index = text.index(after: index)
        }
        return bester
    }

    /// Every shortcut in `tabelle` and every `:name:` begins with one of these six ASCII characters.
    private static func istStartzeichen(_ zeichen: Character) -> Bool {
        switch zeichen {
        case ":", ";", "(", "<", "x", "X": true
        default: false
        }
    }

    private static func treffer(an index: String.Index, in text: String, ende: Bool,
                                gesperrt: [Range<String.Index>]) -> Treffer? {
        let rest = text[index...]

        // `:name:` is self-delimited by its closing colon and converts as soon as the colon is typed.
        if text[index] == ":" {
            if let endeKolon = rest.dropFirst().firstIndex(of: ":") {
                let name = rest[rest.index(after: index)..<endeKolon]
                if !name.isEmpty, name.count <= 30,
                   name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" || $0 == "-" }),
                   !name.allSatisfy(\.isNumber),
                   let emoji = kuerzelIndex[name.lowercased()],
                   randLinksKuerzel(text, index),
                   randRechts(text, text.index(after: endeKolon), ende: true, woertlich: false),
                   !gesperrt.contains(where: { $0.overlaps(index..<text.index(after: endeKolon)) }) {
                    return Treffer(bereich: index..<text.index(after: endeKolon),
                                   kuerzel: String(rest[...endeKolon]), emoji: emoji)
                }
            }
        }

        for eintrag in sortiert {
            guard rest.hasPrefix(eintrag.kuerzel) else { continue }
            let nach = text.index(index, offsetBy: eintrag.kuerzel.count)
            guard randLinks(text, index, woertlich: eintrag.brauchtLinksRand),
                  randRechts(text, nach, ende: ende, woertlich: eintrag.brauchtLinksRand) else { continue }
            // `:*` before another `*` opens Markdown bold (`Achtung :**wichtig**`), not a kiss.
            if eintrag.kuerzel.hasSuffix("*"), nach < text.endIndex, text[nach] == "*" { continue }
            // A colon shortcut right after a digit is part of a time or a ratio, not an emoticon.
            if eintrag.kuerzel.hasPrefix(":") || eintrag.kuerzel.hasPrefix("<"),
               index > text.startIndex, text[text.index(before: index)].isNumber {
                continue
            }
            return Treffer(bereich: index..<nach, kuerzel: eintrag.kuerzel, emoji: eintrag.emoji)
        }
        return nil
    }

    /// A short name must stand on its own: no letter, digit, colon, slash or underscore right before it.
    private static func randLinksKuerzel(_ text: String, _ index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        let davor = text[text.index(before: index)]
        return !(davor.isLetter || davor.isNumber) && davor != "_" && davor != ":" && davor != "/"
    }

    /// The character before the shortcut must not be a letter or digit for word-like shortcuts. Punctuation
    /// shortcuts may follow a word (`ok:)`), but not a digit (time) — that is checked separately.
    private static func randLinks(_ text: String, _ index: String.Index, woertlich: Bool) -> Bool {
        guard index > text.startIndex else { return true }
        let davor = text[text.index(before: index)]
        if woertlich { return !(davor.isLetter || davor.isNumber) }
        return davor != "_" && davor != ":"
    }

    /// After the shortcut the text must end (only when sending) or continue with a boundary, never with a word
    /// character. This is what keeps `:)x` and `(yes)` untouched.
    private static func randRechts(_ text: String, _ index: String.Index, ende: Bool, woertlich: Bool) -> Bool {
        guard index < text.endIndex else { return ende }
        let danach = text[index]
        if danach.isLetter || danach.isNumber { return false }
        if woertlich && (danach == "_" || danach == "-") { return false }
        return true
    }

    /// Precompiled patterns for locked spans: URLs with a scheme, www addresses, e-mail addresses and bare domains.
    private static let gesperrteMuster: [NSRegularExpression] = [
        #"(?i)(?:[a-z][a-z0-9+.\-]*://|www\.)[^\s]+"#,
        #"(?i)\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        #"(?i)\b(?:[A-Za-z0-9\-]+\.)+[A-Za-z]{2,}(?:/[^\s]*)?"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Spans that never convert: inline and fenced code, URLs, bare domains and e-mail addresses.
    private static func gesperrteBereiche(in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        if text.utf8.contains(0x60) {
            codeBereiche(in: text, in: &out)
        }
        if text.utf8.contains(0x2E) || text.utf8.contains(0x3A) {
            let ns = text as NSString
            let bereich = NSRange(location: 0, length: ns.length)
            for regex in gesperrteMuster {
                for treffer in regex.matches(in: text, range: bereich) {
                    guard let range = Range(treffer.range, in: text) else { continue }
                    out.append(range)
                }
            }
        }
        return out
    }

    /// Locked spans relevant to `grenze..<text.endIndex`: code spans keep full-message backtick parity when any
    /// backtick is present, while URL/domain/e-mail matching stays on the local whitespace-bounded tail window.
    private static func gesperrteBereicheAmEnde(in text: String, ab grenze: String.Index) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        if text.utf8.contains(0x60) {
            codeBereiche(in: text, ab: grenze, in: &out)
        }
        var fensterStart = grenze
        while fensterStart > text.startIndex {
            let davor = text.index(before: fensterStart)
            let zeichen = text[davor]
            if zeichen == " " || zeichen == "\n" || zeichen == "\t" || zeichen == "\r" || zeichen == "\r\n" {
                break
            }
            fensterStart = davor
        }
        let ausschnitt = text[fensterStart...]
        if ausschnitt.utf8.contains(0x2E) || ausschnitt.utf8.contains(0x3A) {
            let teil = String(ausschnitt)
            let ns = teil as NSString
            let bereich = NSRange(location: 0, length: ns.length)
            let basis = fensterStart.samePosition(in: text.utf16) ?? text.utf16.startIndex
            for regex in gesperrteMuster {
                for treffer in regex.matches(in: teil, range: bereich) {
                    let von = text.utf16.index(basis, offsetBy: treffer.range.location)
                    let bis = text.utf16.index(von, offsetBy: treffer.range.length)
                    if let start = String.Index(von, within: text), let ende = String.Index(bis, within: text) {
                        out.append(start..<ende)
                    }
                }
            }
        }
        return out
    }

    private static func codeBereiche(in text: String, ab grenze: String.Index? = nil,
                                     in out: inout [Range<String.Index>]) {
        // Code spans: a run of backticks closes with the same run.
        var lauf = text.startIndex
        while lauf < text.endIndex, let start = text[lauf...].firstIndex(of: "`") {
            var nach = start
            var anzahl = 0
            while nach < text.endIndex, text[nach] == "`" { anzahl += 1; nach = text.index(after: nach) }
            let marker = String(repeating: "`", count: anzahl)
            guard let close = text[nach...].range(of: marker) else { break }
            if grenze == nil || close.upperBound > grenze! {
                out.append(start..<close.upperBound)
            }
            lauf = close.upperBound
        }
    }
}

/// What one change of the composer field means for the automatic conversion. Live typing only converts when the
/// field grew by exactly one trailing space or punctuation character; pasting and dictation never convert.
public enum SmileyEingabeRegel {
    public static func istAbschluss(alt: String, neu: String) -> Bool {
        guard let letzter = neu.last, letzter.isWhitespace || letzter.isPunctuation else { return false }
        return neu.count == alt.count + 1 && neu.hasPrefix(alt)
    }
}

/// The undo state of the last automatic replacement. It is invalidated as soon as the user types anything after the
/// replacement, so ⌘Z never removes later text; a Backspace directly after it restores the shortcut.
public enum SmileyRueckgaengig {
    public enum Schritt: Equatable {
        case behalten
        case verwerfen
        case wiederherstellen(String)
    }

    public static func schritt(alt: String, neu: String, letzte: SmileyWandler.Ersetzung?) -> Schritt {
        guard let letzte else { return .behalten }
        // The change the modifier itself made: old text in, converted text out.
        if neu == letzte.nachher { return .behalten }
        if alt == letzte.nachher, neu == String(alt.dropLast()) {
            return .wiederherstellen(letzte.rueckgaengig)
        }
        return .verwerfen
    }
}

/// One entry of the suggestion list while typing `:dau…`.
public struct EmojiVorschlag: Sendable, Equatable, Identifiable {
    public enum Treffer: Sendable, Equatable {
        /// Matched the short name (`thumbsup`).
        case name
        /// Matched a German or English keyword of the catalogue.
        case stichwort
    }

    public let emoji: String
    public let name: String
    public let treffer: Treffer

    public var id: String { emoji }

    /// The label behind the emoji: the short name in colons, or the matching German/English keyword.
    public var beschriftung: String { treffer == .name ? ":\(name):" : name }
}

/// The one search both the reaction selection and the composer picker use. It returns the catalogue's hits in the
/// shared order. Same query, same data, same order on both paths; the service's allowed set is applied by the shared
/// view on the final form with skin tone.
public enum EmojiSuche {
    public static func treffer(fuer text: String) -> [String] {
        EmojiKatalog.suche(text)
    }
}
