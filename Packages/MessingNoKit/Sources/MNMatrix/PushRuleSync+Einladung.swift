import Foundation

/// WhatsApp opens a new chat by inviting the user from `@whatsappbot` and joins it at once by double puppeting
/// (`fi.mau.will_auto_accept`, docs/BRIDGE-WEG.md). The server's `.m.rule.invite_for_me` still pushes that invite: a
/// second notification next to the message that opened the chat, and one that says nothing (#67, a story reaction of
/// somebody without a chat so far). This `override` stands before the server's rule and keeps exactly that invite off
/// the phone; the message pushes because the account is already in the room.
///
/// Only WhatsApp: the other bridges have no double puppeting, the account joins only when the app runs, and until
/// then the invite is the only notification a new chat gets (review #67). An invite from a person is untouched.
extension PushRuleSync {
    static let einladungRuleID = "org.example.pling.bridgeinvite"

    /// The WhatsApp bridge's bot on the user's own server (`docs/BRIDGES.md`).
    static func einladungRule(userID: String) -> [String: Any] {
        let server = userID.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? "*"
        let conditions: [[String: Any]] = [
            ["kind": "event_match", "key": "type", "pattern": "m.room.member"],
            ["kind": "event_match", "key": "content.membership", "pattern": "invite"],
            ["kind": "event_match", "key": "state_key", "pattern": userID],
            ["kind": "event_match", "key": "sender", "pattern": "@whatsappbot:\(server)"],
        ]
        return ["conditions": conditions, "actions": [String]()]
    }

    static func einladungRequest(homeserver: String, accessToken: String, userID: String) -> URLRequest? {
        guard let url = URL(string: "\(base(homeserver))/global/override/\(einladungRuleID)") else { return nil }
        var request = authorized(url, method: "PUT", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: einladungRule(userID: userID))
        return request
    }

    /// Writes the rule when it is missing, disabled or older. True when it stands as this build wants it.
    static func runEinladung(homeserver: String, accessToken: String, userID: String, bestand: Bestand,
                             with transport: Transport) async -> Bool {
        guard !bestand.einladung else { return true }
        // A PUT of an existing rule keeps its `enabled`; a disabled one is switched on after the content.
        guard await sende(einladungRequest(homeserver: homeserver, accessToken: accessToken, userID: userID),
                          transport) else { return false }
        guard let url = URL(string: "\(base(homeserver))/global/override/\(einladungRuleID)/enabled") else { return false }
        var request = authorized(url, method: "PUT", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["enabled": true])
        return await sende(request, transport)
    }
}
