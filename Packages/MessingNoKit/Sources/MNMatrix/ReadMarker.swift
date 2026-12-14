import Foundation
import MatrixRustSDK

/// The one decision both read actions use after the SDK receipt and the hand-written fallback have run.
enum ReadReceiptDecision {
    static func accepted(sdk: Bool, fallback: Bool) -> Bool { sdk || fallback }
}

/// The receipt that reading a chat sends, decided by the user on 31.10.2026 (docs/REVIEW-2026-10-31.md).
///
/// A private receipt syncs the read state between the user's devices and nobody sees it. Bridges only forward
/// `m.read` (mautrix-go `bridgev2/portal.go`, `handleMatrixReceipts`), so a private one never reaches the
/// network's own app. Bridged rooms therefore keep the public receipt, whose read state contacts may see.
/// A room of unknown origin counts as private: a read state is easier to repeat than to take back.
///
/// When: only once the newest row of the open chat is visible to someone (`ConversationModel.markRead`), never on
/// opening alone, whatever the count says (review 7b72fb72).
enum ReadReceiptRule {
    /// A followed or broadcast chat has no conversation that could show a read state. Its receipt stays private:
    /// it still syncs to the user's own devices (so "Neu" clears there too) and never reaches the service as seen.
    static func type(for network: Network?, followed: Bool = false) -> ReceiptType {
        if followed { return .readPrivate }
        guard let network, network != .matrix else { return .readPrivate }
        return .read
    }
}

/// Who has read a message. A receipt sits only on the last message a person has read, so everything above it counts too.
enum ReadSpread {
    /// `dienstNutzer` are bridge bots and the user's own puppets: they act for the service, they do not read.
    static func apply(to rows: inout [TimelineRow], dienstNutzer: Set<String> = []) {
        var zeiten: [String: Date?] = [:]
        var gesehen = Set<String>()
        for index in rows.indices.reversed() {
            guard case .message(var message) = rows[index] else { continue }
            for quittung in message.readBy where !dienstNutzer.contains(quittung.userID) {
                // The receipt below is the one this person left; a second one further up is older and loses.
                if gesehen.insert(quittung.userID).inserted { zeiten[quittung.userID] = quittung.timestamp }
            }
            guard message.angezeigtEigen else { continue }
            let erwartet = gesehen.map { Lesequittung(userID: $0, timestamp: zeiten[$0] ?? nil) }
                .sorted { $0.userID < $1.userID }
            if message.readBy != erwartet {
                message.readBy = erwartet
                rows[index] = .message(message)
            }
        }
    }
}

/// Where a chat opens when it has unread messages.
///
/// The SDK puts its marker at `m.fully_read`. This app only sends `m.read`, so that event stays wherever another
/// client left it, often far above messages that are long read, and the chat would open up there. The marker
/// therefore follows the room's unread count instead: no unread message, no marker, and the chat opens at its end.
enum ReadMarker {
    /// Each SDK page requests 50 events. Four pages alone cannot even cover a count of 300.
    /// Keep headroom for own messages and state events, but bound work for bogus server counts.
    static func seitenlimit(ungelesen: Int) -> Int {
        min(20, 4 + max(0, ungelesen) / 50)
    }

    /// How many messages to go back. The SDK counts only what it was shown, a few at most after a gap, so it says whether
    /// anything is unread and the server says how much. Imported history is unread to the server but not to the user.
    ///
    /// A status/broadcast feed has no row count (`RoomUnread` keeps it out of the badge), but the server still knows
    /// how many of its posts were not looked at. That number only decides whether the receipt may wait for the newest
    /// row; the start position ignores it, see `unreadForStart`.
    static func unreadAtOpen(_ room: RoomSummary) -> Int {
        if room.isStatusFeed { return room.unreadOnServer }
        guard room.unread > 0, !room.isImported else { return room.unread }
        return max(room.unread, room.unreadOnServer)
    }

    /// The one rule for where a chat opens.
    ///
    /// A status/broadcast feed is the single room whose count says nothing about a place to return to: the server
    /// counts its whole history as new, the app never badges it, and reading it in passing leaves the count standing.
    /// It opens at its newest post instead of jumping to a stale count far above. Its receipt still follows the
    /// normal visibility measurement (the newest row has to be on screen), so a glance cannot mark the whole feed
    /// read on the service. Every other room uses the count above.
    static func unreadForStart(_ room: RoomSummary?, unreadAtOpen: Int) -> Int {
        guard let room else { return unreadAtOpen }
        if room.isStatusFeed { return 0 }
        // A reaction or other server-only notification after an own message (0 unread messages in the SDK) has no
        // unread incoming message to jump back to; jumping up to an older incoming message scrolled the end out of
        // view and left the chat unread.
        if room.unreadMessages == 0, room.reaktion != nil || room.isOwnLast { return 0 }
        return unreadAtOpen
    }

    /// Id of the first unread message, or nil while the loaded rows cannot prove it.
    ///
    /// A marker separates read from unread, so a read incoming message has to sit above it. Are there only as many
    /// loaded incoming messages as the count, the top of the loaded window is no proof of the first unread: older
    /// unread messages may follow above, and the chat would open at the top of whatever happens to be loaded. Only
    /// the start of the timeline proves it then. `ConversationModel` pages on while this returns nil.
    static func firstUnreadID(in rows: [TimelineRow], unread: Int, reachedStart: Bool = false) -> String? {
        guard unread > 0 else { return nil }
        let incoming = rows.compactMap { row -> String? in
            if case .message(let message) = row, !message.angezeigtEigen { return message.id }
            return nil
        }
        guard incoming.count > unread || (reachedStart && incoming.count >= unread) else { return nil }
        return incoming[incoming.count - unread]
    }

    /// Inserts the marker in front of `anchor`, ahead of a day divider that opens that message.
    static func place(in rows: [TimelineRow], before anchor: String?) -> [TimelineRow] {
        guard let anchor, var index = rows.firstIndex(where: { $0.id == anchor }) else { return rows }
        if index > 0, case .day = rows[index - 1] { index -= 1 }
        var placed = rows
        placed.insert(.readMarker, at: index)
        return placed
    }

    /// When the user last read: the newest message above the marker. The separator says "Neu seit" that moment, so it
    /// keeps one wording while the same messages stay unread and does not move when the app restarts.
    static func lastRead(in rows: [TimelineRow], before index: Int) -> Date? {
        guard index > 0 else { return nil }
        for row in rows[..<index].reversed() {
            if case .message(let message) = row { return message.anzeigezeit }
        }
        return nil
    }
}

/// Wording of the separator under the read marker. German like the rest of the app; the caller passes the day it shows.
public enum NewMessagesSeparator {
    public static func label(since lastRead: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let lastRead else { return "Neue Nachrichten" }
        if calendar.isDate(lastRead, inSameDayAs: now) { return "Neu seit \(clock(lastRead, calendar))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(lastRead, inSameDayAs: yesterday) { return "Neu seit gestern" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.calendar = calendar
        formatter.dateFormat = calendar.component(.year, from: lastRead) == calendar.component(.year, from: now) ? "d. M." : "d. M. yyyy"
        return "Neu seit \(formatter.string(from: lastRead))"
    }

    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.calendar = calendar
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
