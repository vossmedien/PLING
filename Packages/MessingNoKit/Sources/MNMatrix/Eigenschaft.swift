import Foundation

/// Whether a message is shown as the user's own (`ChatMessage.angezeigtEigen`): sent by the Matrix account itself, or by a bridge ghost of one of the user's
/// own logins. Without double puppeting (or in history imported before it was set up) a bridge sends the user's own
/// messages under the ghost of the login (`server/meta/README.md`: "without it, own messages stay under a ghost for
/// good"). Such a row stood on the left with the user's own name, opened a group and counted as unread (audit S6).
///
/// The ghost is derived the way bridgev2 forms it (`matrix.Connector.FormatGhostMXID`): the service's
/// `username_template` around `id.EncodeUserLocalpart(networkUserID)`, on the account's homeserver. The network user
/// id of the logged-in account equals its login id in every connector this app bridges (Telegram, WhatsApp phone
/// accounts, Signal, Meta, Instagram, X, LinkedIn); Slack writes the user id in lower case
/// (`slackid.MakeUserID`, `UserLoginIDToUserID`). Checked with mautrix-go v0.32.0 and the connectors' sources,
/// 7.11.2026 (`pling-chatfeed-anker.ergebnis.md`). WhatsApp messages under the account's LID ghost (`lid-…`) are not
/// covered: the login id is the phone number.
public enum Eigenschaft {
    public static func istEigen(sender: String, eigeneKennung: String?, eigeneGhosts: Set<String>) -> Bool {
        sender == eigeneKennung || eigeneGhosts.contains(sender)
    }

    /// The ghost user ids of the user's own bridge logins on the account's homeserver.
    public static func eigeneGhosts(logins: [BridgeLogin], eigeneKennung: String?) -> Set<String> {
        guard let eigeneKennung, let doppelpunkt = eigeneKennung.firstIndex(of: ":") else { return [] }
        let server = eigeneKennung[eigeneKennung.index(after: doppelpunkt)...]
        guard !server.isEmpty else { return [] }
        var ghosts: Set<String> = []
        for login in logins where !login.loginID.isEmpty {
            guard let praefix = login.network.ghostPrefix else { continue }
            let nutzer = login.network == .slack ? login.loginID.lowercased() : login.loginID
            ghosts.insert("@\(praefix)\(kodiere(nutzer)):\(server)")
        }
        return ghosts
    }

    /// `id.EncodeUserLocalpart` of mautrix-go: `a-z 0-9 - . +` stay, `A-Z` and `_` become `_` plus the lower-case
    /// letter (`__` for `_`), every other byte becomes `=` and two lower-case hex digits.
    static func kodiere(_ text: String) -> String {
        var ergebnis = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "+"):
                ergebnis.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: "A")...UInt8(ascii: "Z"):
                ergebnis += "_"
                ergebnis.unicodeScalars.append(Unicode.Scalar(byte + 0x20))
            case UInt8(ascii: "_"):
                ergebnis += "__"
            default:
                ergebnis += "=" + String(format: "%02x", byte)
            }
        }
        return ergebnis
    }
}

extension ChatMessage {
    /// The same row shown as the user's own message: right side, no sender name, not counted as incoming. `isOwn`
    /// stays false, so editing and redaction keep the rules of someone else's event.
    func alsEigene() -> ChatMessage {
        guard !angezeigtEigen else { return self }
        var kopie = self
        kopie.istGhostEigen = true
        return kopie
    }
}

extension InboxModel {
    /// The ghosts of every own bridge login of this account; handed to the open chat (`ConversationModel.eigeneGhosts`).
    var eigeneGhosts: Set<String> {
        Eigenschaft.eigeneGhosts(logins: bridgeLogins.values.flatMap { $0 }, eigeneKennung: userID)
    }
}
