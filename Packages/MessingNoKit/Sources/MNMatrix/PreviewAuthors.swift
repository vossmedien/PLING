import Foundation

/// Who a preview may name.
///
/// A bridge bot is no author: it relays a person's message or announces what the bridge did. Naming it produced
/// rows like "WhatsApp bridge bot: Bild" although someone had sent the picture (docs/BRIDGE-WEG.md, "Letzte Nachricht").
public enum PreviewAuthor: Equatable, Sendable {
    /// A person wrote it: the preview names them.
    case person(String)
    /// A bot relayed a person's message: the preview stays, without a name.
    case relayed
    /// Service chatter from a bot: nothing for the preview, the look-up goes further back.
    case service
}

/// The one decision behind every preview sender: room list, look-up and notifications read it.
public enum PreviewAuthors {
    /// `isOwn` wins: the user's own message reads "Du", also when a bot relays it.
    public static func author(userID: String, displayName: String?, kind: MessageKind, isOwn: Bool) -> PreviewAuthor {
        guard !isOwn else { return .person("Du") }
        guard Network.isBridgeBot(userID, displayName: displayName) else {
            return .person(named(displayName, userID: userID))
        }
        // A notice, an unknown event or a deletion says what the bridge did, not what a person wrote.
        return announcement(kind) ? .service : .relayed
    }

    /// A bridge bot's notice is no message for the preview.
    public static func announcement(_ kind: MessageKind) -> Bool {
        switch kind {
        case .notice, .other, .redacted: true
        case .text, .emote, .image, .video, .audio, .file, .location, .sticker, .undecryptable: false
        }
    }

    /// Localpart as fallback, the way the SDK names a user without a profile.
    static func named(_ displayName: String?, userID: String) -> String {
        if let displayName, !displayName.isEmpty { return displayName }
        return userID.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? userID
    }
}
