import Foundation
import MNPushAbruf

/// What a push notification may show, kept free of the app, the Matrix SDK and the keychain: the app writes the cache,
/// the extension reads it, and both decide with this one file. The extension compiles it as well, so the two cannot
/// drift apart.
///
/// The rule that ends the repeated old message: cached text belongs to exactly one event. The app stores the event id
/// next to sender and text; a push for any other event finds nothing and shows „Neue Nachricht“ with the pushed
/// event's own sender instead of an older message under that sender's name.
public enum MitteilungsPush {
    public struct Text: Equatable, Sendable {
        public let title: String
        public let body: String
        /// The title is the sender of this event; only then may its picture and a donation carry the name.
        public let istAbsender: Bool

        public init(title: String, body: String, istAbsender: Bool) {
            self.title = title
            self.body = body
            self.istAbsender = istAbsender
        }
    }

    /// Longer texts are cut; the notification shows a preview, not the message.
    public static let maxBody = 400
    /// Shown when nothing belongs to the pushed event. A text is never borrowed from another event for this.
    public static let fallbackBody = "Neue Nachricht"
    public static let fallbackTitle = "Neue Nachricht"
    /// The app's own unread state for the notification extension, in the team keychain group.
    public static let badgeAccount = "matrix.notification.badge"

    /// What the app counts as unread, for the app icon. The extension only reads it; the app writes it.
    public struct BadgeState: Codable, Equatable, Sendable {
        public var count: Int
        public var rooms: Set<String>
        public var status: Set<String>
        /// Rooms that are muted. A push for one must not raise the icon, even if its room is not counted.
        public var muted: Set<String>
        /// Rooms the app's rule leaves out for a reason the extension cannot recompute, e.g. a chat of a service
        /// outside the active focus profile. A push for one must not raise the icon either.
        public var ignored: Set<String>
        /// Rooms under a running silence of their service or the whole app.
        public var silenced: Set<String>
        /// When each silenced room stops counting; one entry per room, because two services can end at different
        /// times. A missing entry counts as ended.
        public var silencedUntil: [String: Date]
        /// Rooms whose count the app lowered below the server's (a message under the user's own ghost), see `gesenkt`.
        public var gesenkt: [String: Senkung]

        public init(count: Int, rooms: Set<String>, status: Set<String>, muted: Set<String> = [],
                    ignored: Set<String> = [], silenced: Set<String> = [],
                    silencedUntil: [String: Date] = [:], gesenkt: [String: Senkung] = [:]) {
            self.count = count
            self.rooms = rooms
            self.status = status
            self.muted = muted
            self.ignored = ignored
            self.silenced = silenced
            self.silencedUntil = silencedUntil
            self.gesenkt = gesenkt
        }

        public init(from decoder: Decoder) throws {
            let werte = try decoder.container(keyedBy: CodingKeys.self)
            count = try werte.decode(Int.self, forKey: .count)
            rooms = try werte.decodeIfPresent(Set<String>.self, forKey: .rooms) ?? []
            status = try werte.decodeIfPresent(Set<String>.self, forKey: .status) ?? []
            muted = try werte.decodeIfPresent(Set<String>.self, forKey: .muted) ?? []
            ignored = try werte.decodeIfPresent(Set<String>.self, forKey: .ignored) ?? []
            silenced = try werte.decodeIfPresent(Set<String>.self, forKey: .silenced) ?? []
            silencedUntil = try werte.decodeIfPresent([String: Date].self, forKey: .silencedUntil) ?? [:]
            gesenkt = try werte.decodeIfPresent([String: Senkung].self, forKey: .gesenkt) ?? [:]
        }
    }

    /// One room the app counts lower than the server: `zahl` is the app's number, `server` the server's count it was
    /// lowered from.
    public struct Senkung: Codable, Equatable, Sendable {
        public var zahl: Int
        public var server: Int

        public init(zahl: Int, server: Int) {
            self.zahl = zahl
            self.server = server
        }
    }

    /// The server's per-room counts as the app counts them, for the count-only push (review M1): per room the minimum
    /// of the server's count and the app's lowered one. Messages the server counted since the app saved its number
    /// are added to it, so a newer message still raises the icon; the app's number is never exceeded otherwise.
    /// A server count below the saved one means the chat was read since: the saved number is out of date and the raw
    /// count stands, so no real unread message loses its notification (review R2-M2). Ceiling: the icon may then be
    /// too high until the app runs again, never too low.
    public static func gesenkt(_ server: [String: Int], saved: BadgeState?) -> [String: Int] {
        guard let gesenkt = saved?.gesenkt, !gesenkt.isEmpty else { return server }
        var werte = server
        for (raum, zahl) in server {
            guard let senkung = gesenkt[raum], zahl >= senkung.server else { continue }
            werte[raum] = min(zahl, senkung.zahl + max(0, zahl - senkung.server))
        }
        return werte
    }

    /// The badge a push for `room` should show. Nil leaves the server's own value alone (the app never ran).
    /// A muted room, a status room and a room the app already counts keep the app's total; a newly arriving room
    /// adds one. The server's count is never taken: it includes rooms a status feed or a local read has excluded.
    public static func pushBadge(saved: BadgeState?, room: String, now: Date = Date()) -> Int? {
        guard let saved else { return nil }
        if saved.muted.contains(room) { return saved.count }
        if saved.ignored.contains(room) { return saved.count }
        if (saved.silencedUntil[room] ?? .distantPast) > now { return saved.count }
        if saved.status.contains(room) || saved.rooms.contains(room) { return saved.count }
        return saved.count + 1
    }

    /// The text of one push. `gespeichert` may only be handed in when it belongs to the pushed event
    /// (`MitteilungsCache.text` proves that); `absender` is the pushed event's sender, `raumName` the room's name.
    /// `fruehTitel` is what the extension named before the fetch (group name, a direct chat's partner): an event the
    /// homeserver did not hand out keeps it instead of turning back into „Neue Nachricht“ (#86, `kein-ereignis`).
    public static func text(gespeichert: (title: String, body: String)?, eventText: String?,
                            absender: String?, raumName: String?, fruehTitel: String? = nil) -> Text {
        if let gespeichert, !gespeichert.title.isEmpty, !gespeichert.body.isEmpty {
            return Text(title: gespeichert.title, body: gespeichert.body,
                        istAbsender: absender.map { $0 == gespeichert.title } ?? true)
        }
        let title = absender ?? raumName ?? fruehTitel.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let inhalt = eventText.flatMap { $0.isEmpty ? nil : String($0.prefix(maxBody)) } ?? fallbackBody
        return Text(title: title, body: inhalt, istAbsender: absender.map { $0 == title } ?? false)
    }
}

extension MitteilungsPush {
    /// The result word of one message push, from facts only: what the room's choice allows, what the event is and
    /// whether its text is there. `entschluesselt` says the text came out of the crypto store, `zwischengespeichert`
    /// that the app's cache held this event's text. Kept apart from UserNotifications so it is tested.
    public static func ergebnis(vorschau: MitteilungsVorschau, ereignis: Mitteilungsereignis.Gelesen?, entschluesselt: Bool,
                                zwischengespeichert: Bool, geschrieben: Bool,
                                entschluesselungsFehler: PushErgebnisWort?) -> PushErgebnisWort {
        guard let ereignis else { return .keinEreignis }
        switch vorschau {
        case .nichts: return .vorschauAus
        case .absender: return .vorschauAbsender
        case .text: break
        }
        if ereignis.istVerschluesselt {
            if zwischengespeichert { return .zwischenspeicher }
            if let entschluesselungsFehler { return entschluesselungsFehler }
            return geschrieben ? .keinTextNichtEntschluesselt : .vorschauUngeschrieben
        }
        if ereignis.body != nil { return entschluesselt ? .entschluesselt : .klartext }
        if zwischengespeichert { return .zwischenspeicher }
        if ereignis.relType == "m.replace" { return .bearbeitung }
        return .keinTextAndererTyp(.init(type: ereignis.type, msgtype: ereignis.msgtype))
    }

    /// The text of the pushed message, ready for the notification the moment it is known (right after the fetch or the
    /// decryption), so a push cut short before the member look-up still carries it. Nil when the room's choice does not
    /// show text, the event is no message or has none, or the app's cache already holds this event's text.
    public static func fruehText(vorschau: MitteilungsVorschau, ereignis: Mitteilungsereignis.Gelesen?,
                                 zwischengespeichert: Bool) -> String? {
        guard vorschau == .text, !zwischengespeichert, let text = ereignisText(ereignis), !text.isEmpty else { return nil }
        return String(text.prefix(maxBody))
    }

    /// The words a pushed message speaks with: its own text, else the room list's words for its kind. Nil for an event
    /// that is no message of its own (reaction, edit) and for ciphertext.
    public static func ereignisText(_ ereignis: Mitteilungsereignis.Gelesen?) -> String? {
        guard let ereignis, ereignis.isMessage, !ereignis.istVerschluesselt else { return nil }
        return ereignis.body ?? medienText(type: ereignis.type, msgtype: ereignis.msgtype)
    }

    /// A voice message or a picture without caption has an empty `body` (WhatsApp sends them so); the notification
    /// names its kind with the room list's words (`SDKMapping.preview`) instead of „Neue Nachricht“ (#86). The result
    /// word stays `kein-text-anderer-typ`, the diagnosis still tells these pushes apart.
    public static func medienText(type: String?, msgtype: String?) -> String? {
        if type == "m.sticker" { return "Sticker" }
        return switch msgtype {
        case "m.image": "📷 Bild"
        case "m.video": "🎬 Video"
        case "m.audio": "🎤 Sprachnachricht"
        case "m.file": "📎 Datei"
        case "m.location": "📍 Standort"
        default: nil
        }
    }

    /// A title the extension may set before decryption and the member look-up have run, so a push the system cuts
    /// short still names who or what it is about instead of „Neue Nachricht / Neue Nachricht“. Nil when nothing
    /// may or can be named: under „Nur ‚Neue Nachricht‘“ nothing of the chat is set (the hand-over cuts the same way).
    /// In order: the pushed event's sender, the group's name from the origin line („WhatsApp · Gruppe · Familie“),
    /// in a direct chat the partner's name the app cached for this room (the only sender there is).
    public static func fruehTitel(vorschau: MitteilungsVorschau, absender: String?, herkunft: String?,
                                  raumTitel: String?) -> String? {
        guard vorschau.zeigtAbsender else { return nil }
        if let absender, !absender.isEmpty { return absender }
        let teile = (herkunft ?? "").components(separatedBy: " · ")
        if teile.count >= 3, teile[1] == "Gruppe" {
            let name = teile.dropFirst(2).joined(separator: " · ")
            if !name.isEmpty { return name }
        }
        if teile.count == 2, teile[1] == "Direkt", let raumTitel, !raumTitel.isEmpty { return raumTitel }
        return nil
    }
}

/// The notification cache the app leaves for the extension: one entry per room, each bound to the event it describes.
/// An entry without that binding — from an older build — never matches, so an upgrade cannot show old text either.
public enum MitteilungsCache {
    public typealias Eintraege = [String: [String: String]]

    private static let eventKey = "event"
    private static let titleKey = "title"
    private static let bodyKey = "body"

    public static func eintragen(_ eintraege: inout Eintraege, roomID: String, eventID: String, title: String, body: String) {
        eintraege[roomID] = [eventKey: eventID, titleKey: title, bodyKey: body]
    }

    public static func entfernen(_ eintraege: inout Eintraege, roomID: String) {
        eintraege[roomID] = nil
    }

    /// Only text that belongs to `eventID`. Same room, another event: nil.
    public static func text(_ eintraege: Eintraege, roomID: String, eventID: String) -> (title: String, body: String)? {
        guard let entry = eintraege[roomID], entry[eventKey] == eventID,
              let title = entry[titleKey], !title.isEmpty,
              let body = entry[bodyKey], !body.isEmpty else { return nil }
        return (title, body)
    }

    /// The sender name of the room's last cached message, whichever event it was. Only for a direct chat, where it is
    /// the partner; never for text (that stays bound to its event).
    public static func titel(_ eintraege: Eintraege, roomID: String) -> String? {
        eintraege[roomID]?[titleKey].flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func kodieren(_ eintraege: Eintraege) -> Data? { try? JSONEncoder().encode(eintraege) }

    public static func dekodieren(_ data: Data) -> Eintraege {
        (try? JSONDecoder().decode(Eintraege.self, from: data)) ?? [:]
    }
}

/// What a reaction push may show and when it may show nothing. The extension and the app share it, so the system
/// notification and the toast cannot drift apart.
public enum ReaktionshinweisPush {
    public struct Inhalt: Equatable, Sendable {
        public let title: String
        public let subtitle: String?
        public let body: String
        public let roomID: String
        public let eventID: String

        public init(title: String, subtitle: String?, body: String, roomID: String, eventID: String) {
            self.title = title
            self.subtitle = subtitle
            self.body = body
            self.roomID = roomID
            self.eventID = eventID
        }
    }

    /// A hint is allowed only with the switch on, a known own user, a foreign reaction author and a target that is the
    /// user's own. Any missing fact is a no: the extension must not speak on a guess.
    public static func erlaubt(reaktionSender: String, zielSender: String?, eigen: String?, reaktionenAn: Bool,
                               stumm: Bool) -> Bool {
        guard reaktionenAn, !stumm, let eigen, !eigen.isEmpty else { return false }
        return reaktionSender != eigen && zielSender == eigen
    }

    /// „Tobi ❤️“ over „auf „…““; the target's id is the notification's event id, so a tap lands on the message.
    public static func inhalt(person: String, emoji: String, zielMsgtype: String?, zielBody: String?,
                              source: String?, roomID: String, zielEventID: String) -> Inhalt {
        let saubererName = Fremdtext.saeubere(person, grenze: Fremdtext.reaktionNameGrenze)
        let name = saubererName.isEmpty ? "Jemand" : saubererName
        let sauberesEmoji = Fremdtext.saeubere(emoji, grenze: Fremdtext.reaktionEmojiGrenze)
        return Inhalt(title: "\(name) \(sauberesEmoji)".trimmingCharacters(in: .whitespaces),
                      subtitle: source,
                      body: "auf \(ReaktionshinweisWort.bezug(msgtype: zielMsgtype, body: zielBody))",
                      roomID: roomID, eventID: zielEventID)
    }
}

/// The short reference a reaction hint shows for the message it points at. It lives beside the push wording because the
/// app and the notification extension both use it, and the extension has no access to the message model.
public enum ReaktionshinweisWort {
    public static let maxExcerpt = Fremdtext.reaktionBezugGrenze

    /// `msgtype` and `body` of the reacted-to event; nil body is an encrypted event the extension cannot read. Media
    /// has no text to quote and gets a plain description, everything else a cleaned, cut excerpt in German quotes.
    /// The cleaning is `Fremdtext.saeubere` — the same rule as every other foreign text in the app.
    public static func bezug(msgtype: String?, body: String?) -> String {
        switch msgtype {
        case "m.image": return "dein Foto"
        case "m.video": return "dein Video"
        case "m.audio": return "deine Sprachnachricht"
        case "m.file": return "deine Datei"
        case "m.location": return "deinen Standort"
        default:
            guard let body else { return "deine Nachricht" }
            let sauber = Fremdtext.saeubere(body, grenze: maxExcerpt + 1)
            guard !sauber.isEmpty else { return "deine Nachricht" }
            let gekuerzt = sauber.count > maxExcerpt
            let kurz = String(sauber.prefix(maxExcerpt))
            return "„\(kurz)\(gekuerzt ? "…" : "")“"
        }
    }
}

/// Which pushed events may speak with their own words. An edit, a reaction or a receipt relates to an older event;
/// showing its content would repeat that older message under a new event.
public enum Mitteilungsereignis {
    /// Types whose `content.body` is the pushed message itself.
    public static let messageTypes: Set<String> = ["m.room.message", "m.room.encrypted", "m.sticker",
                                                   "m.poll.start", "org.matrix.msc3381.poll.start"]

    /// `relation` is `content["m.relates_to"]["rel_type"]`, nil when the event carries none.
    public static func istMitteilung(type: String?, relation: String?) -> Bool {
        guard let type, messageTypes.contains(type) else { return false }
        return relation != "m.replace" && relation != "m.annotation"
    }

    /// What a push may take from one event's JSON. The extension reads it from the homeserver's `/event` answer and,
    /// for an encrypted room, from the SDK's decrypted event; both go through this one reading.
    public struct Gelesen: Sendable, Equatable {
        public let senderID: String?
        /// Nil for ciphertext and for every event that is no message of its own.
        public let body: String?
        /// False for a reaction, an edit or any other event that is no message of its own: it must not speak with
        /// text at all, and no text of another event may stand in for it.
        public let isMessage: Bool
        public let type: String?
        /// `m.relates_to.rel_type` when the event carries a relation.
        public let relType: String?
        /// The event a relation points at.
        public let relatesTo: String?
        /// `m.relates_to.key` of an annotation.
        public let emoji: String?
        /// The message's `msgtype` for media labels in a reaction hint.
        public let msgtype: String?
        /// The story's small picture (`mxc://`) of a story reaction or answer, when the bridge uploaded one (#67).
        public var storyBild: String? = nil

        /// Still ciphertext: the text needs the room key, which only the SDK's store holds.
        public var istVerschluesselt: Bool { type == "m.room.encrypted" }
    }

    public static func lies(_ json: [String: Any]) -> Gelesen {
        let content = json["content"] as? [String: Any]
        let relates = content?["m.relates_to"] as? [String: Any]
        let relation = relates?["rel_type"] as? String
        let type = json["type"] as? String
        let isMessage = istMitteilung(type: type, relation: relation)
        // A story reaction speaks as „Hat mit 😍 auf deine Story reagiert“, the room list's words (#67).
        let body = isMessage && !istDateiname(content: content) ? text(content: content).map { StoryBezug.vorschau($0) ?? $0 } : nil
        return Gelesen(senderID: json["sender"] as? String, body: body?.isEmpty == false ? body : nil,
                       isMessage: isMessage, type: type, relType: relation,
                       relatesTo: relates?["event_id"] as? String, emoji: relates?["key"] as? String,
                       msgtype: content?["msgtype"] as? String,
                       storyBild: body.flatMap { _ in StoryBezug.vorschaubild(content: content,
                                                                           sender: json["sender"] as? String,
                                                                           roh: text(content: content)) })
    }

    /// MSC2530 (same rule as `MedienUnterschrift`): a picture, video or voice message whose `filename` is missing,
    /// blank or equal to `body` carries its file name in `body`, not a caption (Telegram bridge: „image.jpg“,
    /// „Voice message.ogg“). It must not speak as text; the push then names the kind like the room list (#86).
    /// Files keep their name: the room list shows it too („📎 report.pdf“).
    static func istDateiname(content: [String: Any]?) -> Bool {
        guard let content, ["m.image", "m.video", "m.audio"].contains(content["msgtype"] as? String ?? ""),
              let body = content["body"] as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return MedienUnterschrift.erkenne(filename: content["filename"] as? String ?? "", body: body) == nil
    }

    /// The words of an event: `body`; when that is empty (a bridge that sends only `formatted_body`) the HTML text;
    /// for a poll its question. Nil when the event has none of these. The Mac's rows use the same HTML rule
    /// (`SDKMapping`), so a push and a row never disagree about whether a message has text.
    static func text(content: [String: Any]?) -> String? {
        guard let content else { return nil }
        if let body = content["body"] as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return LinkText.klar(body) }
        if content["format"] as? String == "org.matrix.custom.html", let html = content["formatted_body"] as? String {
            let klar = klartext(html: html)
            if !klar.isEmpty { return klar }
        }
        let umfrage = content["org.matrix.msc3381.poll.start"] as? [String: Any] ?? content["m.poll"] as? [String: Any]
        if let frage = umfrage?["question"] as? [String: Any] {
            let wort = frage["org.matrix.msc1767.text"] as? String ?? frage["body"] as? String
                ?? (frage["m.text"] as? [[String: Any]])?.compactMap { $0["body"] as? String }.first
            if let wort, !wort.isEmpty { return "📊 Umfrage: \(wort)" }
        }
        return nil
    }

    /// HTML of a `formatted_body` as plain words: line breaks and paragraphs become newlines, tags go, the common
    /// entities are decoded. Not a renderer: a notification and a row preview only need the words.
    public static func klartext(html: String) -> String {
        // The reply fallback goes first (found linearly: an open without its end stops the search), then the text is
        // bounded: the patterns below backtrack from every `<` to the end of an unfinished tag, so a 64 KB body of
        // `<a <a …` took 20 s on the main thread. A cut never leaves half a tag and says so with an ellipsis.
        var text = entferneAntwortzitat(html)
        var gekuerzt = false
        if text.count > 8192 {
            text = String(text.prefix(8192))
            if let offen = text.lastIndex(of: "<"), !text[offen...].contains(">") { text = String(text[..<offen]) }
            gekuerzt = true
        }
        for muster in [#"(?s)<!--.*?-->"#, #"(?is)<(style|script)\b.*?</\1\s*>"#] {
            text = text.replacingOccurrences(of: muster, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</div>|</li>"#, with: "\n", options: .regularExpression)
        // A tag ends at the first `>` outside a quoted attribute value.
        text = text.replacingOccurrences(of: #"<[a-zA-Z/!][^>"']*(?:(?:"[^"]*"|'[^']*')[^>"']*)*>"#, with: "",
                                         options: .regularExpression)
        // Entities in one pass, so `&amp;#34;` stays `&#34;` and nothing decodes twice. Go bridges write `&#34;`.
        text = entitaeten(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return gekuerzt ? text + "…" : text
    }

    static func entferneAntwortzitat(_ html: String) -> String {
        var rest = Substring(html)
        var ergebnis = ""
        while let auf = rest.range(of: "<mx-reply>", options: .caseInsensitive) {
            guard let zu = rest.range(of: "</mx-reply>", options: .caseInsensitive, range: auf.upperBound..<rest.endIndex) else { break }
            ergebnis += rest[..<auf.lowerBound]
            rest = rest[zu.upperBound...]
        }
        return ergebnis + rest
    }

    /// Numeric (`&#34;`, `&#x27;`) and the common named entities as their characters, in one pass. Only valid scalars;
    /// anything else stays as written.
    private static func entitaeten(_ text: String) -> String {
        let benannt = ["nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&"]
        guard let muster = try? NSRegularExpression(pattern: "&(?:#([0-9]{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-z]{2,5}));") else { return text }
        var ergebnis = ""
        var ende = text.startIndex
        for treffer in muster.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let ganz = Range(treffer.range, in: text) else { continue }
            func teil(_ n: Int) -> Substring? { Range(treffer.range(at: n), in: text).map { text[$0] } }
            let ersatz: String? = if let d = teil(1).flatMap({ UInt32($0) }) { Unicode.Scalar(d).map(String.init) }
                else if let h = teil(2).flatMap({ UInt32($0, radix: 16) }) { Unicode.Scalar(h).map(String.init) }
                else { teil(3).flatMap { benannt[String($0)] } }
            ergebnis += text[ende..<ganz.lowerBound]
            ergebnis += ersatz ?? String(text[ganz])
            ende = ganz.upperBound
        }
        return ergebnis + text[ende...]
    }

    /// The same for an event as JSON text, e.g. the SDK's `rawEvent`. Nil for anything that is no JSON object.
    public static func lies(json text: String) -> Gelesen? {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return lies(json)
    }
}

/// „Nachrichtentext in Mitteilungen“: how much of a message a notification shows. Text is the default; the
/// choice applies to the push on the iPhone and to the Mac's own notifications alike.
public enum MitteilungsVorschau: String, CaseIterable, Sendable, Codable {
    /// Sender and text.
    case text
    /// Sender, but „Neue Nachricht“ instead of the text.
    case absender
    /// Only „Neue Nachricht“: no sender, no chat, no picture.
    case nichts

    public var titel: String {
        switch self {
        case .text: "Text zeigen"
        case .absender: "Nur Absender"
        case .nichts: "Nur „Neue Nachricht“"
        }
    }

    /// The sender's face and name may appear (communication notification).
    public var zeigtAbsender: Bool { self != .nichts }

    /// A reply from the notification needs to see who is written to and what was said: only the full preview.
    public var erlaubtAntwort: Bool { self == .text }

    /// Text zeigen < Nur Absender < Nur „Neue Nachricht“. Where a push's service is not certain, the strictest choice
    /// that could apply wins: a push never shows more than one of them allows (docs/MITTEILUNGEN.md).
    public static func strengste(_ wahlen: some Sequence<MitteilungsVorschau>) -> MitteilungsVorschau {
        wahlen.max { $0.strenge < $1.strenge } ?? .text
    }

    private var strenge: Int {
        switch self {
        case .text: 0
        case .absender: 1
        case .nichts: 2
        }
    }
}

/// The choice the extension found for one push. `geschrieben` is false while the app has not mirrored any choice yet
/// (the first push after the update): the text may then come from the app's cache as before, but the extension
/// opens no crypto store until it knows the user wants text.
public struct PushVorschau: Equatable, Sendable {
    public let wahl: MitteilungsVorschau
    public let geschrieben: Bool

    public init(wahl: MitteilungsVorschau, geschrieben: Bool) {
        self.wahl = wahl
        self.geschrieben = geschrieben
    }

    public static let ungeschrieben = PushVorschau(wahl: .text, geschrieben: false)
}

extension MitteilungsPush {
    public struct Sichtbar: Equatable, Sendable {
        public let title: String
        public let subtitle: String
        public let body: String
    }

    public static let reaktionFallback = "Neue Reaktion"

    /// The extension opens the crypto store only for a ciphertext whose text is to be shown, with a written choice,
    /// and when the app has not left that very event's text already.
    public static func darfEntschluesseln(verschluesselt: Bool, vorschau: PushVorschau, zwischengespeichert: Bool) -> Bool {
        verschluesselt && vorschau.geschrieben && vorschau.wahl == .text && !zwischengespeichert
    }

    /// The hand-over rule of the extension, also at expiry: a message push shows no more than its choice. Only the
    /// empty content that keeps a push off the screen (`begrenzen` false) and a push that names no message pass as
    /// they are.
    public static func uebergabe(title: String, subtitle: String, body: String, reaktion: Bool, nachricht: Bool,
                                 begrenzen: Bool, vorschau: MitteilungsVorschau) -> Sichtbar {
        guard begrenzen, nachricht else { return Sichtbar(title: title, subtitle: subtitle, body: body) }
        return sichtbar(title: title, subtitle: subtitle, body: body, vorschau: vorschau, reaktion: reaktion)
    }

    /// What a notification may show under `vorschau`. Every path that hands a notification to the system ends here —
    /// the extension's normal end, its expiry and the Mac's own notifications — so no path can show more than chosen.
    public static func sichtbar(title: String, subtitle: String, body: String, vorschau: MitteilungsVorschau,
                                reaktion: Bool = false) -> Sichtbar {
        switch vorschau {
        case .text:
            Sichtbar(title: title, subtitle: subtitle, body: body)
        case .absender:
            Sichtbar(title: title, subtitle: subtitle, body: reaktion ? reaktionFallback : fallbackBody)
        case .nichts:
            Sichtbar(title: reaktion ? reaktionFallback : fallbackTitle, subtitle: "", body: "")
        }
    }
}
