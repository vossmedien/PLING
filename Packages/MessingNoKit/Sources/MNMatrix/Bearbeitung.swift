import Foundation

/// Whether an own message may still be edited, and how long.
///
/// A Matrix edit is an `m.replace`; the bridge forwards it and refuses what the room's `com.beeper.room_features`
/// rule out (`mautrix-go bridgev2/portal.go:1645-1666`: `edit`, `edit_max_age`, `edit_max_count`). The room's own
/// features therefore decide first. Without them the table below applies, read from the bridges' `GetCapabilities`
/// at the running versions (docs/CHAT-AKTIONEN.md, „Nachrichten bearbeiten“). No guess: a service whose bridge source
/// was not read, or whose ability depends on the chat (X without XChat keys), only offers editing when its room says so.
public enum Bearbeitungsregel {
    public struct Regel: Equatable, Sendable {
        public let erlaubt: Bool
        /// Seconds after sending; nil means the bridge sets no limit.
        public let frist: TimeInterval?
        /// The bridge's limit of edits per message. The SDK reports no count, so the bridge's refusal is the check.
        public let hoechstzahl: Int?

        public init(erlaubt: Bool, frist: TimeInterval? = nil, hoechstzahl: Int? = nil) {
            self.erlaubt = erlaubt
            self.frist = erlaubt ? frist : nil
            self.hoechstzahl = erlaubt ? hoechstzahl : nil
        }

        public static let nein = Regel(erlaubt: false)
    }

    public enum Zustand: Equatable, Sendable {
        case erlaubt
        case nichtUnterstuetzt
        case abgelaufen(String)

        public var istErlaubt: Bool { self == .erlaubt }
    }

    public static func regel(netz: Network, features: BridgeRoomFeatures?) -> Regel {
        if let features, let edit = features.edit {
            return Regel(erlaubt: edit, frist: features.editMaxAge, hoechstzahl: features.editMaxCount)
        }
        return standard(netz)
    }

    /// The bridge source defaults for a room without features (sources: docs/CHAT-AKTIONEN.md).
    public static func standard(_ netz: Network) -> Regel {
        switch netz {
        // mautrix-whatsapp `pkg/connector/capabilities.go:59,186-187`
        case .whatsapp: Regel(erlaubt: true, frist: 15 * 60)
        // mautrix-signal `pkg/connector/capabilities.go:173-175`
        case .signal: Regel(erlaubt: true, frist: 24 * 60 * 60, hoechstzahl: 10)
        // mautrix-meta `pkg/connector/capabilities.go:158-160`, Messenger and Instagram share it
        case .messenger, .instagram: Regel(erlaubt: true, frist: 15 * 60, hoechstzahl: 5)
        // mautrix-telegram `pkg/connector/capabilities.go:238`; mautrix-slack `capabilities.go:188-189` (a workspace
        // limit arrives through the room's features)
        case .telegram, .slack: Regel(erlaubt: true)
        case .matrix: Regel(erlaubt: true)
        // X only with XChat keys (mautrix-twitter `capabilities.go:136-143`), Reddit never; Discord, LinkedIn and
        // Nextcloud Talk only when the room's features say so.
        case .x, .reddit, .discord, .linkedin, .nextcloudtalk: .nein
        }
    }

    /// Plain text the user wrote themselves, already on the server. Media captions, polls, stickers, a local echo, a
    /// failed send and a redacted row stay out, and so does an emote (`/me`): the edit is built as `m.text` and would
    /// lose the emote everywhere (review G1 F2).
    public static func istBearbeitbar(_ message: ChatMessage) -> Bool {
        guard message.isOwn, message.eventID != nil, message.sendState == .sent else { return false }
        switch message.kind {
        case .text: return !message.body.isEmpty
        default: return false
        }
    }

    public static func zustand(_ regel: Regel, netz: Network, alter: TimeInterval) -> Zustand {
        guard regel.erlaubt else { return .nichtUnterstuetzt }
        guard let frist = regel.frist, alter > frist else { return .erlaubt }
        return .abgelaufen(text(netz: netz, frist: frist))
    }

    public static func text(netz: Network, frist: TimeInterval) -> String {
        let minuten = Int(frist / 60)
        let dauer: String = if minuten >= 60 * 24, minuten % (60 * 24) == 0 {
            minuten == 60 * 24 ? "24 Stunden" : "\(minuten / (60 * 24)) Tagen"
        } else if minuten >= 60, minuten % 60 == 0 {
            minuten == 60 ? "einer Stunde" : "\(minuten / 60) Stunden"
        } else {
            minuten == 1 ? "einer Minute" : "\(minuten) Minuten"
        }
        return "\(netz.displayName) nimmt Änderungen nur innerhalb von \(dauer) nach dem Senden an."
    }
}
