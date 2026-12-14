import Foundation

/// How a service is integrated: natively through a Matrix bridge or as an isolated web view.
public enum Integration: String, Codable, Sendable {
    case bridge
    case web
}

/// A messenger or web service MessingNo knows how to add.
public struct Service: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// SF Symbol used as a neutral glyph (no third-party logos are bundled).
    public let symbol: String
    /// Tile tint as RGB hex, e.g. "25D366".
    public let tintHex: String
    public let integration: Integration
    /// Start page for web accounts. Nil when the user must enter a URL (self-hosted services).
    public let webURL: URL?
    /// Bridge identifier on the homeserver (e.g. "slack"), nil for web-only services.
    public let bridgeID: String?
    /// Host suffixes that belong to this service (links to them stay in the account's view).
    public let hostHints: [String]
    /// User agent this service needs instead of the system's Safari string. Nil for every service today:
    /// none is known to reject Safari (see docs/WERBEBLOCKER.md); an account override still wins.
    public let userAgentOverride: String?

    public init(id: String, name: String, symbol: String, tintHex: String, integration: Integration,
                webURL: URL?, bridgeID: String? = nil, hostHints: [String] = [],
                userAgentOverride: String? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.tintHex = tintHex
        self.integration = integration
        self.webURL = webURL
        self.bridgeID = bridgeID
        self.hostHints = hostHints
        self.userAgentOverride = userAgentOverride
    }
}

public enum ServiceCatalog {
    public static let all: [Service] = [
        .init(id: "whatsapp", name: "WhatsApp", symbol: "phone.bubble.fill", tintHex: "25D366", integration: .bridge,
              webURL: URL(string: "https://web.whatsapp.com/"), bridgeID: "whatsapp", hostHints: ["web.whatsapp.com"]),
        .init(id: "signal", name: "Signal", symbol: "message.fill", tintHex: "3A76F0", integration: .bridge,
              webURL: URL(string: "https://signal.org/"), bridgeID: "signal"),
        .init(id: "telegram", name: "Telegram", symbol: "paperplane.fill", tintHex: "2AABEE", integration: .bridge,
              webURL: URL(string: "https://web.telegram.org/a/"), bridgeID: "telegram", hostHints: ["web.telegram.org"]),
        .init(id: "slack", name: "Slack", symbol: "number", tintHex: "8E4FB8", integration: .bridge,
              webURL: URL(string: "https://app.slack.com/client"), bridgeID: "slack", hostHints: ["slack.com"]),
        .init(id: "messenger", name: "Messenger", symbol: "message.fill", tintHex: "0A7CFF", integration: .bridge,
              webURL: URL(string: "https://www.messenger.com/"), bridgeID: "meta", hostHints: ["messenger.com"]),
        .init(id: "instagram", name: "Instagram", symbol: "camera.fill", tintHex: "E1306C", integration: .bridge,
              webURL: URL(string: "https://www.instagram.com/direct/inbox/"), bridgeID: "meta", hostHints: ["instagram.com"]),
        .init(id: "x", name: "X", symbol: "bird.fill", tintHex: "000000", integration: .bridge,
              webURL: URL(string: "https://x.com/messages"), bridgeID: "twitter", hostHints: ["x.com", "twitter.com"]),
        .init(id: "reddit", name: "Reddit", symbol: "text.bubble.fill", tintHex: "FF4500", integration: .bridge,
              webURL: URL(string: "https://www.reddit.com/chat/"), bridgeID: "reddit", hostHints: ["reddit.com"]),
        .init(id: "discord", name: "Discord", symbol: "gamecontroller.fill", tintHex: "5865F2", integration: .bridge,
              webURL: URL(string: "https://discord.com/app"), bridgeID: "discord", hostHints: ["discord.com"]),
        .init(id: "teams", name: "Teams", symbol: "person.3.fill", tintHex: "5B5FC7", integration: .web,
              webURL: URL(string: "https://teams.cloud.microsoft/"), hostHints: ["teams.cloud.microsoft", "teams.microsoft.com"]),
        .init(id: "webex", name: "Webex", symbol: "video.fill", tintHex: "07C160", integration: .web,
              webURL: URL(string: "https://web.webex.com/"), hostHints: ["webex.com"]),
        .init(id: "linkedin", name: "LinkedIn", symbol: "briefcase.fill", tintHex: "0A66C2", integration: .bridge,
              webURL: URL(string: "https://www.linkedin.com/messaging/"), bridgeID: "linkedin", hostHints: ["linkedin.com"]),
        .init(id: "xing", name: "XING", symbol: "xmark.circle.fill", tintHex: "006567", integration: .web,
              webURL: URL(string: "https://www.xing.com/chats"), hostHints: ["xing.com"]),
        .init(id: "kleinanzeigen", name: "Kleinanzeigen", symbol: "tag.fill", tintHex: "86B817", integration: .web,
              webURL: URL(string: "https://www.kleinanzeigen.de/m-nachrichten.html"), hostHints: ["kleinanzeigen.de"]),
        .init(id: "fiverr", name: "Fiverr", symbol: "leaf.fill", tintHex: "1DBF73", integration: .web,
              webURL: URL(string: "https://www.fiverr.com/inbox"), hostHints: ["fiverr.com"]),
        .init(id: "mattermost", name: "Mattermost", symbol: "bubble.left.and.bubble.right.fill", tintHex: "1E325C",
              integration: .web, webURL: nil),
        // Self-hosted like Mattermost: the person enters the server address, the account opens Talk.
        .init(id: "nextcloud", name: "Nextcloud", symbol: "cloud.fill", tintHex: "0082C9", integration: .bridge, webURL: nil, bridgeID: "nextcloudtalk"),
        .init(id: "chatgpt", name: "ChatGPT", symbol: "sparkles", tintHex: "10A37F", integration: .web,
              webURL: URL(string: "https://chatgpt.com/"), hostHints: ["chatgpt.com"]),
        .init(id: "poe", name: "Poe", symbol: "sparkle", tintHex: "5D5CDE", integration: .web,
              webURL: URL(string: "https://poe.com/"), hostHints: ["poe.com"]),
        .init(id: "custom", name: "Eigene Webseite", symbol: "globe", tintHex: "6B7280", integration: .web, webURL: nil),
    ]

    public static func service(id: String) -> Service? { all.first { $0.id == id } }
}
