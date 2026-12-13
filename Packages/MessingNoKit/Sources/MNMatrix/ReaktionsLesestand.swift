import Foundation
import MatrixRustSDK

/// Read-state rules for rooms whose newest unread server event is not a visible timeline message (above all a reaction
/// on the user's own message).
///
/// `Timeline.markAsRead` in `matrix-rust-sdk` only sends a receipt on the latest visible timeline item (a message).
/// An `m.reaction` event is aggregated onto its target message and sits *after* that message in the server's room
/// stream; sending a receipt on the message (or skipping it because the message is the user's own) leaves Tuwunel's
/// `notification_count` above zero. A private unthreaded receipt (`m.read.private`) on the newest non-message server
/// event clears `notification_count` on the server and across the user's devices without sending a reaction event id
/// to a bridge — and only after proving no unseen message sits behind it.
enum ReaktionsLesestand {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let messageTypes: Set<String> = [
        "m.room.message",
        "m.room.encrypted",
        "m.sticker",
        "m.poll.start",
        "org.matrix.msc3381.poll.start",
    ]
    /// Backward window size for verifying that no unseen message lies between the visible timeline and a trailing
    /// reaction/non-message event.
    static let pruefFenster = 10
    private static let pathSegment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    /// Idempotency key for `ConversationModel.markRead`: includes the newest reaction event id so a reaction arriving
    /// on a warm or open chat (which adds no new message row) still triggers a read confirmation.
    static func quittungsSchluessel(nachricht: String, reaktion: String?) -> String {
        guard let reaktion, !reaktion.isEmpty else { return nachricht }
        return "\(nachricht)|\(reaktion)"
    }

    /// True only when the server actually reports unread notifications that `timeline.markAsRead` alone may leave
    /// unread (a reaction after the newest message, a server notification count with zero unread messages, or an own
    /// newest message). Already-read rooms and ordinary message-only chats return false and make no extra request.
    static func brauchtServerQuittung(summary: RoomSummary?, reaktionEventID: String?,
                                      serverUngelesen: Bool = false) -> Bool {
        let hatServer = serverUngelesen || (summary?.unreadOnServer ?? 0) > 0
        guard hatServer else { return false }
        if let reaktionEventID, !reaktionEventID.isEmpty { return true }
        if summary?.reaktion != nil { return true }
        guard let summary else { return serverUngelesen }
        return summary.unreadMessages == 0 || summary.isOwnLast
    }

    /// Reads a small backward window of raw events from the room's DAG without a type filter so reactions, redactions
    /// and poll responses are visible alongside messages.
    static func neuestesEreignisAnfrage(homeserver: String, roomID: String, accessToken: String,
                                        limit: Int = pruefFenster) -> URLRequest? {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let room = roomID.addingPercentEncoding(withAllowedCharacters: pathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(room)/messages?dir=b&limit=\(max(1, limit))") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Outcome of checking `/messages?dir=b&limit=10` before sending `m.read.private`.
    enum ServerEreignis: Equatable, Sendable {
        case quittieren(String)
        /// An unseen message sits at or behind the newest non-message event (or the window could not prove otherwise).
        case ungeseheneNachricht
        case fehler
    }

    /// Walks the backward `/messages` chunk from newest to oldest and returns `.quittieren(headID)` only when no
    /// unseen message sits between `bekannteNachrichten` and the head event (or when `alleErlaubt` is set by an
    /// explicit list "Als gelesen markieren" action).
    ///
    /// A Matrix receipt at stream position N marks every event <= N read, so a trailing reaction at N must NOT be
    /// confirmed if an unseen foreign message sits at N-1.
    static func quittierbaresEreignis(aus data: Data, bekannteNachrichten: Set<String>,
                                      alleErlaubt: Bool = false, limit: Int = pruefFenster) -> ServerEreignis {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chunk = json["chunk"] as? [[String: Any]],
              let kopf = chunk.first,
              let kopfID = kopf["event_id"] as? String, !kopfID.isEmpty else { return .fehler }
        if alleErlaubt { return .quittieren(kopfID) }
        for ereignis in chunk {
            guard let eventID = ereignis["event_id"] as? String, !eventID.isEmpty else { continue }
            if istNachrichtenEreignis(ereignis) {
                return bekannteNachrichten.contains(eventID) ? .quittieren(kopfID) : .ungeseheneNachricht
            }
        }
        // Only non-message events in the chunk: safe only if the chunk reached the start of the room (`< limit`).
        return chunk.count < limit ? .quittieren(kopfID) : .ungeseheneNachricht
    }

    private static func istNachrichtenEreignis(_ ereignis: [String: Any]) -> Bool {
        let type = ereignis["type"] as? String ?? ""
        let content = ereignis["content"] as? [String: Any]
        let relType = (content?["m.relates_to"] as? [String: Any])?["rel_type"] as? String
        return messageTypes.contains(type) && relType != "m.annotation" && relType != "m.replace"
    }

    static func fetchNeuestesEreignis(homeserver: String, roomID: String, accessToken: String,
                                      bekannteNachrichten: Set<String>, alleErlaubt: Bool = false,
                                      with transport: Transport) async -> ServerEreignis {
        guard let request = neuestesEreignisAnfrage(homeserver: homeserver, roomID: roomID,
                                                    accessToken: accessToken),
              let (data, response) = try? await transport(request),
              let status = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(status) else { return .fehler }
        return quittierbaresEreignis(aus: data, bekannteNachrichten: bekannteNachrichten, alleErlaubt: alleErlaubt)
    }
}

extension InboxModel {
    /// Returns the newest reaction that is still ahead of `room.timestamp`, preferring whichever of `room.reaktion`
    /// and the live `letzteReaktionen` cache is newer. A reaction superseded by a newer message returns nil.
    func aktuelleReaktion(fuer room: RoomSummary) -> (eventID: String, date: Date)? {
        let nachrichtZeit = room.timestamp ?? .distantPast
        let ausListe: (eventID: String, date: Date)? = room.reaktion.flatMap { r in
            guard let id = r.eventID, !id.isEmpty, r.date >= nachrichtZeit else { return nil }
            return (eventID: id, date: r.date)
        }
        let ausLive: (eventID: String, date: Date)? = letzteReaktionen[room.id].flatMap { live in
            live.date >= nachrichtZeit ? live : nil
        }
        switch (ausListe, ausLive) {
        case let (a?, b?): return b.date >= a.date ? b : a
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    /// Sends `m.read.private` on the newest server event verified by `ReaktionsLesestand` so Tuwunel drops
    /// `notification_count` to zero across all devices. Never confirms an unseen message (unless `alleErlaubt`) and
    /// never falls back to a cached older reaction id that could move a receipt backwards.
    func quittiereServerStandNach(roomID: String, bekannteNachrichten: Set<String>,
                                  alleErlaubt: Bool = false) async {
        guard let stored = session else { return }
        let transport = quittungsServerTransport ?? { try await Self.http.data(for: $0) }
        guard case .quittieren(let ziel) = await ReaktionsLesestand.fetchNeuestesEreignis(
            homeserver: stored.homeserverURL, roomID: roomID, accessToken: stored.accessToken,
            bekannteNachrichten: bekannteNachrichten, alleErlaubt: alleErlaubt, with: transport) else { return }
        if let room = sdkRoom(roomID),
           (try? await room.sendSingleReceipt(receiptType: .readPrivate, thread: .unthreaded, eventId: ziel)) != nil {
            return
        }
        _ = await sendReceiptFallbackStatus(roomID: roomID, eventID: ziel, type: .readPrivate)
    }
}
