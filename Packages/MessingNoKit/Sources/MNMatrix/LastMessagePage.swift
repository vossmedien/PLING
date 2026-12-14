import Foundation

/// A page of events that can be messages, newest first.
struct LastMessagePage: Equatable, Sendable {
    /// What the server says about one event of the page. Kept beside the ids so a failed timeline read still knows
    /// the event's time and whether it is encrypted: the newest message must never lose its place to an older one.
    struct Event: Equatable, Sendable {
        var id: String
        var isEncrypted = false
        /// Nil when the server did not send `origin_server_ts`. The event is kept: the timeline read can still name
        /// its time, and only the page-only fallback has to give up on it instead of inventing one.
        var date: Date?
        var sender: String?
    }

    var events: [Event]
    var end: String?
    /// Display names of the senders. A focused timeline loads no members, so a new device would show their IDs.
    var names: [String: String] = [:]
    /// Events that were deleted at the server. The page skips them but names them, so a stored transcript can go.
    var redactedEventIDs: [String] = []
    /// The newest reaction of the page when nothing that can be a message comes after it; nil when a message is
    /// newer, when the reaction was taken back (a redaction) or when it names no single emoji.
    var neuesteReaktion: Reaktionsereignis?

    var eventIDs: [String] { events.map(\.id) }

    init(events: [Event], end: String?, names: [String: String] = [:], redactedEventIDs: [String] = [],
         neuesteReaktion: Reaktionsereignis? = nil) {
        self.events = events
        self.end = end
        self.names = names
        self.redactedEventIDs = redactedEventIDs
        self.neuesteReaktion = neuesteReaktion
    }

    /// The SDK list has no event id. A later server event can have an earlier clock (#93).
    /// Only displace a specific older entry proved by this same newest-first page.
    struct Vorgaenger: Hashable, Sendable {
        let date: Date
        let sender: String?
        let preview: String
        let isOwn: Bool

        init(_ message: LastMessage) {
            date = message.date
            sender = message.senderID
            preview = message.preview
            isOwn = message.isOwn
        }
    }

    func vorgaenger(von id: String, gelistet: Vorgaenger) -> String? {
        guard let sender = gelistet.sender, let index = events.firstIndex(where: { $0.id == id }) else { return nil }
        return events.dropFirst(index + 1).first { $0.id != id && $0.date == gelistet.date && $0.sender == sender }?.id
    }

    func hatVorgaenger(von id: String, gelistet: Vorgaenger) -> Bool {
        vorgaenger(von: id, gelistet: gelistet) != nil
    }

    func nachServerfolge(_ message: LastMessage, gelistet: Vorgaenger?, gelesen: LastMessage? = nil) -> LastMessage {
        guard let gelistet, message.date <= gelistet.date, let id = message.eventID,
              hatVorgaenger(von: id, gelistet: gelistet) else { return message }
        // With identical clocks and sender, the listed text might already be this encrypted event.
        // Fall back to the normal merge, which prefers readable text over a missing-key notice.
        if message.keyFailure != nil, message.date == gelistet.date,
           message.senderID == gelistet.sender {
            guard let gelesen, gelesen.keyFailure == nil, Vorgaenger(gelesen) == gelistet,
                  gelesen.eventID == vorgaenger(von: id, gelistet: gelistet) else { return message }
        }
        var result = message
        result.ueberholt = gelistet
        return result
    }
}
