import Foundation

/// Derives an unread count from a web page title, the only signal most web messengers expose.
public enum UnreadParser {
    /// Returns the count for titles like "(13) Nachrichten | LinkedIn", "[3] Mattermost", "Slack (2 neue)",
    /// "WhatsApp (4)"; `0` for a known title without count; nil when the title says nothing.
    public static func count(fromTitle title: String) -> Int? {
        let patterns = [
            #"^\s*[\(\[](\d{1,3})\+?[\)\]]"#,          // (13) … / [3] …
            #"[\(\[](\d{1,3})\+?(?:\s+\w+)?[\)\]]\s*$"#, // … (4) / … (2 neue)
            #"^\s*(\d{1,3})\s*[•·]"#,                   // 5 • …
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(title.startIndex..., in: title)
            if let match = regex.firstMatch(in: title, range: range),
               let r = Range(match.range(at: 1), in: title), let value = Int(title[r]) {
                return value
            }
        }
        // Slack marks unread activity with a leading "*" or "!" without a number.
        if title.hasPrefix("* ") || title.hasPrefix("! ") { return 1 }
        return title.isEmpty ? nil : 0
    }
}
