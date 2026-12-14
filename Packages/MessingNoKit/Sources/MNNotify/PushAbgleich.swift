import Foundation

/// Push and app arrive together (#80). Measured on build 1904: the push is on screen 1.0–2.8 s after a message was sent,
/// but the app only fetched the message once it was opened, because no message push woke it and the app keeps its sync
/// stopped in the background. In front the sync was faster than the push, and the banner still came for the message the
/// open chat had already shown and read. The decisions for both sides live here as plain values, so they are tested
/// without UserNotifications; the iPhone's `PushDelegate` applies them.
public enum PushAbgleich {
    /// The message a push names: room and event, as Sygnal hands them over (`event_id_only`).
    public struct Nachricht: Equatable, Sendable {
        public let raum: String
        public let ereignis: String

        public init(raum: String, ereignis: String) {
            self.raum = raum
            self.ereignis = ereignis
        }
    }

    /// The message of a push; nil for a count-only push and anything that names no room and event.
    public static func nachricht(_ userInfo: [AnyHashable: Any]) -> Nachricht? {
        guard let raum = userInfo["room_id"] as? String, !raum.isEmpty,
              let ereignis = userInfo["event_id"] as? String, !ereignis.isEmpty else { return nil }
        return Nachricht(raum: raum, ereignis: ereignis)
    }

    /// What the room list knows about the pushed room right now.
    public struct Raumstand: Equatable, Sendable {
        /// The event the room list names as the room's newest (`InboxModel.notificationEventID(for:)`), nil if unknown.
        public let neuestesEreignis: String?
        /// The time of the room's newest message.
        public let zeit: Date?
        public let ungelesen: Int

        public init(neuestesEreignis: String?, zeit: Date?, ungelesen: Int) {
            self.neuestesEreignis = neuestesEreignis
            self.zeit = zeit
            self.ungelesen = ungelesen
        }
    }

    /// A push while the app is in front shows, unless the user already sees or has read its message: the chat is open
    /// and live on screen (the sync puts the message there, the app plays its own sound), or the room list names exactly
    /// this event as the room's newest and the room has nothing unread. Anything not proven read shows: a push that is
    /// faster than the sync finds the room still at its older state, its newest event is another one, so it shows.
    public static func imVordergrundZeigen(_ nachricht: Nachricht, offenerChatSichtbar: Bool, raum: Raumstand?) -> Bool {
        if offenerChatSichtbar { return false }
        guard let raum else { return true }
        return !(raum.ungelesen == 0 && raum.neuestesEreignis == nachricht.ereignis)
    }

    /// How long the background wake of one push keeps the sync running at most. iOS grants about 30 s for a
    /// content-available push; the stop and the client's pause have to fit in behind it. A push that comes while the
    /// window of an earlier one is open waits less: the running sync may already have brought its message, and then
    /// the room shows nothing newer than at its start.
    public static func frist(fensterOffen: Bool) -> Duration { fensterOffen ? .seconds(3) : .seconds(12) }
    /// How often the room list is looked at while waiting.
    public static let takt: Duration = .milliseconds(250)
    /// After the room list has the message: a moment for the open timeline of the same sync answer.
    public static let nachlauf: Duration = .milliseconds(500)

    /// The background sync of a push is done once the room list has caught up with it: the room names exactly this
    /// event as its newest, or its newest message is younger than before the wake (the pushed one or one after it).
    /// `vorher` is the room before the sync started; a room the list did not know yet is done as soon as it appears
    /// with a message.
    public static func fertig(_ nachricht: Nachricht, vorher: Raumstand?, jetzt: Raumstand?) -> Bool {
        guard let jetzt else { return false }
        if jetzt.neuestesEreignis == nachricht.ereignis { return true }
        guard let neu = jetzt.zeit else { return false }
        guard let alt = vorher?.zeit else { return true }
        return neu > alt
    }
}

/// One sync window for overlapping pushes (#80): several messages in a row each wake the app, but the sync starts
/// once and stops only after the last of them. A new push waits until a running stop has ended, so a resume never
/// lands in the middle of the client's pause.
@MainActor
public final class PushAbgleichFenster {
    public private(set) var offen = 0
    private var ende: Task<Void, Never>?

    public init() {}

    /// True when this push opens the window: the caller starts the sync.
    public func beginne() async -> Bool {
        while let laufend = ende { await laufend.value; if ende == laufend { ende = nil } }
        offen += 1
        return offen == 1
    }

    /// Ends one push. The last one runs `anhalten` (stop the sync, pause the client); a push that begins meanwhile
    /// waits for it in `beginne`.
    public func beende(_ anhalten: @escaping @MainActor () async -> Void) async {
        offen = max(0, offen - 1)
        guard offen == 0 else { return }
        let laufend = Task { @MainActor in await anhalten() }
        ende = laufend
        await laufend.value
        if ende == laufend { ende = nil }
    }
}
