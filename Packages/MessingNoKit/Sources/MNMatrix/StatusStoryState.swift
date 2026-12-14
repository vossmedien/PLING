import Foundation

/// The local seen state of status stories. A WhatsApp or Telegram status has no server read state we could
/// read back, so the app remembers the event IDs on this device; this is the rule, not the storage.
public enum StatusStoryState {
    /// A feed keeps at most this many current story ids; the account-data document must stay far below its limit.
    public static let maxSeenPerRoom = 50
    /// Across all feeds, the status family never carries more than this many ids.
    public static let maxSeenTotal = 200

    /// What counts as a story in a status feed (#66): media and a plain text status alike. The row preview, the
    /// unseen count and both feeds use this one rule, so the row never shows an older picture as the newest story.
    /// A notice is the bridge bot speaking, not a contact's status, and stays out, as in the room list.
    public static func istStory(_ kind: MessageKind) -> Bool {
        switch kind {
        case .text, .emote, .image, .video, .audio, .file: true
        default: false
        }
    }

    /// How often a feed whose window still lacks the room's newest event is read again (3 s apart) before the window
    /// is shown as it is; such a window never prunes seen ids.
    public static let maxVeraltet = 3

    /// Only a picture or a film gives the row a still; a newer text story shows the room sign instead.
    public static func hatVorschaubild(_ kind: MessageKind) -> Bool {
        switch kind {
        case .image, .video: true
        default: false
        }
    }

    /// The loaded window already holds the room's newest event (#66). A timeline may first deliver older, locally
    /// stored stories; such a window must not fix the preview for this room time. One second covers the rounding of
    /// the two clocks. `neuesteZeile` is the newest message row of any kind, so a deleted status on top still counts.
    public static func fensterAktuell(neuesteZeile: Date?, raumZeit: Date?) -> Bool {
        guard let raumZeit else { return true }
        guard let neuesteZeile else { return false }
        return neuesteZeile.addingTimeInterval(1) >= raumZeit
    }

    /// How many of the loaded stories are still unseen. Duplicate IDs count once.
    public static func unseen(eventIDs: [String], seen: Set<String>) -> Int {
        Set(eventIDs).subtracting(seen).count
    }

    /// Where a status feed starts, decided only from what the loaded window proves.
    public enum StatusFeedStart: Equatable, Sendable {
        /// No proof yet: the feed keeps loading older stories and stays at its newest.
        case weiterLaden
        /// Proved: the feed opens at this row id (the same id the row carries).
        case ziel(String)
        /// Every loaded story is seen: the feed opens at its newest story.
        case neueste
    }

    /// The start decision for a status feed. `zeilen` are the row ids in timeline order (oldest first); `ereignisse`
    /// are the event ids the local seen state stores (nil falls back to the row id, as when marking seen).
    ///
    /// The target is only fixed with a proved read state: a seen story above it, or the start of the history. Without
    /// proof the top of the loaded window must not pose as the first unseen story — the caller loads older stories or
    /// opens at the newest. A never-opened feed therefore opens at its oldest story only once the start is reached.
    public static func startposition(zeilen: [String], ereignisse: [String?], seen: Set<String>,
                                     reachedStart: Bool) -> StatusFeedStart {
        guard zeilen.count == ereignisse.count, !zeilen.isEmpty else { return .neueste }
        let sichtbar = zeilen.indices.map { index in seen.contains(ereignisse[index] ?? zeilen[index]) }
        guard let erster = sichtbar.firstIndex(of: false) else { return .neueste }
        let bewiesen = reachedStart || sichtbar[..<erster].contains(true)
        return bewiesen ? .ziel(zeilen[erster]) : .weiterLaden
    }

    /// The repeated opening jump runs only inside its short window and stops at the reader's first own scroll.
    public static func darfSpringen(nutzerRollt: Bool, geoeffnet: Date, jetzt: Date = Date(),
                                    fenster: TimeInterval = 3) -> Bool {
        !nutzerRollt && jetzt.timeIntervalSince(geoeffnet) < fenster
    }

    /// "Status · 3 neu", the section head. Zero stays "Status".
    public static func kopf(unseen: Int) -> String {
        unseen > 0 ? "Status · \(unseen) neu" : "Status"
    }

    /// "0:42"; nil when the event names no usable duration.
    public static func dauer(_ sekunden: Double?) -> String? {
        guard let sekunden, sekunden.isFinite, sekunden >= 0 else { return nil }
        let ganz = Int(sekunden.rounded())
        return "\(ganz / 60):\(String(format: "%02d", ganz % 60))"
    }

    /// The seen ids that may travel: only ids of currently known stories, at most 50 per room and 200 in total.
    /// A room without a current story disappears from the document instead of leaving an unbounded list behind.
    public static func begrenzteSeen(bekannte: [String: [String]], seen: Set<String>,
                                    maxPerRoom: Int = maxSeenPerRoom,
                                    maxTotal: Int = maxSeenTotal) -> [String: [String]] {
        var values: [String: [String]] = [:]
        var rest = max(0, maxTotal)
        for roomID in bekannte.keys.sorted() where rest > 0 {
            let ids = (bekannte[roomID] ?? []).suffix(max(0, maxPerRoom)).filter(seen.contains)
            let take = Array(ids.suffix(rest))
            guard !take.isEmpty else { continue }
            values[roomID] = take
            rest -= take.count
        }
        return values
    }

    /// A missing still is tried once per feed version. A video over the size limit must not rebuild a timeline on
    /// every row appearance; a new story version makes it eligible again.
    public static func sollStandbildLaden(needsFrame: Bool, version: Date?, failedVersion: Date?) -> Bool {
        needsFrame && failedVersion != version
    }

    /// Drops local seen ids whose story is no longer known; the local UserDefaults value stays bounded too.
    /// `behalte` keeps ids of rooms whose current timeline could not be read this round: a failed open must not
    /// look like a removed story.
    public static func aktuelleSeen(_ seen: Set<String>, bekannte: [String: [String]],
                                    behalte: Set<String> = []) -> Set<String> {
        let current = Set(bekannte.values.flatMap { $0.suffix(maxSeenPerRoom) }).union(behalte)
        return seen.intersection(current)
    }
}

extension InboxModel {
    /// Time of the newest message row of any kind in the loaded window (a deleted or undecryptable status included).
    nonisolated static func neuesteZeile(_ rows: [TimelineRow]) -> Date? {
        rows.compactMap { row -> Date? in
            guard case .message(let message) = row else { return nil }
            return message.timestamp
        }.max()
    }

    /// The stories of a status feed in timeline order, by the one rule the feeds use too.
    nonisolated static func statusStories(_ rows: [TimelineRow]) -> [ChatMessage] {
        rows.compactMap { row in
            guard case .message(let message) = row, StatusStoryState.istStory(message.kind) else { return nil }
            return message
        }
    }
}
