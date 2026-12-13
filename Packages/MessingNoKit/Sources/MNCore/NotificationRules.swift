import Foundation

/// The app's status-feed rule, shared with the notification extension so both judge a room by the same words.
public enum StatusFeedRule {
    public static func isStatusFeed(name: String, topic: String?) -> Bool {
        let name = name.lowercased()
        let topic = (topic ?? "").lowercased()
        return topic.contains("whatsapp status updates") || name.contains("whatsapp status broadcast")
    }
}

/// Room mutes are override push rules whose id is the room id. The app's own notification rules carry the
/// `org.example.pling.source.` prefix and are not a mute; a rule that asks for a notification is not one either.
public enum RoomMuteRules {
    public static func mutedRoomIDs(pushRules: [String: Any]) -> Set<String> {
        let global = (pushRules["global"] as? [String: Any]) ?? pushRules
        var muted = Set<String>()
        for rule in global["override"] as? [[String: Any]] ?? [] {
            guard let id = rule["rule_id"] as? String, id.hasPrefix("!"),
                  !id.contains("org.example.pling.source") else { continue }
            let actions = (rule["actions"] as? [Any])?.map {
                String(describing: $0).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            } ?? []
            // Only a real notify action keeps the chat loud; "dont_notify" and an empty action list silence it.
            if actions.contains("notify") { continue }
            muted.insert(id)
        }
        return muted
    }
}
