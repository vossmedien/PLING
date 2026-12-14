import CoreText
import Foundation

/// Standard row of the reaction bar, in the order WhatsApp shows it. Frequent emoji of this device come first,
/// the rest fills up from here (`ReaktionsleisteRegel`).
public enum ReaktionsleisteRegel {
    public static let standard = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

    /// The entries of one bar: the device's frequent emoji first, filled with the standard row, never more than
    /// `plaetze`. An own reaction that is not among them replaces the last place, so the bar can always mark it.
    /// Emoji that differ only by the variation selector count as the same entry.
    public static func eintraege(haeufig: [String], standard: [String] = standard, eigene: [String] = [],
                                 plaetze: Int = 6) -> [String] {
        guard plaetze > 0 else { return [] }
        var out: [String] = []
        func enthaelt(_ emoji: String) -> Bool {
            out.contains { Reaktionen.ohneVariation($0) == Reaktionen.ohneVariation(emoji) }
        }
        func add(_ emoji: String) {
            guard !emoji.isEmpty, !enthaelt(emoji), out.count < plaetze else { return }
            out.append(emoji)
        }
        haeufig.forEach(add)
        standard.forEach(add)
        for eigen in eigene where !enthaelt(eigen) {
            if out.count < plaetze { out.append(eigen) } else if !out.isEmpty { out[out.count - 1] = eigen }
        }
        return out
    }
}

/// Comparison of reaction emoji. A service may send `❤` where another sends `❤️`; both are the same reaction and must
/// mark, compare and toggle as one. Skin tones are removed only where a base allowance has to cover its variants.
public enum Reaktionen {
    private static let variationSelector: UInt32 = 0xFE0F
    private static let hautfarben: ClosedRange<UInt32> = 0x1F3FB...0x1F3FF

    private static func gefiltert(_ emoji: String, _ behalten: (Unicode.Scalar) -> Bool) -> String {
        var sicht = String.UnicodeScalarView()
        sicht.append(contentsOf: emoji.unicodeScalars.filter(behalten))
        return String(sicht)
    }

    /// The same emoji without the variation selector.
    public static func ohneVariation(_ emoji: String) -> String {
        gefiltert(emoji) { $0.value != variationSelector }
    }

    /// The base without variation selector and without a skin tone modifier.
    public static func basis(_ emoji: String) -> String {
        gefiltert(emoji) { $0.value != variationSelector && !hautfarben.contains($0.value) }
    }

    /// The key to send for a chosen emoji: if the own reaction already exists with another spelling (`❤`), toggling
    /// that key removes it instead of adding a second reaction (`❤️`).
    public static func schluessel(fuer gewaehlt: String, eigene: [String]) -> String {
        let ziel = ohneVariation(gewaehlt)
        return eigene.first { ohneVariation($0) == ziel } ?? gewaehlt
    }

    public static func istEigene(_ emoji: String, in eigene: [String]) -> Bool {
        eigene.contains { ohneVariation($0) == ohneVariation(emoji) }
    }

    static func istHautfarbe(_ scalar: Unicode.Scalar) -> Bool { hautfarben.contains(scalar.value) }
}

/// How often this device picked each emoji. Only the emoji and its count are stored, never a message, a chat or a
/// sender. One choice is visible on the next opening; the store is local per device.
public struct Reaktionshaeufigkeit {
    private struct Eintrag: Codable {
        var emoji: String
        var anzahl: Int
    }

    /// The app-wide store. Tests build their own with a private suite instead.
    public static var geraet: Reaktionshaeufigkeit { Reaktionshaeufigkeit() }

    public static let schluessel = "messingno.reaktionen.haeufigkeit"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = schluessel) {
        self.defaults = defaults
        self.key = key
    }

    /// The most used emoji first. Equal counts keep the order in which they were first picked.
    public func haeufigste(max anzahl: Int = 6) -> [String] {
        guard anzahl > 0 else { return [] }
        return eintraege
            .enumerated()
            .filter { $0.element.anzahl > 0 }
            .sorted { links, rechts in
                if links.element.anzahl != rechts.element.anzahl { return links.element.anzahl > rechts.element.anzahl }
                return links.offset < rechts.offset
            }
            .prefix(anzahl)
            .map(\.element.emoji)
    }

    public func zahl(_ emoji: String) -> Int {
        eintraege.first { Reaktionen.ohneVariation($0.emoji) == Reaktionen.ohneVariation(emoji) }?.anzahl ?? 0
    }

    /// Every count as `emoji -> count`, for the account sync.
    public var alle: [String: Int] {
        Dictionary(eintraege.map { ($0.emoji, $0.anzahl) }, uniquingKeysWith: { max($0, $1) })
    }

    /// Takes the account's counts. Counts only grow, so the larger value is kept per emoji: a pick on another device
    /// is never lost to an older copy of this store. Removing a favourite on one device therefore does not remove it
    /// everywhere; the list is a usage ranking, not a switch.
    public func uebernehmen(_ werte: [String: Int]) {
        guard !werte.isEmpty else { return }
        var alle = eintraege
        for (emoji, anzahl) in werte where !emoji.isEmpty {
            if let index = alle.firstIndex(where: { Reaktionen.ohneVariation($0.emoji) == Reaktionen.ohneVariation(emoji) }) {
                alle[index].anzahl = max(alle[index].anzahl, anzahl)
            } else {
                alle.append(Eintrag(emoji: emoji, anzahl: anzahl))
            }
        }
        speichern(alle)
    }

    /// Counts one pick. Removing a reaction does not count; the picker only calls this when it adds.
    public func zaehlen(_ emoji: String) {
        guard !emoji.isEmpty else { return }
        var alle = eintraege
        if let index = alle.firstIndex(where: { Reaktionen.ohneVariation($0.emoji) == Reaktionen.ohneVariation(emoji) }) {
            alle[index].anzahl += 1
        } else {
            alle.append(Eintrag(emoji: emoji, anzahl: 1))
        }
        speichern(alle)
    }

    public func leeren() {
        defaults.removeObject(forKey: key)
    }

    private var eintraege: [Eintrag] {
        guard let data = defaults.data(forKey: key),
              let liste = try? JSONDecoder().decode([Eintrag].self, from: data) else { return [] }
        return liste
    }

    private func speichern(_ liste: [Eintrag]) {
        guard let data = try? JSONEncoder().encode(liste) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The complete emoji catalogue. The data comes from the pinned Unicode `emoji-test.txt` 16.0 and the CLDR 49
/// annotations; `Scripts/emoji-katalog.py` regenerates it. Only fully-qualified forms are in the file, and the picker
/// hides a base the running system's emoji font does not contain. Nothing is downloaded at runtime.
public enum EmojiKatalog {
    public struct Eintrag: Sendable, Equatable, Decodable {
        public let zeichen: String
        /// The same emoji without a skin tone modifier.
        public let basis: String
        /// The skin tone modifier, empty for a base entry.
        public let hautfarbe: String
        /// Whether the system offers skin tones for this base.
        public let hautfarbeBasis: Bool
        public let stichworte: [String]

        private enum CodingKeys: String, CodingKey {
            case zeichen = "z", basis = "b", hautfarbe = "t", hautfarbeBasis = "h", stichworte = "s"
        }
    }

    public struct Gruppe: Sendable, Equatable {
        public let titel: String
        public let eintraege: [Eintrag]
    }

    public struct Hautfarbe: Sendable, Equatable {
        public let name: String
        public let modifier: String
    }

    private struct Datei: Decodable {
        let anzahl: Int
        let gruppen: [GruppeDatei]
    }

    private struct GruppeDatei: Decodable {
        let titel: String
        let eintraege: [Eintrag]
    }

    public static let hautfarben: [Hautfarbe] = [
        Hautfarbe(name: "Standard", modifier: ""),
        Hautfarbe(name: "Hell", modifier: "🏻"),
        Hautfarbe(name: "Mittelhell", modifier: "🏼"),
        Hautfarbe(name: "Mittel", modifier: "🏽"),
        Hautfarbe(name: "Mitteldunkel", modifier: "🏾"),
        Hautfarbe(name: "Dunkel", modifier: "🏿"),
    ]

    private static let datei: Datei = {
        guard let url = Bundle.module.url(forResource: "emoji-katalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let gelesen = try? JSONDecoder().decode(Datei.self, from: data) else {
            assertionFailure("emoji-katalog.json fehlt im Bundle")
            return Datei(anzahl: 0, gruppen: [])
        }
        return gelesen
    }()

    /// Every fully-qualified emoji of the pinned file, including all skin tones. The count test uses this list.
    public static let alle: [Eintrag] = datei.gruppen.flatMap(\.eintraege)

    public static var anzahl: Int { datei.anzahl }

    /// The bases the picker shows; skin tones are applied on top of them.
    public static let gruppen: [Gruppe] = datei.gruppen.compactMap { gruppe in
        let sichtbar = gruppe.eintraege.filter { $0.hautfarbe.isEmpty && systemZeigt($0.zeichen) }
        return sichtbar.isEmpty ? nil : Gruppe(titel: gruppe.titel, eintraege: sichtbar)
    }

    public static var basisAnzahl: Int { gruppen.reduce(0) { $0 + $1.eintraege.count } }

    /// The emoji font of this system. A base it does not contain (a newer Unicode emoji) stays out of the picker.
    private static let systemZeichen: CharacterSet = {
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 24, nil)
        return CTFontCopyCharacterSet(font) as CharacterSet
    }()

    public static func systemZeigt(_ emoji: String) -> Bool {
        guard let basis = emoji.unicodeScalars.first(where: {
            $0.value != 0xFE0F && $0.value != 0x200D && !Reaktionen.istHautfarbe($0)
        }) else { return true }
        return systemZeichen.contains(basis)
    }

    private static let tonbasen: Set<String> = Set(alle.filter(\.hautfarbeBasis).map { Reaktionen.ohneVariation($0.basis) })

    /// Whether the system draws this base with a skin tone.
    public static func hatHautfarbe(_ emoji: String) -> Bool {
        tonbasen.contains(Reaktionen.ohneVariation(emoji))
    }

    /// The complete tone I lookups: base without variation selector + unit separator + tone -> the catalogue's own
    /// sequence. A person with a beard or red hair carries the tone inside a ZWJ sequence; appending the modifier
    /// would produce an invalid sequence. A multi-person base with one chosen tone maps to the same tone for all.
    private static let tonIndex: [String: String] = {
        let trenner = "\u{1F}"
        var index: [String: String] = [:]
        for eintrag in alle {
            let basis = Reaktionen.ohneVariation(eintrag.basis)
            index[basis + trenner + eintrag.hautfarbe] = eintrag.zeichen
            let werte = eintrag.hautfarbe.unicodeScalars.map(\.value)
            if let erster = werte.first, werte.allSatisfy({ $0 == erster }),
               let scalar = Unicode.Scalar(erster) {
                index[basis + trenner + String(Character(scalar))] = eintrag.zeichen
            }
        }
        return index
    }()

    /// Applies a skin tone by taking the matching catalogue entry, never by appending the modifier. 184 of the bases
    /// are ZWJ sequences; appending would produce invalid sequences such as a bearded man with a stray modifier.
    /// If the catalogue has no such tone for the base, the base form is returned.
    public static func mitHautfarbe(_ emoji: String, modifier: String) -> String {
        let basis = Reaktionen.basis(emoji)
        let trenner = "\u{1F}"
        if let treffer = tonIndex[basis + trenner + modifier] { return treffer }
        if let grundform = tonIndex[basis + trenner] { return grundform }
        return emoji
    }

    private static let suchindex: [(zeichen: String, woerter: [String], text: String)] = gruppen.flatMap { gruppe in
        gruppe.eintraege.map { eintrag in
            let woerter = ([eintrag.zeichen] + eintrag.stichworte).map {
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            }
            return (eintrag.zeichen, woerter, woerter.joined(separator: " "))
        }
    }

    /// Search over the German and English keywords of the visible bases. An empty query yields nothing; the picker
    /// then shows the selected group. One ranking for every caller: an exact short name first, then a short-name
    /// prefix, then an exact keyword, then a keyword prefix, then a mere mention. Equal scores keep the catalogue
    /// order. The reaction selection and the composer picker both use this one function (`EmojiSuche.treffer`).
    public static func suche(_ text: String) -> [String] {
        let begriff = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
        guard !begriff.isEmpty else { return [] }
        let treffer = suchindex.compactMap { eintrag -> (String, Int)? in
            let namen = SmileyWandler.namenIndex[eintrag.zeichen] ?? []
            if namen.contains(begriff) { return (eintrag.zeichen, 0) }
            if namen.contains(where: { $0.hasPrefix(begriff) }) { return (eintrag.zeichen, 1) }
            guard eintrag.text.contains(begriff) else { return nil }
            if eintrag.woerter.contains(begriff) { return (eintrag.zeichen, 2) }
            if eintrag.woerter.contains(where: { $0.hasPrefix(begriff) }) { return (eintrag.zeichen, 3) }
            return (eintrag.zeichen, 4)
        }
        // Stable: equal scores keep the catalogue order.
        return treffer.enumerated()
            .sorted { links, rechts in
                if links.element.1 != rechts.element.1 { return links.element.1 < rechts.element.1 }
                return links.offset < rechts.offset
            }
            .map(\.element.0)
    }

    /// The raw German and English keywords per emoji, built once. A lookup per suggestion label no longer scans the
    /// whole catalogue.
    private static let stichwortIndex: [String: [String]] = {
        var index: [String: [String]] = [:]
        for eintrag in alle {
            index[eintrag.zeichen] = eintrag.stichworte
        }
        return index
    }()

    /// The raw German and English keywords of an emoji, for the suggestion list's label.
    public static func stichworte(fuer emoji: String) -> [String] {
        if let treffer = stichwortIndex[emoji] { return treffer }
        return alle.first { Reaktionen.ohneVariation($0.zeichen) == Reaktionen.ohneVariation(emoji) }?.stichworte ?? []
    }

    /// A speaking name for VoiceOver: the first plain keyword, else the short name, else the emoji itself.
    public static func beschreibung(fuer emoji: String) -> String {
        stichworte(fuer: emoji).first { $0.count > 2 && $0.allSatisfy(\.isLetter) }
            ?? SmileyWandler.name(fuer: emoji)
            ?? emoji
    }
}
