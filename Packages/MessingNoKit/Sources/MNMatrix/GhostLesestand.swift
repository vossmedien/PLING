import Foundation

/// Unread after a message of the user's own bridge ghost (review K2). The SDK's `numUnreadMessages` and the server's
/// `notification_count` reset only on a message of the Matrix account itself; a ghost of the user's own login
/// (`Eigenschaft`) is someone else to them. A chat the user last wrote in on the phone or in the service therefore
/// stayed unread: badge, "Neu", Dock and menu bar.
///
/// The rule, one place for every count: a message after the read position that the user wrote (own account or own
/// ghost) reads everything before it, as an own message does at the server. What is unread are the foreign messages
/// after the newest own one. Mac and iPhone decide it from the same server facts, so they show the same number; once
/// the ghost is the newest message, a private receipt on it (`m.read.private`, `InboxModel.markiereStillGelesen`'s
/// path) brings the server count, the push badge and every other device to the same zero.
enum GhostLesestand {
    /// What the server's newest messages say. `fremde`: foreign messages before the newest own one, at most the
    /// reported count. `ghostEreignis`: the newest message itself, when it is an own ghost's (the receipt goes there).
    struct Auswertung: Equatable, Sendable {
        var fremde: Int
        var ghostEreignis: String?
    }

    /// A checked room: valid while the server reports the same count for the same newest message.
    struct Stand: Equatable, Sendable {
        var gemeldet: Int
        var zeit: Date?
        var fremde: Int
    }

    /// `events` newest first (`/messages?dir=b`). Counting stops at the newest own message or at `gemeldet` foreign
    /// ones, whatever comes first: what lies further back is before the read position. Only an own message found
    /// lowers the count; without one it stays as reported, and it is never raised. An empty page proves nothing (nil).
    static func auswerten(_ events: [LastMessagePage.Event], gemeldet: Int, eigeneKennung: String,
                          eigeneGhosts: Set<String>) -> Auswertung? {
        guard !events.isEmpty else { return nil }
        var fremde = 0
        for event in events {
            guard fremde < gemeldet else { break }
            if let sender = event.sender, Eigenschaft.istEigen(sender: sender, eigeneKennung: eigeneKennung,
                                                              eigeneGhosts: eigeneGhosts) {
                let ghost = fremde == 0 && sender != eigeneKennung ? event.id : nil
                return Auswertung(fremde: fremde, ghostEreignis: ghost)
            }
            fremde += 1
        }
        // No own message in reach: the page proves no read position, the reported count stands.
        return Auswertung(fremde: gemeldet, ghostEreignis: nil)
    }

    /// Whether the room must be asked at the server (`InboxModel.pruefeGhostLesestand`).
    enum Pruefung: Equatable, Sendable {
        case keine
        case noetig(gemeldet: Int)
        /// The count rose by exactly the one newer foreign message the sync names: the known answer carries on, no
        /// look-up (review M2). The caller keeps the new `Stand`.
        case fortgeschrieben(Stand)
        /// The row shows nothing unread any more (read here, elsewhere or by the receipt): a kept answer is out of date
        /// and must not be carried on later (review R2-M1).
        case verworfen
    }

    /// Applies the rule to a row built from the SDK's raw counts, before `InboxModel.applyUnreadMode` derives `unread`
    /// from them. Every source `hasUnread` and `badgeUnread` read is lowered together, as `RoomUnread.applyWatermark`
    /// does, so no badge, filter or Dock count keeps the ghost. An explicit "mark unread" stays.
    ///
    /// Newest message an own ghost: read at once, without waiting for the server. Otherwise a known `stand` for the same
    /// count and message gives the number. A single unread message that is the newest and foreign needs no look: no
    /// own message can lie behind it. Ceiling: from two on, the number shows the raw count until the look-up answered.
    static func anwenden(to room: inout RoomSummary, eigeneGhosts: Set<String>, stand: Stand?) -> Pruefung {
        let gemeldet = max(room.unreadMessages, room.unreadOnServer)
        guard !eigeneGhosts.isEmpty, !room.isInvite, !room.isStatusFeed else { return .keine }
        guard gemeldet > 0 else { return stand == nil ? .keine : .verworfen }
        if let sender = room.lastSenderID, eigeneGhosts.contains(sender) {
            room.isOwnLast = true
            senke(&room, auf: 0)
            return stand?.gemeldet == gemeldet && stand?.zeit == room.timestamp ? .keine : .noetig(gemeldet: gemeldet)
        }
        if let stand, stand.gemeldet == gemeldet, stand.zeit == room.timestamp {
            senke(&room, auf: stand.fremde)
            return .keine
        }
        // The sync's own slice of the timeline is the newest message: one newer foreign message and a count one higher
        // leave no gap, so the answer for the step before still holds plus this one. A rise by more is a gap the
        // newest message cannot fill; only then the server is asked again. A room without an own ghost in reach thus
        // asks once, not on every message of an active group. Only an answer without an own message in reach carries
        // on: its number is the raw count, so a read in between that the app did not see cannot make it too low
        // (review R2-M1). An answer that lowered the count asks again.
        if let stand, stand.fremde == stand.gemeldet, gemeldet == stand.gemeldet + 1, let zeit = room.timestamp, let vorher = stand.zeit, zeit > vorher {
            let weiter = Stand(gemeldet: gemeldet, zeit: zeit, fremde: stand.fremde + 1)
            senke(&room, auf: weiter.fremde)
            return .fortgeschrieben(weiter)
        }
        return gemeldet >= 2 ? .noetig(gemeldet: gemeldet) : .keine
    }

    /// Lowers every count together and notes the server's count from before (`ghostServerZahl`): the notification
    /// extension reads only the server's per-room counts and takes the app's lowered one from the badge state
    /// (`MitteilungsPush.gesenkt`, review M1).
    private static func senke(_ room: inout RoomSummary, auf fremde: Int) {
        let server = room.unreadOnServer
        room.unreadMessages = min(room.unreadMessages, fremde)
        room.unreadOnServer = min(room.unreadOnServer, fremde)
        room.unread = min(room.unread, fremde)
        if fremde == 0 { room.mentions = 0 }
        if room.unreadOnServer < server { room.ghostServerZahl = server }
    }
}
