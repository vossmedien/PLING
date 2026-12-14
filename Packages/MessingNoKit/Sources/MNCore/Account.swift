import Foundation
import Network

/// One login at one service. Web accounts own an isolated website data store identified by `id`.
public struct Account: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var serviceID: String
    public var displayName: String
    /// Overrides the service start page (required for self-hosted services such as Mattermost).
    public var url: URL?
    /// Minutes of inactivity before a web account is put to sleep; nil keeps it awake (needed for notifications).
    public var sleepAfterMinutes: Int?
    /// Optional user agent override for services that reject WebKit's default.
    public var userAgent: String?
    public var notificationsEnabled: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), serviceID: String, displayName: String, url: URL? = nil,
                sleepAfterMinutes: Int? = nil, userAgent: String? = nil, notificationsEnabled: Bool = true,
                createdAt: Date = Date()) {
        self.id = id
        self.serviceID = serviceID
        self.displayName = displayName
        self.url = url
        self.sleepAfterMinutes = sleepAfterMinutes
        self.userAgent = userAgent
        self.notificationsEnabled = notificationsEnabled
        self.createdAt = createdAt
    }

    public var service: Service? { ServiceCatalog.service(id: serviceID) }

    /// The page a web account opens; nil if neither the account nor the service defines one. Nextcloud starts in
    /// Talk, and a custom web account whose address already names a Nextcloud is treated the same way.
    public var startURL: URL? {
        guard let base = url ?? service?.webURL else { return nil }
        if serviceID == "nextcloud" { return NextcloudTalk.talkURL(for: base) ?? base }
        if serviceID == "custom", NextcloudTalk.looksLikeNextcloud(base) {
            return NextcloudTalk.talkURL(for: base) ?? base
        }
        return base
    }
}

public enum AccountValidationError: Error, Equatable, LocalizedError {
    case emptyName
    case missingURL
    case insecureURL

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Bitte gib dem Konto einen Namen."
        case .missingURL: "Für diesen Dienst brauchen wir die Adresse, z. B. https://chat.firma.de."
        case .insecureURL: "Bitte verwende eine https-Adresse. Klartext-HTTP ist nur über 127.0.0.1, ::1 oder localhost im Labor erlaubt."
        }
    }
}

public extension Account {
    /// Loopback hosts may use plain HTTP: the traffic never leaves the machine. Every other host needs
    /// TLS, the same rule the connector enforces server-side.
    static func isLoopbackHost(_ host: String?) -> Bool {
        guard var value = host?.lowercased() else { return false }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if value == "localhost" || value.hasSuffix(".localhost") { return true }
        if let v4 = IPv4Address(value) { return v4.rawValue.first == 127 }
        if let v6 = IPv6Address(value) { return v6 == IPv6Address("::1") }
        return false
    }

    /// Whether a URL may use plain HTTP; only loopback addresses qualify.
    static func allowsCleartext(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && isLoopbackHost(url.host)
    }

    /// Validates user input before an account is stored.
    func validated() throws -> Account {
        var copy = self
        copy.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.displayName.isEmpty else { throw AccountValidationError.emptyName }
        guard let start = copy.startURL else { throw AccountValidationError.missingURL }
        let scheme = start.scheme?.lowercased()
        guard start.host != nil, scheme == "https" || Account.allowsCleartext(start) else {
            throw AccountValidationError.insecureURL
        }
        return copy
    }

    /// Normalises free text such as "chat.firma.de" into an https URL.
    static func normalizedURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let host = url.host, !host.isEmpty,
              host.contains(".") || isLoopbackHost(host) else { return nil }
        return url
    }
}
