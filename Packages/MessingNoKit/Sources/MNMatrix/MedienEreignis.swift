import Foundation

/// Builds an `m.room.message` for a file the homeserver already holds, and recognises a bridge's failure notice.
///
/// A message that was uploaded once keeps its mxc URI: sending it again must not upload the same bytes twice. The
/// SDK's attachment senders always upload, so this path goes through `Room.sendRaw` with the already known URI. Only
/// unencrypted rooms use it — an encrypted room encrypts each file for that room, so a foreign URI is useless there.
enum MedienEreignis {
    /// The event content for an existing mxc URI. `info` carries what the receiver needs to show the attachment; a
    /// caption goes into `body` (the file name then lives in `filename`) and a reply keeps its `m.relates_to`.
    static func inhalt(fuer art: AnhangArt, dateiName: String, mxc: String, mimetype: String, groesse: Int64,
                       breite: Int? = nil, hoehe: Int? = nil, dauer: Double? = nil,
                       caption: String? = nil, antwortAuf: String? = nil) -> [String: Any] {
        var info: [String: Any] = ["mimetype": mimetype, "size": groesse]
        if let breite { info["w"] = breite }
        if let hoehe { info["h"] = hoehe }
        if let dauer { info["duration"] = Int(dauer * 1000) }
        let msgtype = switch art {
        case .bild: "m.image"
        case .video: "m.video"
        case .sprache: "m.audio"
        case .datei: "m.file"
        }
        var inhalt: [String: Any] = ["msgtype": msgtype, "body": caption ?? dateiName, "filename": dateiName,
                                     "url": mxc, "info": info]
        if let antwortAuf { inhalt["m.relates_to"] = ["m.in_reply_to": ["event_id": antwortAuf]] }
        return inhalt
    }

    static func json(_ inhalt: [String: Any]) -> String? {
        guard let daten = try? JSONSerialization.data(withJSONObject: inhalt),
              let text = String(data: daten, encoding: .utf8) else { return nil }
        return text
    }

    /// The mxc URI of an attachment from the event JSON, without touching the SDK's media source.
    static func url(in json: String?) -> String? {
        guard let json, let root = objekt(json), let content = root["content"] as? [String: Any] else { return nil }
        return content["url"] as? String
    }

    /// The notice mautrix's bridge bot sends when a message did not reach the network (`message_error_notices`, on in
    /// every bridge config). Source: `bridgev2/messagestatus.go` `ToNoticeEvent` (mautrix v0.32): an `m.notice` whose
    /// body starts "⚠️ Your message was not bridged: …" or "… may not have been bridged: …" and which replies to
    /// the failed event (`m.in_reply_to`, or a thread whose fallback names it). The original event stays unchanged,
    /// so the failure can only be read from this follow-up.
    static func istBridgeFehlerNotice(body: String) -> Bool {
        guard body.hasPrefix("\u{26A0}\u{FE0F} Your message ") else { return false }
        return body.contains("was not bridged") || body.contains("may not have been bridged")
    }

    private static func objekt(_ json: String) -> [String: Any]? {
        guard let daten = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: daten)) as? [String: Any]
    }
}

/// What the raw send answered. `unklar` (timeout, lost connection, 5xx) must never lead to an upload: the server may
/// already hold the event, so the same transaction id is tried again instead. A delivered event brings its id when the
/// answer named one: a direct send creates no local echo, so the id is the only way to recognise it at the chat's end.
public enum RohErgebnis: Sendable, Equatable {
    case gesendet(ereignisID: String?)
    case abgelehnt
    case unklar

    /// The server's event id of a delivered direct send; nil for anything else or when the answer named none.
    public var ereignisID: String? {
        if case .gesendet(let id) = self { return id }
        return nil
    }
}
