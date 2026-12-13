import Foundation
import MNCore
import MatrixRustSDK

/// How a message leaves when it is forwarded. A text goes out again with the marker line (`Weiterleitung`); an
/// attachment goes out as the very event content it arrived with, so the receiver gets the same voice message,
/// picture, film, file or sticker and nothing is downloaded or uploaded again.
///
/// Before this, „Weiterleiten“ only knew text: the iPhone menu hid it for every attachment, and the Mac menu offered
/// it for any non-empty body, which for an attachment is its file name, so a voice message arrived as the text
/// „↪ Weitergeleitet von …\nvoice.ogg“.
public enum Weiterleitungsart: Equatable, Sendable {
    case text
    case medien
}

extension Weiterleitung {
    /// Which way this message is forwarded, nil when it cannot be. An attachment needs its server event: a local
    /// echo or a failed send has no content the server holds yet.
    public static func art(fuer message: ChatMessage) -> Weiterleitungsart? {
        switch message.kind {
        case .text, .notice, .emote:
            return message.body.isEmpty ? nil : .text
        case .image, .video, .audio, .file, .sticker:
            guard message.eventID != nil, message.sendState != .failed else { return nil }
            return .medien
        case .location, .other:
            // A place or a poll keeps what the Mac always did: its text (description, „📊 Frage“) goes out.
            return message.body.isEmpty ? nil : .text
        case .undecryptable, .redacted:
            return nil
        }
    }

    /// Whether a forwarded voice message keeps its voice flag (MSC3245) in the target's service. Every bridge checks
    /// a voice message against its voice table and refuses a MIME the table does not list (`DienstSprachregeln`), so
    /// a voice message whose format the target does not take goes out as a plain audio file instead of being refused.
    /// A message longer than the service's limit (`hoechstdauer`) is refused as a voice message too, so it also
    /// goes out as a file. An unknown service is not refused, like a recording (`DienstSprachregeln.versand`).
    public static func alsSprachnachricht(mime: String?, dauer: TimeInterval?, zielDienst: String) -> Bool {
        guard let regel = DienstSprachregeln.fuer(dienstID: zielDienst) else { return true }
        guard regel.erlaubt, let mime, !mime.isEmpty else { return false }
        if let grenze = regel.hoechstdauer, let dauer, dauer > grenze { return false }
        return nimmt(regel.formate, mime: mime)
    }

    /// The lookup order of the bridge's table (mautrix-go `GetMimeSupport`): the MIME exactly as sent, then without
    /// its parameters, then its major type with `/*`. Case and parameters of the table entries are not changed.
    static func nimmt(_ formate: [String], mime: String) -> Bool {
        let ohneParameter = (mime.split(separator: ";").first.map(String.init) ?? mime)
            .trimmingCharacters(in: .whitespaces)
        let haupttyp = ohneParameter.split(separator: "/").first.map { "\($0)/*" }
        return formate.contains(mime) || formate.contains(ohneParameter) || haupttyp.map(formate.contains) == true
    }
}

/// The content of an attachment to forward, taken from the timeline item while the chat holds it. Opaque outside
/// MNMatrix: only `InboxModel.forward(_:toRoomID:)` reads it.
public struct Weiterleitungsinhalt: @unchecked Sendable {
    enum Art {
        /// An `m.room.message` (picture, film, audio, file, gallery): the SDK rebuilds the event from it, the media
        /// source keeps its file keys.
        case nachricht(MessageContent)
        /// An `m.sticker` has no message content in the SDK; its decrypted event content goes out unchanged.
        case sticker(json: String)
    }

    let art: Art

    /// The content to forward for one timeline item, nil for anything that is not an attachment.
    static func aus(_ item: TimelineItem) -> Weiterleitungsinhalt? {
        guard let event = item.asEvent(), case .msgLike(let msg) = event.content else { return nil }
        switch msg.kind {
        case .message(let content):
            switch content.msgType {
            case .image, .video, .audio, .file, .gallery:
                return Weiterleitungsinhalt(art: .nachricht(content))
            default:
                return nil
            }
        case .sticker:
            guard let json = SDKMapping.rohesEvent(item), let inhalt = stickerInhalt(json) else { return nil }
            return Weiterleitungsinhalt(art: .sticker(json: inhalt))
        default:
            return nil
        }
    }

    /// The fields a sticker is made of. Nothing else of the original goes out: no relation (a forward is no reply,
    /// edit or thread message in the target), no mentions, and no bridge field (`fi.mau.double_puppet_*`,
    /// `com.beeper.*`) that could make the bridge take the forward for its own echo.
    static let stickerFelder = ["body", "url", "file", "info"]

    /// The sticker's own content, reduced to `stickerFelder`.
    static func stickerInhalt(_ eventJSON: String) -> String? {
        guard let daten = eventJSON.data(using: .utf8),
              let wurzel = (try? JSONSerialization.jsonObject(with: daten)) as? [String: Any],
              let roh = wurzel["content"] as? [String: Any], roh["url"] != nil || roh["file"] != nil
        else { return nil }
        let inhalt = roh.filter { stickerFelder.contains($0.key) }
        guard let json = try? JSONSerialization.data(withJSONObject: inhalt) else { return nil }
        return String(data: json, encoding: .utf8)
    }

    /// The event content for the target's service: mentions stay behind (the people named are not in the target),
    /// and a voice message loses its voice flag where the service would refuse it as one.
    static func nachricht(_ content: MessageContent, zielDienst: String) -> MessageContent {
        var ziel = content
        ziel.mentions = nil
        if case .audio(var audio) = content.msgType, audio.voice != nil,
           !Weiterleitung.alsSprachnachricht(mime: audio.info?.mimetype,
                                             dauer: audio.info?.duration ?? audio.audio?.duration,
                                             zielDienst: zielDienst) {
            audio.voice = nil
            ziel.msgType = .audio(content: audio)
        }
        return ziel
    }
}
