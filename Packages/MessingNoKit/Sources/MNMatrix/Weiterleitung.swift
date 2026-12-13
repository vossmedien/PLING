import Foundation
import MatrixRustSDK

/// A forwarded message names its original sender in the first line of its text. That line is the only marker that
/// reaches every reader: bridges (WhatsApp, Telegram, Signal, …) and foreign Matrix clients show the plain `body`,
/// and they show it first. Pling recognises the line again and draws it as a small header above the text instead of
/// repeating it inside the bubble.
///
/// Why the text and not an own content field: the SDK's typed content (`RoomMessageEventContentWithoutRelation`)
/// only exposes `withMentions`, and `MessageContent` carries `msgType`, `body`, `isEdited` and `mentions` — no
/// custom field. `Room.sendRaw` could carry one, but it posts the event straight to the server without a local
/// echo (matrix-sdk `room/futures.rs`, `SendRawMessageLikeEvent`), so the sender would not see the forwarded
/// message until the next sync. The first line therefore is the way, at the price that a text someone typed
/// exactly as `↪ Weitergeleitet von <Name>` looks like a forward too.
public enum Weiterleitung {
    /// The start of the marker line, as it goes out in `body`. Kept stable: it is what other clients read.
    public static let marke = "↪ Weitergeleitet von "
    /// The name used when the original sender has no display name.
    public static let ohneName = "dir"
    /// The small header above the bubble.
    public static let kopf = "↪ Weitergeleitet"
    /// What a room list and a notification say before the text.
    public static let vorschauMarke = "Weitergeleitet"
    /// A display name is foreign text: the same budget as a reaction hint's person.
    static let nameGrenze = 60

    /// A recognised forward: who wrote the original, and the text without the marker line.
    public struct Erkannt: Equatable, Sendable {
        public let absender: String
        public let text: String

        public init(absender: String, text: String) {
            self.absender = absender
            self.text = text
        }
    }

    /// Who a forwarded copy must name: the first author of an already forwarded message stays the first author
    /// (WhatsApp behaves the same), otherwise the message's own sender.
    public static func absender(fuer message: ChatMessage) -> String {
        message.weitergeleitetVon ?? message.senderName
    }

    /// The body of a forward: the marker line, then the original text unchanged. Formatting markers stay as they
    /// are, so `Nachrichteninhalt.fuer` produces the same `formatted_body` the original had.
    public static func body(_ text: String, absender: String) -> String {
        "\(marke)\(name(absender))\n\(text)"
    }

    /// The SDK content of a forward: body plus the same formatted body every other outgoing text gets.
    public static func inhalt(_ text: String, absender: String) -> RoomMessageEventContentWithoutRelation {
        Nachrichteninhalt.fuer(body(text, absender: absender))
    }

    /// The body as the event carries it: a forwarded message gets its marker line back. For comparisons that use a
    /// preview built from the server's content (room list, notification), not the stripped row text.
    public static func gesendet(_ message: ChatMessage) -> String {
        guard let absender = message.weitergeleitetVon else { return message.body }
        return body(message.body, absender: absender)
    }

    /// Recognises a forward at the first line of a body. The marker must start the body and name somebody;
    /// everything after the first line is the original text, unchanged.
    public static func erkenne(_ body: String) -> Erkannt? {
        let normalisiert = body.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalisiert.hasPrefix(marke) else { return nil }
        let rest = normalisiert.dropFirst(marke.count)
        let zeilenende = rest.firstIndex(of: "\n")
        let roh = zeilenende.map { String(rest[..<$0]) } ?? String(rest)
        let name = Fremdtext.saeubere(roh, grenze: nameGrenze)
        // A line without a name is somebody's sentence, not a forward: `↪ Weitergeleitet von` alone says nothing.
        guard !name.isEmpty else { return nil }
        let text = zeilenende.map { String(rest[rest.index(after: $0)...]) } ?? ""
        return Erkannt(absender: name, text: text)
    }

    /// The small header above the bubble.
    public static func kopfzeile(_ absender: String) -> String {
        "\(kopf) · \(name(absender))"
    }

    /// What a room list and a notification show instead of the raw marker line. Nil for a normal message.
    public static func vorschau(_ body: String) -> String? {
        guard let erkannt = erkenne(body) else { return nil }
        return erkannt.text.isEmpty ? vorschauMarke : "\(vorschauMarke): \(erkannt.text)"
    }

    /// A display name is foreign text: control and bidi characters out, one line, a fixed budget. An empty name
    /// falls back to „dir“, so the line never reads „von “.
    static func name(_ roh: String) -> String {
        let sauber = Fremdtext.saeubere(roh, grenze: nameGrenze)
        return sauber.isEmpty ? ohneName : sauber
    }
}
