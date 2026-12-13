import Foundation

/// How one push ended in the notification extension, as one word of a closed vocabulary. It exists to find out
/// without looking at any content why a notification said „Neue Nachricht“: no text, no sender, no room or event id
/// can be expressed here, because the type has no place for a free string.
public enum PushErgebnisWort: Hashable, Sendable {
    /// Why a decryption brought no text.
    public enum Kategorie: String, CaseIterable, Sendable {
        /// The shared store is missing or belongs to another session.
        case speicher
        /// The SDK had no event or no key for it.
        case schluessel
        /// The SDK failed.
        case sdk
        case sonstig
    }

    /// The kind of an event that carries no text of its own, as the closed list of Matrix type ids; never free text.
    public enum Typ: String, CaseIterable, Sendable {
        case text = "m.text", notice = "m.notice", emote = "m.emote", image = "m.image", video = "m.video",
             audio = "m.audio", file = "m.file", location = "m.location", sticker = "m.sticker", poll = "m.poll",
             anderes = "anderes"

        /// `type` is the event's type, `msgtype` its `content.msgtype`; anything unknown is „anderes“.
        public init(type: String?, msgtype: String?) {
            switch type {
            case "m.sticker": self = .sticker
            case "m.poll.start", "org.matrix.msc3381.poll.start": self = .poll
            default: self = msgtype.flatMap(Typ.init(rawValue:)) ?? .anderes
            }
        }
    }

    /// Decrypted with this device's keys and the text is there.
    case entschluesselt
    /// An unencrypted event with text: it came from the homeserver.
    case klartext
    /// The event has no text of its own: only its type is named (`m.image`, `m.notice` …).
    case keinTextAndererTyp(Typ)
    /// Ciphertext that stayed ciphertext: no text because it was not decrypted.
    case keinTextNichtEntschluesselt
    /// The room's choice is „Nur Absender“: the text is withheld on purpose.
    case vorschauAbsender
    /// An edit names an older event and has no text of its own.
    case bearbeitung
    /// The app's cache held this event's text already.
    case zwischenspeicher
    /// The room's choice hides the text (only sender or nothing).
    case vorschauAus
    /// The app has not written its choice yet, so the extension does not open the crypto store.
    case vorschauUngeschrieben
    /// The decryption deadline or the system's time ran out.
    case frist
    case keineSitzung
    case keinEreignis
    case reaktion
    case pausiert
    case wiederholung
    case ohneKennung
    case fehler(Kategorie)

    public var wort: String {
        switch self {
        case .entschluesselt: "entschluesselt-mit-text"
        case .klartext: "klartext"
        case .keinTextAndererTyp(let typ): "kein-text-anderer-typ:\(typ.rawValue)"
        case .keinTextNichtEntschluesselt: "kein-text-nicht-entschluesselt"
        case .vorschauAbsender: "vorschau-absender"
        case .bearbeitung: "bearbeitung"
        case .zwischenspeicher: "zwischenspeicher"
        case .vorschauAus: "vorschau-aus"
        case .vorschauUngeschrieben: "vorschau-ungeschrieben"
        case .frist: "frist"
        case .keineSitzung: "keine-sitzung"
        case .keinEreignis: "kein-ereignis"
        case .reaktion: "reaktion"
        case .pausiert: "pausiert"
        case .wiederholung: "wiederholung"
        case .ohneKennung: "ohne-kennung"
        case .fehler(let kategorie): "fehler-\(kategorie.rawValue)"
        }
    }

    /// Every word, for reading and for the tests.
    public static let alle: [PushErgebnisWort] =
        [.entschluesselt, .klartext, .zwischenspeicher, .vorschauAus, .vorschauUngeschrieben, .frist, .keineSitzung,
         .keinEreignis, .reaktion, .pausiert, .wiederholung, .ohneKennung, .keinTextNichtEntschluesselt, .vorschauAbsender, .bearbeitung]
        + Typ.allCases.map { .keinTextAndererTyp($0) } + Kategorie.allCases.map { .fehler($0) }

    /// Nil for any text that is not exactly one of the words.
    public init?(wort: String) {
        guard let treffer = Self.alle.first(where: { $0.wort == wort }) else { return nil }
        self = treffer
    }

    /// For the settings page and the copied diagnosis.
    public var anzeige: String {
        switch self {
        case .entschluesselt: "entschlüsselt"
        case .klartext: "Klartext"
        case .keinTextAndererTyp(let typ): "kein Text (\(typ.rawValue))"
        case .keinTextNichtEntschluesselt: "kein Text, nicht entschlüsselt"
        case .vorschauAbsender: "nur Absender"
        case .bearbeitung: "Bearbeitung"
        case .zwischenspeicher: "aus dem Zwischenspeicher"
        case .vorschauAus: "Vorschau aus"
        case .vorschauUngeschrieben: "Vorschau nicht übermittelt"
        case .frist: "Frist"
        case .keineSitzung: "keine Sitzung"
        case .keinEreignis: "kein Ereignis"
        case .reaktion: "Reaktion"
        case .pausiert: "pausiert"
        case .wiederholung: "Wiederholung"
        case .ohneKennung: "ohne Kennung"
        case .fehler(let kategorie): "Fehler (\(kategorie.rawValue))"
        }
    }

    /// A decryption that returned nothing. `grund` is the words of `VerschluesselterAbruf.Grund`; no reason at all
    /// means the deadline cut the fetch off.
    public static func ohneEntschluesselung(grund: String?) -> PushErgebnisWort {
        guard let grund else { return .frist }
        if grund == Grund.speicher || grund == Grund.ohneSpeicher { return .fehler(.speicher) }
        if grund == Grund.keinEreignis { return .fehler(.schluessel) }
        if grund.hasPrefix(Grund.sdkPraefix) { return .fehler(.sdk) }
        return .fehler(.sonstig)
    }

    /// The reasons `VerschluesselterAbruf` reports, named once so the mapping above cannot drift from the words.
    public enum Grund {
        public static let speicher = "Speicher gehört nicht zu dieser Sitzung"
        /// The extension has no shared container or no user and device id at all.
        public static let ohneSpeicher = "kein gemeinsamer Speicher"
        public static let keinEreignis = "kein Ereignis vom Benachrichtigungsclient"
        public static let sdkPraefix = "SDK-Fehler"
    }
}

/// One finished push: the word, when, and for which service. The service is a network id of a closed list, never a
/// name; see `PushErgebnis.dienstKennung`.
public struct PushErgebnis: Equatable, Sendable {
    public let wort: PushErgebnisWort
    public let zeit: Date
    public let dienst: String

    public init(wort: PushErgebnisWort, zeit: Date = Date(), dienst: String?) {
        self.wort = wort
        // Only the hour: a log of exact arrival times would be a movement profile nobody needs; nothing reads it.
        self.zeit = Date(timeIntervalSince1970: (zeit.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        self.dienst = Self.dienstKennung(dienst)
    }

    public static let unbekannt = "unbekannt"
    public static let sonstige = "sonstige"
    /// Network ids as the app knows them (`Network` rawValues); anything else is „sonstige“.
    static let dienste: Set<String> = ["whatsapp", "telegram", "slack", "instagram", "messenger", "signal", "x", "reddit",
                                       "discord", "linkedin", "matrix"]

    /// A service's display name or id mapped onto the closed list. A group name or anything free-form that lands here
    /// by mistake becomes „sonstige“.
    public static func dienstKennung(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return unbekannt }
        let klein = name.lowercased()
        return dienste.contains(klein) ? klein : sonstige
    }
}

/// The extension's ring buffer of results in the App Group, `grenze` entries at most. It holds only what
/// `PushErgebnis` can express. The app reads it for the settings page and the copied diagnosis.
public enum PushErgebnisse {
    public static let grenze = 50
    static let dateiname = "push-ergebnisse.json"

    private struct Zeile: Codable {
        var w: String
        var t: Double
        var d: String
    }

    /// The file inside the shared container.
    static func datei(in ordner: URL) -> URL { ordner.appendingPathComponent(dateiname) }

    /// Appends one result and drops the oldest beyond `grenze`. Several extension processes can run at once (two
    /// pushes), so the read-modify-write holds a file lock on a sibling file. Never throws: a diagnosis must not
    /// disturb the push.
    public static func halteFest(_ ergebnis: PushErgebnis, in ordner: URL?) {
        guard let ordner else { return }
        let sperre = open(ordner.appendingPathComponent(dateiname + ".lock").path, O_CREAT | O_RDWR, 0o600)
        guard sperre >= 0 else { return }
        defer { close(sperre) }
        guard flock(sperre, LOCK_EX) == 0 else { return }
        defer { flock(sperre, LOCK_UN) }
        let neu = (lies(in: ordner) + [ergebnis]).suffix(grenze)
        guard let daten = try? JSONEncoder().encode(neu.map(zeile)) else { return }
        try? daten.write(to: datei(in: ordner), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Sign-out: the next account must not see this one's numbers.
    public static func leeren(in ordner: URL?) {
        guard let ordner else { return }
        try? FileManager.default.removeItem(at: datei(in: ordner))
        try? FileManager.default.removeItem(at: ordner.appendingPathComponent(dateiname + ".lock"))
    }

    /// Oldest first. A line with a word outside the vocabulary is dropped, so a foreign or damaged file shows nothing
    /// it should not.
    public static func lies(in ordner: URL?) -> [PushErgebnis] {
        guard let ordner, let daten = try? Data(contentsOf: datei(in: ordner)),
              let zeilen = try? JSONDecoder().decode([Zeile].self, from: daten) else { return [] }
        return zeilen.suffix(grenze).compactMap { zeile in
            PushErgebnisWort(wort: zeile.w).map {
                PushErgebnis(wort: $0, zeit: Date(timeIntervalSince1970: zeile.t), dienst: zeile.d)
            }
        }
    }

    private static func zeile(_ ergebnis: PushErgebnis) -> Zeile {
        Zeile(w: ergebnis.wort.wort, t: ergebnis.zeit.timeIntervalSince1970.rounded(), d: ergebnis.dienst)
    }

    /// How often each word occurred, most frequent first; equal counts by the word's name.
    public static func haeufigkeiten(_ ergebnisse: [PushErgebnis]) -> [(wort: PushErgebnisWort, anzahl: Int)] {
        Dictionary(grouping: ergebnisse, by: \.wort)
            .map { (wort: $0.key, anzahl: $0.value.count) }
            .sorted { $0.anzahl != $1.anzahl ? $0.anzahl > $1.anzahl : $0.wort.wort < $1.wort.wort }
    }

    /// „Letzte 50 Mitteilungen: 42 entschlüsselt, 8 Frist“. Nil without any result.
    public static func zusammenfassung(_ ergebnisse: [PushErgebnis]) -> String? {
        guard !ergebnisse.isEmpty else { return nil }
        let teile = haeufigkeiten(ergebnisse).map { "\($0.anzahl) \($0.wort.anzeige)" }
        let wort = ergebnisse.count == 1 ? "Mitteilung" : "Mitteilungen"
        return "Letzte \(ergebnisse.count) \(wort): " + teile.joined(separator: ", ")
    }

    /// The lines for the copied diagnosis: the summary and the numbers per service. Numbers only.
    public static func diagnoseZeilen(_ ergebnisse: [PushErgebnis]) -> [String] {
        guard let kopf = zusammenfassung(ergebnisse) else { return [] }
        var zeilen = [kopf]
        for dienst in Set(ergebnisse.map(\.dienst)).sorted() {
            let teile = haeufigkeiten(ergebnisse.filter { $0.dienst == dienst }).map { "\($0.anzahl) \($0.wort.wort)" }
            zeilen.append("Mitteilungen \(dienst): " + teile.joined(separator: ", "))
        }
        return zeilen
    }
}
