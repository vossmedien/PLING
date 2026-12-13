import Foundation

/// Recognises the call and huddle messages that bridges write into a room, so the chat can offer the service's own
/// app. A bridge cannot place or answer a call: it only reports that one started or was missed.
/// Ended, rejected or scheduled calls get no hint: there is nothing left to answer.
public enum Anrufhinweis {
    public static func ist(network: Network, kind: MessageKind, body: String, isOwn: Bool) -> Bool {
        guard !isOwn else { return false }
        switch kind {
        case .text, .notice: break
        default: return false
        }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        switch network {
        case .whatsapp:
            return text.range(of: #"^Incoming( [A-Za-z]+)? call\. Use the WhatsApp app to answer\.$"#,
                              options: .regularExpression) != nil
        case .signal:
            return text == "Incoming call"
        case .telegram:
            return ["Started a call", "Started a video call", "Started a video chat"].contains(text)
                || text.range(of: #"^(Video call|Call) missed( \([^)]*\))?$"#, options: .regularExpression) != nil
        case .slack:
            return text.contains("Join via the Slack app: https://app.slack.com/client/")
        default:
            return false
        }
    }
}
