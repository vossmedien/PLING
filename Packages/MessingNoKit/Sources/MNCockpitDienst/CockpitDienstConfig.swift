#if os(macOS)
import Foundation

/// What the service remembers besides its secrets. No token, no password, no key: those live in the keychain.
public struct CockpitDienstConfig: Codable, Equatable, Sendable {
    public var homeserver: String
    public var serviceUserID: String
    public var owner: String
    public var roomID: String
    /// True after a finished SAS coupling; switches the key strategy to trusted devices only (§1.3 Nr. 4).
    public var coupled: Bool
    /// The service's fixed thread ID towards the Cockpit (`source_thread_id`), created once.
    public var sourceThreadID: String
    /// When the whole conversation list last went into the room (`CockpitAnnouncementRule`); nil announces at the
    /// next start.
    public var announcedAt: Date?
}
#endif
