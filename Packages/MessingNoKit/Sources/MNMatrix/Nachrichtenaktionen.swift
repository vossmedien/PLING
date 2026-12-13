import Foundation

/// How a reply reaches the service.
public enum Antwortweg: Sendable, Equatable {
    /// `m.relates_to.m.in_reply_to`; the bridge turns it into the service's own reply or quote.
    case nativ
    /// The bridge drops the relation (Slack bridge: threads only, `reply` not offered). The quote travels in the
    /// text, so the other side still sees what the answer refers to.
    case zitat

    /// The room's own `com.beeper.room_features` decide; without them the bridge source default applies
    /// (mautrix `capabilities.go`: WhatsApp, Signal, Telegram, Meta full replies, Slack none).
    public static func fuer(network: Network, features: BridgeRoomFeatures?) -> Antwortweg {
        if let reply = features?.reply { return reply ? .nativ : .zitat }
        return network == .slack ? .zitat : .nativ
    }

    /// One sentence above the composer when the reply is only a quote; nil for a real reply.
    public func hinweis(_ network: Network) -> String? {
        self == .zitat
            ? "\(network.displayName) kennt keine Antworten. Pling setzt das Zitat in den Text oder die Bildunterschrift."
            : nil
    }
}

/// What the composer sends for a reply: the text, and the event it answers when the service understands replies.
public enum Antwortbezug {
    public struct Ausgang: Equatable, Sendable {
        public let text: String
        /// Event ID for `sendReply`; nil sends a plain message.
        public let antwortAuf: String?
    }

    /// The longest quote carried into the text; the rest ends with „…“.
    static let zitatLaenge = 140

    public static func ausgang(text: String, antwort: ChatMessage?, weg: Antwortweg) -> Ausgang {
        guard let antwort, let eventID = antwort.eventID else { return Ausgang(text: text, antwortAuf: nil) }
        switch weg {
        case .nativ:
            return Ausgang(text: text, antwortAuf: eventID)
        case .zitat:
            let zeile = "> \(antwort.senderName): \(zitat(antwort))"
            return Ausgang(text: text.isEmpty ? zeile : "\(zeile)\n\n\(text)", antwortAuf: nil)
        }
    }

    /// The reply part of an attachment, voice message, contact or location: the relation for a service with
    /// replies, otherwise the quote in front of the caption, so the reference never drops silently. Every
    /// non-text send path asks this one rule. A poll carries no relation on any service and stays outside.
    public static func beschriftung(_ caption: String?, antwort: ChatMessage?,
                                    weg: Antwortweg) -> (caption: String?, antwortAuf: String?) {
        let ausgang = ausgang(text: caption ?? "", antwort: antwort, weg: weg)
        return (ausgang.text.isEmpty ? nil : ausgang.text, ausgang.antwortAuf)
    }

    /// The short form of a message for the quote preview and the quote fallback: its text on one line, or the kind
    /// of attachment.
    public static func zitat(_ message: ChatMessage) -> String {
        let roh: String = switch message.kind {
        case .image: message.caption ?? "Foto"
        case .video: message.caption ?? "Video"
        case .audio: "Sprachnachricht"
        case .file: message.caption ?? "Datei"
        case .location: "Standort"
        case .sticker: "Sticker"
        case .redacted: "Gelöschte Nachricht"
        case .undecryptable: "Nachricht"
        case .text, .notice, .emote, .other: message.body
        }
        let zeile = roh.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard zeile.count > zitatLaenge else { return zeile }
        return String(zeile.prefix(zitatLaenge - 1)) + "…"
    }
}

/// The entries of the message menu under the reaction bar. One rule for iPhone (long-press overlay) and the lab, so
/// a message only offers what really works for it.
public enum Nachrichtenaktion: String, CaseIterable, Sendable {
    case antworten, bearbeiten, kopieren, weiterleiten, merken, info, loeschen

    public var titel: String {
        switch self {
        case .antworten: "Antworten"
        case .bearbeiten: "Bearbeiten"
        case .kopieren: "Kopieren"
        case .weiterleiten: "Weiterleiten"
        case .merken: "Merken"
        case .info: "Info"
        case .loeschen: "Löschen"
        }
    }

    public var symbol: String {
        switch self {
        case .antworten: "arrowshape.turn.up.left"
        case .bearbeiten: "pencil"
        case .kopieren: "doc.on.doc"
        case .weiterleiten: "arrowshape.turn.up.right"
        case .merken: "bookmark"
        case .info: "info.circle"
        case .loeschen: "trash"
        }
    }

    /// Which actions this message offers.
    /// - Parameter kannLoeschen: `ConversationModel.kannLoeschen` (power levels, sending state, already redacted).
    /// - Parameter kannBearbeiten: `ConversationModel.kannBearbeiten` (own text, the bridge's edit rule and window).
    public static func verfuegbar(fuer message: ChatMessage, kannLoeschen: Bool,
                                  kannBearbeiten: Bool = false) -> [Nachrichtenaktion] {
        let gesendet = message.eventID != nil && message.sendState != .failed
        let entfernt = message.kind == .redacted || message.kind == .undecryptable
        let hatText = !message.body.isEmpty && !entfernt && istText(message.kind)
        var aktionen: [Nachrichtenaktion] = []
        // A reply needs the event it refers to; a local echo or a failed send has none yet.
        if gesendet, !entfernt { aktionen.append(.antworten) }
        if kannBearbeiten, hatText, message.isOwn { aktionen.append(.bearbeiten) }
        if hatText { aktionen.append(.kopieren) }
        // Text and attachments alike: a voice message, picture, film, file or sticker goes out as itself.
        if Weiterleitung.art(fuer: message) != nil { aktionen.append(.weiterleiten) }
        if gesendet, !entfernt { aktionen.append(.merken) }
        if message.isOwn, gesendet { aktionen.append(.info) }
        if kannLoeschen { aktionen.append(.loeschen) }
        return aktionen
    }

    private static func istText(_ kind: MessageKind) -> Bool {
        switch kind {
        case .text, .notice, .emote: true
        default: false
        }
    }
}
