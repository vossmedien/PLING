import Foundation
import MNCore

/// One live `m.reaction` event, reduced to what a hint needs. Parsing is deliberately strict: an annotation without
/// an emoji is a removal (or a redaction relayed by a bridge) and never a hint, and a missing target cannot be guided
/// to. Nothing here touches the network or the SDK.
public struct Reaktionsereignis: Equatable, Sendable {
    public let eventID: String
    public let sender: String
    public let emoji: String
    public let zielEventID: String
    public let timestamp: Date

    public init(eventID: String, sender: String, emoji: String, zielEventID: String, timestamp: Date) {
        self.eventID = eventID
        self.sender = sender
        self.emoji = emoji
        self.zielEventID = zielEventID
        self.timestamp = timestamp
    }

    /// The content of `m.reaction`: `m.relates_to` with `rel_type: m.annotation`, the target and the key. A reaction
    /// that was removed is a redaction in Matrix, and bridges that relay it as an empty key stay silent as well.
    public init?(contentJSON: String, eventID: String, sender: String, timestamp: UInt64) {
        guard let data = contentJSON.data(using: .utf8),
              let content = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        self.init(content: content, eventID: eventID, sender: sender,
                  timestamp: Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000))
    }

    /// The same reading for an event that is already parsed, a `/messages` page for example.
    init?(content: [String: Any], eventID: String, sender: String, timestamp: Date) {
        guard !eventID.isEmpty, !sender.isEmpty,
              let relation = content["m.relates_to"] as? [String: Any],
              relation["rel_type"] as? String == "m.annotation",
              let ziel = relation["event_id"] as? String, !ziel.isEmpty,
              let key = relation["key"] as? String else { return nil }
        // Control and bidi characters out, then exactly one grapheme cluster. An overlong or composed key is a
        // broken bridge or an attack, not a reaction this app may show.
        let sauber = Fremdtext.saeubere(key, grenze: Fremdtext.reaktionEmojiGrenze)
        guard let emoji = sauber.count == 1 ? sauber : Self.eigenesEmoji(key) else { return nil }
        self.init(eventID: eventID, sender: sender, emoji: emoji, zielEventID: ziel, timestamp: timestamp)
    }

    /// A service's own emoji: a picture (`mxc://`, Telegram custom emoji, Discord) shows as ✨, a short name (`:party:`,
    /// Slack) as written. Anything else stays no reaction.
    static func eigenesEmoji(_ key: String) -> String? {
        if key.hasPrefix("mxc://"), key.count <= 255 { return "✨" }
        guard key.hasPrefix(":"), key.hasSuffix(":"), key.count > 2 else { return nil }
        let name = key.dropFirst().dropLast()
        guard (1...32).contains(name.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_+-".contains($0)) }) else { return nil }
        return ":\(name):"
    }
}

/// The message a reaction points at. `istEigene` is the whole filter: reactions on someone else's message are none
/// of the user's business, and without the target the hint would have to guess.
public struct Reaktionsziel: Equatable, Sendable {
    public let eventID: String
    public let istEigene: Bool
    /// Short reference for the toast: an excerpt of the own text, or "dein Foto", "deine Sprachnachricht", …
    public let bezug: String

    public init(eventID: String, istEigene: Bool, bezug: String) {
        self.eventID = eventID
        self.istEigene = istEigene
        self.bezug = bezug
    }
}

/// A hint the app may show. The reaction's event id is the identity: the same live event never produces two hints.
public struct Reaktionshinweis: Identifiable, Equatable, Sendable {
    public let id: String
    public let roomID: String
    public let roomName: String
    public let network: Network
    public let person: String
    public let emoji: String
    public let bezug: String
    public let zielEventID: String
    public let timestamp: Date

    public init(id: String, roomID: String, roomName: String, network: Network, person: String, emoji: String,
                bezug: String, zielEventID: String, timestamp: Date) {
        self.id = id
        self.roomID = roomID
        self.roomName = roomName
        self.network = network
        self.person = person
        self.emoji = emoji
        self.bezug = bezug
        self.zielEventID = zielEventID
        self.timestamp = timestamp
    }

    /// The one line the toast and VoiceOver read, e.g. „Tobi ❤️ auf „Schick mir die PDF…““.
    public var zeile: String { "\(person) \(emoji) auf \(bezug)" }
}

/// Why a reaction produces no hint. The raw value is for tests and diagnostics only, never shown or logged.
public enum ReaktionshinweisGrund: String, Equatable, Sendable {
    case ausgeschaltet
    case eigeneReaktion
    case bereitsGesehen
    case zielUnbekannt
    case zielNichtEigen
    case pausiert
    case stumm
    case archiviert
    case zurueckgestellt
    case richtlinie
    case chatSichtbar
}

/// Everything outside the event that decides whether a hint may appear. Kept as a value so the rule has one place and
/// the tests can name each switch.
public struct ReaktionshinweisLage: Sendable {
    /// The account setting „Reaktionen melden“.
    public var reaktionenAn = true
    public var stumm = false
    public var archiviert = false
    public var zurueckgestellt = false
    public var pausiert = false
    /// The existing notification policy for this chat; a switched-off chat stays silent.
    public var richtlinieErlaubt = true
    /// The chat is open in front of the user and the reacted-to message is loaded: the reaction bar there is the hint.
    public var chatSichtbar = false
    /// The event id was already handled, also before a restart.
    public var bereitsGesehen = false

    public init(reaktionenAn: Bool = true, stumm: Bool = false, archiviert: Bool = false, zurueckgestellt: Bool = false,
                pausiert: Bool = false, richtlinieErlaubt: Bool = true, chatSichtbar: Bool = false,
                bereitsGesehen: Bool = false) {
        self.reaktionenAn = reaktionenAn
        self.stumm = stumm
        self.archiviert = archiviert
        self.zurueckgestellt = zurueckgestellt
        self.pausiert = pausiert
        self.richtlinieErlaubt = richtlinieErlaubt
        self.chatSichtbar = chatSichtbar
        self.bereitsGesehen = bereitsGesehen
    }
}

/// The single filter for reaction hints. Order matters: the setting and the user's own reaction come first, a missing
/// target never guesses, and a chat the user switched off stays off before the on-screen exception.
public enum ReaktionshinweisRegel {
    /// A live hint only. After a long pause the delta sync can replay events the phone already pushed; anything older
    /// than the sync-ready moment or the short window is no news the user needs on screen.
    public static func istFrisch(_ zeitpunkt: Date, syncBereit: Date, jetzt: Date = Date(),
                                 fenster: TimeInterval = 120) -> Bool {
        zeitpunkt >= syncBereit && jetzt.timeIntervalSince(zeitpunkt) <= fenster
    }

    public static func grund(_ ereignis: Reaktionsereignis, eigenUserID: String, ziel: Reaktionsziel?,
                             lage: ReaktionshinweisLage) -> ReaktionshinweisGrund? {
        guard lage.reaktionenAn else { return .ausgeschaltet }
        guard ereignis.sender != eigenUserID else { return .eigeneReaktion }
        guard !lage.bereitsGesehen else { return .bereitsGesehen }
        guard let ziel else { return .zielUnbekannt }
        guard ziel.istEigene else { return .zielNichtEigen }
        guard !lage.pausiert else { return .pausiert }
        guard !lage.stumm else { return .stumm }
        guard !lage.archiviert else { return .archiviert }
        guard !lage.zurueckgestellt else { return .zurueckgestellt }
        guard lage.richtlinieErlaubt else { return .richtlinie }
        guard !lage.chatSichtbar else { return .chatSichtbar }
        return nil
    }
}

/// The wording of hints. One place for the toast, the system notification and VoiceOver, so all three say the same.
public enum ReaktionshinweisText {
    /// An excerpt is a preview, not the message: whitespace is folded, long text is cut, and the German quotes make
    /// clear that the words are the user's own. Media has no text to quote and gets a plain description.
    public static func bezug(kind: MessageKind, body: String) -> String {
        switch kind {
        case .text, .notice, .emote:
            return ReaktionshinweisWort.bezug(msgtype: nil, body: body)
        case .image: return "dein Foto"
        case .video: return "dein Video"
        case .audio: return "deine Sprachnachricht"
        case .file: return "deine Datei"
        case .location: return "deinen Standort"
        case .sticker: return "deinen Sticker"
        case .undecryptable: return "deine Nachricht"
        case .redacted: return "deine gelöschte Nachricht"
        case .other: return "deine Nachricht"
        }
    }

    /// One reaction, e.g. „Tobi ❤️ auf „Schick mir die PDF…““.
    public static func einzel(_ hinweis: Reaktionshinweis) -> String { hinweis.zeile }

    /// Several reactions shortly after another are one hint, never a stack of banners. The count is reactions, the
    /// second number the chats they came from.
    public static func sammlung(_ hinweise: [Reaktionshinweis]) -> String {
        guard let erster = hinweise.first else { return "" }
        guard hinweise.count > 1 else { return einzel(erster) }
        let chats = Set(hinweise.map(\.roomID)).count
        let reaktionen = hinweise.count == 1 ? "1 Reaktion" : "\(hinweise.count) Reaktionen"
        let raeume = chats == 1 ? "1 Chat" : "\(chats) Chats"
        return "\(reaktionen) in \(raeume)"
    }

    /// Title and second line for the toast. A single hint names person and emoji in the title; a collection names the
    /// count and lists the first reactions below it.
    public static func darstellung(_ hinweise: [Reaktionshinweis]) -> (titel: String, unterzeile: String) {
        guard let erster = hinweise.first else { return ("", "") }
        guard hinweise.count > 1 else { return ("\(erster.person) \(erster.emoji)", "auf \(erster.bezug)") }
        let namen = hinweise.prefix(3).map { "\($0.person) \($0.emoji)" }.joined(separator: " · ")
        return (sammlung(hinweise), namen)
    }
}

/// Remembers reaction event ids across restarts, so a replayed live event after a reconnect cannot show a second hint
/// and an old reaction that arrives with the first sync never shows one at all. Only ids are stored, no text, no room,
/// no person. The list is bounded: the oldest ids fall out first.
public final class ReaktionshinweisGedaechtnis: @unchecked Sendable {
    public static let schluessel = "messingno.reaktionen.gesehen.v1"
    static let grenze = 200

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var ids: [String]

    public init(defaults: UserDefaults = .standard, key: String = ReaktionshinweisGedaechtnis.schluessel) {
        self.defaults = defaults
        self.key = key
        self.ids = defaults.stringArray(forKey: key) ?? []
    }

    public func enthaelt(_ id: String) -> Bool {
        lock.withLock { ids.contains(id) }
    }

    /// Stores the id and writes the bounded list. Called before the hint is decided, so even a suppressed hint cannot
    /// be shown again by a replay.
    public func merke(_ id: String) {
        guard !id.isEmpty else { return }
        let neu: [String] = lock.withLock {
            guard !ids.contains(id) else { return ids }
            ids.append(id)
            if ids.count > Self.grenze { ids.removeFirst(ids.count - Self.grenze) }
            return ids
        }
        defaults.set(neu, forKey: key)
    }

    public func leeren() {
        lock.withLock { ids = [] }
        defaults.removeObject(forKey: key)
    }
}
