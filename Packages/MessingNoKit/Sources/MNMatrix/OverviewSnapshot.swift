import Foundation
import MNSummary

/// A copy of the open timeline that can travel to a background task. The main actor only copies the
/// value; building the overview input and its fingerprint happens off it.
public struct OverviewSnapshot: Sendable {
    public let rows: [TimelineRow]
    public let summary: RoomSummary?
    public let reachedStart: Bool
    /// Newest message above the read marker; nil when the chat had no unread messages when it opened.
    public let readMarker: Date?
    public let now: Date

    public init(rows: [TimelineRow], summary: RoomSummary?, reachedStart: Bool, readMarker: Date?,
                now: Date) {
        self.rows = rows
        self.summary = summary
        self.reachedStart = reachedStart
        self.readMarker = readMarker
        self.now = now
    }
}

/// Everything the overview needs from the timeline, shaped once for both apps. Nonisolated: the
/// callers run it off the main actor.
public enum OverviewSnapshotBuilder {
    /// Order, sender, time, media, unreadable messages, mentions and replies.
    public static func chat(_ snapshot: OverviewSnapshot) -> SummaryChat {
        var messages: [SummaryMessage] = []
        var participants: [String] = []
        var ownNames: [String] = []
        var unreadable = 0
        for row in snapshot.rows {
            guard case .message(let m) = row else { continue }
            if m.kind == .undecryptable { unreadable += 1; continue }
            if m.kind == .redacted { continue }
            guard m.sendState == .sent else { continue }
            if !m.angezeigtEigen, !m.senderName.isEmpty, !participants.contains(m.senderName) {
                participants.append(m.senderName)
            }
            if m.angezeigtEigen, !m.senderName.isEmpty, !ownNames.contains(m.senderName) {
                ownNames.append(m.senderName)
            }
            let kind: SummaryMessageKind
            switch m.kind {
            case .text: kind = .text
            case .notice: kind = .system
            case .emote: kind = .emote
            case .image: kind = .image
            case .video: kind = .video
            case .audio: kind = .audio(seconds: m.voiceNote?.duration)
            case .file(let name): kind = .file(name: name)
            case .location: kind = .location
            case .sticker: kind = .sticker
            case .undecryptable: kind = .undecryptable
            case .redacted: kind = .redacted
            case .other(let value): kind = .other(value)
            }
            messages.append(SummaryMessage(
                id: m.id, timestamp: m.timestamp, sender: m.senderName, isOwn: m.angezeigtEigen, text: m.body,
                kind: kind, replyTo: m.replyPreview,
                reactions: m.reactions.map { "\($0.key) \($0.count)" },
                mentionsOwnUser: m.mentionsOwnUser, replyToOwn: m.replyToOwn))
        }
        return SummaryChat(name: snapshot.summary?.name ?? "Chat",
                           isGroup: snapshot.summary?.isGroup ?? (participants.count > 1),
                           participants: participants, messages: messages, now: snapshot.now,
                           unreadableCount: unreadable, olderMessagesMissing: !snapshot.reachedStart,
                           sinceLastRead: snapshot.readMarker, ownNames: ownNames)
    }

    /// A content fingerprint for the cache: `rows.count` alone misses an edited message or a new
    /// reaction, and the popover must not keep an overview of older content.
    public static func fingerprint(_ snapshot: OverviewSnapshot) -> String {
        snapshot.rows.compactMap { row -> String? in
            guard case .message(let m) = row else { return nil }
            let reactions = m.reactions.map { "\($0.key):\($0.count):\($0.mine)" }.joined(separator: ",")
            return "\(m.id)|\(m.timestamp.timeIntervalSince1970)|\(m.body.hashValue)|\(m.kind)|\(reactions)"
        }.joined(separator: "\n")
    }
}
