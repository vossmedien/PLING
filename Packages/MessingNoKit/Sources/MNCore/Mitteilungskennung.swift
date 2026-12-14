import CryptoKit
import Foundation

/// The one name a message's notification carries on a device, the same on the Mac's local path and in the iPhone's
/// notification service extension (docs/MITTEILUNGEN.md, „Doppelte Mitteilungen“). Room and event (a push) or room and
/// server time (the Mac's room list), hashed: no room id, sender or text ever reaches a system identifier or the
/// stored memory.
///
/// The extension compiles this file directly (project.yml), like `BadgeRule`: one rule, no drift.
public enum Mitteilungskennung {
    public static let praefix = "messingno."

    /// One event of one room.
    public static func fuer(raum roomID: String, ereignis eventID: String) -> String {
        hashed("raum\u{1F}\(roomID)\u{1F}ereignis\u{1F}\(eventID)")
    }

    /// A message report from the Mac's room list: room and server time, nothing else. That is exactly what
    /// `InboxModel.shouldNotify` compares to tell a new message from the one before, and the only part of a room's
    /// state that never changes for one message. Everything else arrives later or changes while the message is fresh:
    /// the event id (only a look-up or the open timeline names it, and a reconnect forgets it), the sender's name (the
    /// Matrix id until the profile loads) and the preview line (a voice message's short version, a key that arrives).
    /// A name built from those reported the same message a second time whenever its row came back changed (#34).
    /// Two real messages differ in their server time, also with the same text.
    ///
    /// The name has two halves, `<room>-<time>`: the memory keeps one such name per room, the last reported message
    /// (`MitteilungsMerker.merke`), as `shouldNotify` compares with the row before. A later message that happens to
    /// carry an earlier one's time (clocks of two senders, a bridge that only knows seconds) is then still new.
    ///
    /// Without a server time the event names the message, and without both the sender and the text; a report from the
    /// room list always has the time.
    public static func fuerNachricht(raum roomID: String, ereignis eventID: String?, serverzeit: Date?,
                                     absender: String?, text: String) -> String {
        if let serverzeit {
            let ms = String(Int64((serverzeit.timeIntervalSince1970 * 1000).rounded()))
            return raumTeil(roomID) + hex("raum\u{1F}\(roomID)\u{1F}zeit\u{1F}\(ms)", bytes: 8)
        }
        if let eventID, !eventID.isEmpty { return fuer(raum: roomID, ereignis: eventID) }
        return hashed("raum\u{1F}\(roomID)\u{1F}ersatz\u{1F}-\u{1F}\(absender ?? "-")\u{1F}\(text)")
    }

    /// The first half of a room list name, with its dash: the same for every message of one room.
    static func raumTeil(_ roomID: String) -> String {
        praefix + hex("raum\u{1F}\(roomID)\u{1F}zuletzt", bytes: 8) + "-"
    }

    /// The room half of `kennung` when it is a room list name (`<room>-<time>`), nil for every other name: an event's
    /// and a web tag's are 32 hex digits without a dash.
    public static func raumTeil(von kennung: String) -> String? {
        let laenge = praefix.count + 17 // 16 hex digits and the dash
        guard kennung.hasPrefix(praefix), kennung.count == laenge + 16, kennung.dropFirst(laenge - 1).first == "-"
        else { return nil }
        return String(kennung.prefix(laenge))
    }

    /// A web page's notification with a tag: the web's own rule, the same tag replaces the earlier notice. Without a
    /// tag there is no name (nil) and every notice is shown.
    public static func fuerWeb(konto: String, tag: String?) -> String? {
        guard let tag, !tag.isEmpty else { return nil }
        return hashed("web\u{1F}\(konto)\u{1F}tag\u{1F}\(tag)")
    }

    /// 128 bits of SHA-256 as lower-case hex behind the prefix.
    static func hashed(_ wert: String) -> String { praefix + hex(wert, bytes: 16) }

    static func hex(_ wert: String, bytes: Int) -> String {
        SHA256.hash(data: Data(wert.utf8)).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// The bounded, durable memory of events this device already reported: only `Mitteilungskennung` hashes, the newest
/// `grenze` of them. A repeat (sync restart, reconnect, app start, a second pusher) finds its event and stays silent.
/// Of a room list name (`Mitteilungskennung.fuerNachricht`) it holds one per room, the last reported message.
public struct MitteilungsMerker: Equatable, Sendable {
    /// Far above what a device reports in the two minutes `InboxModel.shouldNotify` looks back, small for the keychain.
    public static let grenze = 200

    /// Oldest first.
    public private(set) var kennungen: [String]

    public init(kennungen: [String] = []) {
        self.kennungen = Array(kennungen.filter { !$0.isEmpty }.suffix(Self.grenze))
    }

    /// `false` when the event was already reported. A room list name replaces the room's earlier one: only the last
    /// reported message of a room can be a repeat, an older one's time may come again with a new message.
    @discardableResult
    public mutating func merke(_ kennung: String) -> Bool {
        guard !kennung.isEmpty, !kennungen.contains(kennung) else { return false }
        if let raum = Mitteilungskennung.raumTeil(von: kennung) { kennungen.removeAll { $0.hasPrefix(raum) } }
        kennungen.append(kennung)
        if kennungen.count > Self.grenze { kennungen.removeFirst(kennungen.count - Self.grenze) }
        return true
    }

    public mutating func vergiss(_ kennung: String) {
        kennungen.removeAll { $0 == kennung }
    }

    public var daten: Data? { try? JSONEncoder().encode(kennungen) }

    /// An unreadable stored value is an empty memory: at worst one event reports again, none is lost.
    public init(daten: Data?) {
        self.init(kennungen: daten.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
    }
}

/// Where the memory lives: the shared keychain (`SharedExtensionSession`) in the app and the extension, memory in tests.
public protocol MitteilungsMerkerAblage: Sendable {
    func merkerDaten() -> Data?
    func sichereMerkerDaten(_ daten: Data)
    /// Optional process-local cache and serial background writer. When non-nil, `MitteilungsMerkerZugriff` checks and
    /// updates the memory in RAM and persists off the calling thread instead of blocking `@MainActor` on keychain I/O.
    var merkerSpeicher: MitteilungsMerkerSpeicher? { get }
}

public extension MitteilungsMerkerAblage {
    var merkerSpeicher: MitteilungsMerkerSpeicher? { nil }
}

/// Process-local in-memory cache and serial background persistence for `MitteilungsMerker`.
/// Loads at most once from `ablage`, serves every subsequent `beanspruche`/`gibFrei` in memory under a short lock,
/// and coalesces background writes on one serial utility queue when `asynchron == true`.
///
/// Sign-out safety: `zuruecksetzen()` bumps the generation, clears the cached memory and drains the serial queue so
/// no in-flight or queued write can ever write back into the keychain after sign-out.
public final class MitteilungsMerkerSpeicher: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.example.pling.mitteilungsmerker", qos: .utility)
    private var geladen = false
    private var ausstehend = false
    private var merker = MitteilungsMerker()
    private var generation: UInt64 = 0
    public let asynchron: Bool

    public init(asynchron: Bool = true) {
        self.asynchron = asynchron
    }

    /// Warms the in-memory cache off the caller's thread so even the first incoming message avoids keychain I/O on
    /// `@MainActor`. Safe to race with `beanspruche` and `zuruecksetzen`.
    public func vorladen(ablage: any MitteilungsMerkerAblage) {
        guard asynchron else { return }
        let ziel = lock.withLock { geladen ? nil : generation }
        guard let ziel else { return }
        queue.async { [self] in
            let daten = ablage.merkerDaten()
            lock.withLock {
                guard !geladen, generation == ziel else { return }
                merker = MitteilungsMerker(daten: daten)
                geladen = true
            }
        }
    }

    public func beanspruche(_ kennung: String, ablage: any MitteilungsMerkerAblage) -> Bool {
        guard !kennung.isEmpty else { return false }
        let auftrag = lock.withLock { () -> (daten: Data, generation: UInt64, einplanen: Bool)? in
            if !geladen {
                merker = MitteilungsMerker(daten: ablage.merkerDaten())
                geladen = true
            }
            guard merker.merke(kennung), let daten = merker.daten else { return nil }
            if !asynchron { return (daten, generation, true) }
            let einplanen = !ausstehend
            ausstehend = true
            return (daten, generation, einplanen)
        }
        guard let auftrag else { return false }
        schreibe(auftrag.daten, generation: auftrag.generation, einplanen: auftrag.einplanen, ablage: ablage)
        return true
    }

    public func gibFrei(_ kennung: String, ablage: any MitteilungsMerkerAblage) {
        guard !kennung.isEmpty else { return }
        let auftrag = lock.withLock { () -> (daten: Data, generation: UInt64, einplanen: Bool)? in
            if !geladen {
                merker = MitteilungsMerker(daten: ablage.merkerDaten())
                geladen = true
            }
            let vorher = merker.kennungen.count
            merker.vergiss(kennung)
            guard merker.kennungen.count != vorher, let daten = merker.daten else { return nil }
            if !asynchron { return (daten, generation, true) }
            let einplanen = !ausstehend
            ausstehend = true
            return (daten, generation, einplanen)
        }
        guard let auftrag else { return }
        schreibe(auftrag.daten, generation: auftrag.generation, einplanen: auftrag.einplanen, ablage: ablage)
    }

    /// Invalidates the in-memory cache, discards all queued writes from before this point and waits until any running
    /// write has finished before returning (so a subsequent keychain delete cannot be raced).
    public func zuruecksetzen() {
        lock.withLock {
            generation &+= 1
            geladen = false
            ausstehend = false
            merker = MitteilungsMerker()
        }
        queue.sync {}
    }

    /// Waits for all queued background writes to finish (for tests and graceful shutdown).
    public func abwarten() {
        queue.sync {}
    }

    private func schreibe(_ daten: Data, generation zielGeneration: UInt64, einplanen: Bool,
                          ablage: any MitteilungsMerkerAblage) {
        if !asynchron {
            ablage.sichereMerkerDaten(daten)
            return
        }
        guard einplanen else { return }
        queue.async { [self] in
            let aktuell: Data? = lock.withLock {
                guard self.generation == zielGeneration else { return nil }
                self.ausstehend = false
                return self.merker.daten
            }
            guard let aktuell else { return }
            ablage.sichereMerkerDaten(aktuell)
        }
    }
}

/// Claiming an event before anything is shown. Read, `merke` and write run under one lock, so two simultaneous
/// reports of one event (two sync loops, two pushes in one extension process) cannot both count as new.
/// Ceiling: the lock is per process. On each device only one process reports messages (Mac: the app; iPhone: the
/// extension, the app posts none), so that suffices; a second reporting process would need a keychain-level claim.
public enum MitteilungsMerkerZugriff {
    private static let lock = NSLock()

    /// `true`: first report on this device, show it. `false`: a repeat, show nothing. An empty name never claims.
    public static func beanspruche(_ kennung: String, ablage: any MitteilungsMerkerAblage) -> Bool {
        if let speicher = ablage.merkerSpeicher {
            return speicher.beanspruche(kennung, ablage: ablage)
        }
        guard !kennung.isEmpty else { return false }
        return lock.withLock {
            var merker = MitteilungsMerker(daten: ablage.merkerDaten())
            guard merker.merke(kennung) else { return false }
            if let daten = merker.daten { ablage.sichereMerkerDaten(daten) }
            return true
        }
    }

    /// A claim whose report showed nothing (failed add, empty push): the next report of the event may show again.
    public static func gibFrei(_ kennung: String, ablage: any MitteilungsMerkerAblage) {
        if let speicher = ablage.merkerSpeicher {
            speicher.gibFrei(kennung, ablage: ablage)
            return
        }
        lock.withLock {
            var merker = MitteilungsMerker(daten: ablage.merkerDaten())
            merker.vergiss(kennung)
            if let daten = merker.daten { ablage.sichereMerkerDaten(daten) }
        }
    }
}

/// The extension's decision for one push that names an event, without UserNotifications so it is testable.
public enum PushMeldung: Equatable, Sendable {
    /// Hand over empty content: the device's pause, or the event was already reported here.
    case leer
    /// Show it; `kennung` is claimed and goes into the notification's user info.
    case zeigen(kennung: String)

    /// The pause comes first and claims nothing, so the same event may still show once the pause ends.
    public static func entscheide(raum roomID: String, ereignis eventID: String, pausiert: Bool,
                                  ablage: any MitteilungsMerkerAblage) -> PushMeldung {
        guard !pausiert else { return .leer }
        let kennung = Mitteilungskennung.fuer(raum: roomID, ereignis: eventID)
        return MitteilungsMerkerZugriff.beanspruche(kennung, ablage: ablage) ? .zeigen(kennung: kennung) : .leer
    }

    /// At hand-over: a claimed push that ends up showing nothing (an edit, a filtered reaction, signed out) releases
    /// its claim.
    public static func abschluss(kennung: String?, zeigt: Bool, ablage: any MitteilungsMerkerAblage) {
        guard !zeigt, let kennung else { return }
        MitteilungsMerkerZugriff.gibFrei(kennung, ablage: ablage)
    }
}
