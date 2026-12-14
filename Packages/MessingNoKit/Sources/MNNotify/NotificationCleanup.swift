import CryptoKit
import Foundation
#if SWIFT_PACKAGE // The notification extension compiles BadgeRule.swift directly.
import MNCore
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Removes delivered notifications that no longer belong to an unread chat, and keeps the badge on the account's
/// unread count. The app and the notification extension share it: the app knows the room that was read, the extension
/// gets only an account-wide count from the server and asks the server which rooms are still unread.
public enum NotificationCleanup {
    /// One delivered notification: its system identifier and the room it belongs to, if it is a chat notification.
    public struct Delivered: Equatable, Sendable {
        public let id: String
        public let roomID: String?

        public init(id: String, roomID: String?) {
            self.id = id
            self.roomID = roomID
        }
    }

    /// The identifiers of the delivered notifications that belong to one of `rooms`. Everything else stays.
    public static func identifiers(for rooms: Set<String>, in delivered: [Delivered]) -> [String] {
        delivered.filter { entry in entry.roomID.map(rooms.contains) == true }.map(\.id)
    }

    /// A push that only carries counts: no event and no room. Tuwunel sends it when a read receipt lowers the unread
    /// count of the account; Sygnal hands it over with `unread_count` and without `room_id`/`event_id`.
    public static func isBadgeOnly(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard userInfo["event_id"] == nil, userInfo["room_id"] == nil else { return false }
        return unreadCount(userInfo) != nil
    }

    /// The account-wide unread count a push carries, from Sygnal (`unread_count`) or directly from the gateway (`counts`).
    public static func unreadCount(_ userInfo: [AnyHashable: Any]) -> Int? {
        if let value = userInfo["unread_count"] as? Int { return value }
        if let value = userInfo["unread_count"] as? NSNumber { return value.intValue }
        if let counts = userInfo["counts"] as? [String: Any] {
            if let value = counts["unread"] as? Int { return value }
            if let value = counts["unread"] as? NSNumber { return value.intValue }
        }
        return nil
    }

    /// The icon number a count-only push may set while the app has no room list yet. It is the app's own last number
    /// (written by the app and the notification extension), never the push's server count: that one ignores mute,
    /// archive, snooze and the active profile and could show a number with no matching chat. Nil keeps the icon as it
    /// is — before the app has ever run on this device there is no own number to show.
    public static func badgeBeforeReady(stored: Int?) -> Int? {
        stored.map { max(0, $0) }
    }

    /// What a count-only push may clear. `counts` are the server's per-room unread counts, nil when they could not be
    /// read: then only the badge follows and nothing is removed on a guess. A room with a count above zero keeps its
    /// notification, so a late count-only push can never delete a message that arrived afterwards.
    public enum BadgeRefresh: Equatable, Sendable {
        /// These rooms are read; the others keep their notifications.
        case rooms(Set<String>)
        /// Only the badge can be updated.
        case badgeOnly
    }

    public static func roomsToClear(counts: [String: Int]?) -> BadgeRefresh {
        guard let counts else { return .badgeOnly }
        return .rooms(Set(counts.filter { $0.value == 0 }.keys))
    }

    /// What the notification extension does when its time runs out. A message must stay visible (generic fallback); a
    /// count-only push must stay invisible. The extension itself cannot be started by `simctl push`; this decision is
    /// tested on its own.
    public enum NotificationExpiry {
        public static let genericTitle = "Neue Nachricht"
        public static let genericBody = "Neue Nachricht"

        public static func showsNothing(isBadgeOnly: Bool) -> Bool { isBadgeOnly }

        /// Title and text a message push hands over when time runs out: what it already has, the generic line
        /// where it has nothing. The extension's expiry calls exactly this (`serviceExtensionTimeWillExpire`).
        public static func ergaenzt(title: String, body: String) -> (title: String, body: String) {
            (title.isEmpty ? genericTitle : title, body.isEmpty ? genericBody : body)
        }
    }

    /// Read on another device, cleared here even with the app swiped away (#48). Only an extension holding
    /// `com.apple.developer.usernotifications.filtering` can keep a push off the screen by handing over empty content;
    /// without it iOS shows the push's original alert instead (Apple: content without alert text delivers the
    /// original). The switch is the resource `MitteilungFilter.plist` (`aktiv`) of the extension, turned on together
    /// with the entitlement once Apple grants it (docs/MITTEILUNGEN.md „Lesestand-Filter“). Off, everything stays as
    /// before; Sygnal sends a visible count-only push only to a pusher whose default payload carries `pusherKennzeichen`.
    public enum Lesestandfilter {
        /// The switch file in the extension's bundle and its one key.
        public static let datei = "MitteilungFilter"
        public static let schluessel = "aktiv"
        /// The key in the pusher's default payload that asks Sygnal for visible count-only pushes
        /// (`server/sygnal/apnspushkin-lesestand.patch`); Sygnal strips it before anything goes to Apple.
        public static let pusherKennzeichen = "org.example.pling.lesestand"

        /// The switch as stored: on only for `aktiv = true`. Missing, unreadable, false or a string is off.
        public static func aktiv(plist: Data?) -> Bool {
            guard let plist,
                  let werte = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
            else { return false }
            return (werte[schluessel] as? Bool) == true
        }

        /// The switch file of a bundle (the extension's own: `Bundle.main`).
        public static func aktiv(bundle: Bundle) -> Bool {
            aktiv(plist: bundle.url(forResource: datei, withExtension: "plist").flatMap { try? Data(contentsOf: $0) })
        }

        /// The extension's switch as seen from the app, which registers the pusher: `Bundle.main.builtInPlugInsURL`.
        /// The extension is the one `.appex` there that carries the switch file; no bundle name is assumed.
        public static func aktiv(plugIns: URL?) -> Bool {
            guard let plugIns,
                  let inhalt = try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)
            else { return false }
            return inhalt.filter { $0.pathExtension == "appex" }.contains { appex in
                aktiv(plist: try? Data(contentsOf: appex.appendingPathComponent("\(datei).plist")))
            }
        }

        /// What an extension hands over when it decided to show nothing.
        public enum Stille: Equatable, Sendable {
            /// Empty content: with the entitlement the push is dropped; without it iOS shows the original alert.
            case leer
            /// The push's original content: what iOS showed for empty content before the entitlement.
            case original
        }

        /// The filter drops only a push that names no message: the count-only push, or one without room and event.
        /// The silence of a message push (pause, repeat, filtered reaction) hands over the original content while the
        /// filter is on, which is exactly what iOS showed for it without the entitlement: a message push stays visible
        /// as before, its true silence is a separate decision.
        public static func stille(nenntNachricht: Bool, filterAktiv: Bool) -> Stille {
            filterAktiv && nenntNachricht ? .original : .leer
        }

        /// The pusher's default payload, with the marker only when the extension's filter is on. Off, the text stays
        /// byte for byte the same, so an unchanged build registers exactly what it registered before.
        public static func pusherPayload(_ basis: String, filterAktiv: Bool) -> String {
            guard filterAktiv, var werte = (try? JSONSerialization.jsonObject(with: Data(basis.utf8))) as? [String: Any]
            else { return basis }
            werte[pusherKennzeichen] = 1
            guard let daten = try? JSONSerialization.data(withJSONObject: werte, options: [.sortedKeys]) else { return basis }
            return String(decoding: daten, as: UTF8.self)
        }
    }

    #if canImport(UserNotifications)
    /// The room a delivered notification belongs to. The decision lives once in `MitteilungsRaum`: a pushed event
    /// carries `room_id`, a local one the room in its target, and both usually also set the thread to the room. A
    /// web-account notification stays without a room, even though its thread is the account.
    public static func roomID(of notification: UNNotification) -> String? {
        let content = notification.request.content
        return MitteilungsRaum.raum(Mitteilungsherkunft(thread: content.threadIdentifier,
                                                        roomID: content.userInfo["room_id"] as? String,
                                                        kind: content.userInfo["kind"] as? String,
                                                        id: content.userInfo["id"] as? String))
    }

    /// Removes the delivered notifications of `rooms` and returns how many were removed. The badge is written by the
    /// host with `BadgeRule`, never here: one place per device decides the number.
    @discardableResult
    public static func clear(rooms: Set<String>) async -> Int {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let entries = delivered.map { Delivered(id: $0.request.identifier, roomID: roomID(of: $0)) }
        let ids = identifiers(for: rooms, in: entries)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        return ids.count
    }

    public static func setBadge(_ value: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(max(0, value))
    }
    #endif

    // MARK: - Buffered Matrix REST & Read-State Refresh

    /// Fast chunk-buffered ephemeral HTTP GET with `maxBytes` protection and redirect refusal.
    /// Shared by `NotificationService/MatrixFetcher` and `LesestandAbruf` so neither loops byte-by-byte and
    /// neither leaks a bearer token across redirects or blows the extension's memory limit.
    public enum MatrixHTTP {
        /// Ephemeral session: pushes fetch message and room-state data, nothing may touch the URL cache on disk.
        public static let standardSession = URLSession(configuration: .ephemeral)

        public static func get(
            url: URL,
            bearerToken: String,
            timeout: TimeInterval,
            maxBytes: Int,
            session: URLSession = standardSession
        ) async -> Data? {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = timeout
            return await get(request: request, maxBytes: maxBytes, session: session)
        }

        public static func get(
            request: URLRequest,
            maxBytes: Int,
            session: URLSession = standardSession
        ) async -> Data? {
            guard maxBytes > 0 else { return nil }
            let box = TaskBox()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    let delegate = BoundedDataDelegate(maxBytes: maxBytes, continuation: continuation)
                    let task = session.dataTask(with: request)
                    task.delegate = delegate
                    task.resume()
                    if !box.set(task, delegate: delegate) {
                        task.cancel()
                    }
                }
            } onCancel: {
                box.cancel()
            }
        }
    }

    /// Lightweight Matrix REST reader for per-room unread states without waking `InboxModel` or opening the
    /// Matrix SDK's SQLite store. Fetches `/sync` (minimal filter) and `/pushrules/` in parallel.
    public struct LesestandAbruf: Sendable {
        public static let maxJSONBytes = 1_000_000
        private static let syncPath: String? = {
            let filter: [String: Any] = [
                "room": [
                    "timeline": ["limit": 0],
                    "state": ["types": ["m.room.name", "m.room.topic"]],
                    "ephemeral": ["not_types": ["*"]],
                    "account_data": ["types": ["m.tag"]],
                ],
                // The app's own settings only for snoozes; no other account data.
                "account_data": ["types": ["org.example.pling.settings"]],
                "presence": ["not_types": ["*"]],
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: filter, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8),
                  let encoded = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
            return "/_matrix/client/v3/sync?timeout=0&filter=\(encoded)"
        }()

        private let base: String
        private let token: String
        private let session: URLSession

        public init(homeserver: String, accessToken: String, session: URLSession = MatrixHTTP.standardSession) {
            base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            token = accessToken
            self.session = session
        }

        /// Fetches fresh per-room unread states and muted push rules in parallel. Returns nil on network/auth failure.
        public func roomStates(now: Date = Date()) async -> [String: BadgeRule.Room]? {
            guard let syncPath = Self.syncPath else { return nil }
            async let syncJSON = object(syncPath, timeout: 6)
            async let rulesJSON = object("/_matrix/client/v3/pushrules/", timeout: 6)
            guard let json = await syncJSON else { return nil }
            let rules = await rulesJSON
            return Self.parseRoomStates(syncJSON: json, pushRulesJSON: rules, now: now)
        }

        /// Pure parser for `/sync` + `/pushrules/` JSON into `BadgeRule.Room` values.
        public static func parseRoomStates(
            syncJSON json: [String: Any],
            pushRulesJSON: [String: Any]?,
            now: Date = Date()
        ) -> [String: BadgeRule.Room] {
            let snoozes = snoozedRoomIDs(json, now: now)
            let muted = pushRulesJSON.map { RoomMuteRules.mutedRoomIDs(pushRules: $0) } ?? []
            let join = (json["rooms"] as? [String: Any])?["join"] as? [String: Any] ?? [:]
            var rooms: [String: BadgeRule.Room] = [:]
            rooms.reserveCapacity(join.count)
            for (roomID, value) in join {
                let room = value as? [String: Any]
                let notifications = room?["unread_notifications"] as? [String: Any]
                let unread = (notifications?["notification_count"] as? NSNumber)?.intValue ?? 0
                let accountData = (room?["account_data"] as? [String: Any])?["events"] as? [[String: Any]] ?? []
                let archived = accountData.contains { event in
                    guard event["type"] as? String == "m.tag",
                          let tags = (event["content"] as? [String: Any])?["tags"] as? [String: Any] else { return false }
                    return tags["m.low_priority"] != nil
                }
                let state = (room?["state"] as? [String: Any])?["events"] as? [[String: Any]] ?? []
                let name = state.first { $0["type"] as? String == "m.room.name" }
                    .flatMap { ($0["content"] as? [String: Any])?["name"] as? String } ?? ""
                let topic = state.first { $0["type"] as? String == "m.room.topic" }
                    .flatMap { ($0["content"] as? [String: Any])?["topic"] as? String }
                rooms[roomID] = BadgeRule.Room(
                    unread: unread,
                    isMuted: muted.contains(roomID),
                    isArchived: archived,
                    isInvite: false,
                    isStatusFeed: StatusFeedRule.isStatusFeed(name: name, topic: topic),
                    isSnoozed: snoozes.contains(roomID)
                )
            }
            return rooms
        }

        private static func snoozedRoomIDs(_ json: [String: Any], now: Date) -> Set<String> {
            let events = (json["account_data"] as? [String: Any])?["events"] as? [[String: Any]] ?? []
            guard let document = events.first(where: { $0["type"] as? String == "org.example.pling.settings" }),
                  let entries = (document["content"] as? [String: Any])?["entries"] as? [String: Any] else { return [] }
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            var rooms = Set<String>()
            for (key, value) in entries where key.hasPrefix("snooze.") {
                guard let until = ((value as? [String: Any])?["v"] as? NSNumber)?.int64Value else { continue }
                if until > nowMs { rooms.insert(String(key.dropFirst("snooze.".count))) }
            }
            return rooms
        }

        private func object(_ path: String, timeout: TimeInterval) async -> [String: Any]? {
            guard let url = URL(string: base + path),
                  let data = await MatrixHTTP.get(url: url, bearerToken: token, timeout: timeout,
                                                  maxBytes: Self.maxJSONBytes, session: session) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }

    /// Evaluated cleanup and badge result from fresh server room states.
    public struct LesestandErgebnis: Equatable, Sendable {
        public let gelesen: BadgeRefresh
        public let badge: Int

        public init(gelesen: BadgeRefresh, badge: Int) {
            self.gelesen = gelesen
            self.badge = badge
        }
    }

    /// Evaluates which rooms to clear (strictly from raw server counts, review R3-M1) and what icon badge to set
    /// (with lowered counts, mutes, ignored rooms and active silences). Shared by the NSE and `PushDelegate`.
    public static func lesestandAuswerten(
        states: [String: BadgeRule.Room]?,
        gesenkt: ([String: Int]) -> [String: Int],
        immerAus: Set<String>,
        stummBis: [String: Date],
        jetzt: Date = Date(),
        fallbackBadge: Int
    ) -> LesestandErgebnis {
        let gelesen = roomsToClear(counts: states?.mapValues(\.unread))
        guard let roh = states else {
            return LesestandErgebnis(gelesen: gelesen, badge: max(0, fallbackBadge))
        }
        let zahlen = gesenkt(roh.mapValues(\.unread))
        let angepasst = roh.filter { raum, _ in
            !immerAus.contains(raum) && (stummBis[raum] ?? .distantPast) <= jetzt
        }.map { raum, room in
            BadgeRule.Room(
                unread: zahlen[raum] ?? room.unread,
                isMuted: room.isMuted,
                isArchived: room.isArchived,
                isInvite: room.isInvite,
                isStatusFeed: room.isStatusFeed,
                isSnoozed: room.isSnoozed
            )
        }
        return LesestandErgebnis(gelesen: gelesen, badge: BadgeRule.count(angepasst))
    }

    // MARK: - NSE / App Lock Decoupling (#80/#86)

    /// Content-free cross-process marker in the shared App Group container so `PushDelegate.abgleichen` briefly
    /// yields while the Notification Service Extension is decrypting an incoming message push, avoiding simultaneous
    /// contention on the Matrix SDK's SQLite cross-process lock. Stores only truncated SHA-256 event hashes and
    /// timestamps — never room IDs, raw event IDs or message content.
    public enum NSELaufMerker {
        public static let appGruppe = "group.org.example.pling"
        static let dateiname = "nse-aktiv.json"
        /// An active marker older than this is treated as stale (crashed/expired NSE).
        public static let aktivGrenze: TimeInterval = 15
        /// Finished markers are kept briefly so a wake arriving just after NSE finishes returns immediately.
        public static let fertigGrenze: TimeInterval = 30
        public static let maxWartezeit: Duration = .milliseconds(1500)
        /// Short head-start window in case the app wakes milliseconds before NSE writes its start marker.
        public static let anlauf: Duration = .milliseconds(250)
        public static let takt: Duration = .milliseconds(50)
        private static let maxEintraege = 16

        public enum Zustand: Equatable, Sendable {
            case fertig
            case aktiv
            case unbekannt
        }

        private struct Stand: Codable {
            var aktiv: [String: Double]
            var fertig: [String: Double]
        }

        public static func gruppenContainer(fileManager: FileManager = .default) -> URL? {
            fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGruppe)
        }

        public static func beginne(ereignis: String, in ordner: URL?, jetzt: Date = Date()) {
            guard let ordner else { return }
            let schluessel = hash(ereignis)
            let t = jetzt.timeIntervalSince1970
            mutiere(in: ordner, jetzt: t) { stand in
                stand.aktiv[schluessel] = t
            }
        }

        public static func beende(ereignis: String, in ordner: URL?, jetzt: Date = Date()) {
            guard let ordner else { return }
            let schluessel = hash(ereignis)
            let t = jetzt.timeIntervalSince1970
            mutiere(in: ordner, jetzt: t) { stand in
                stand.aktiv.removeValue(forKey: schluessel)
                stand.fertig[schluessel] = t
            }
        }

        public static func zustand(ereignis: String, in ordner: URL?, jetzt: Date = Date()) -> Zustand {
            guard let ordner, let stand = lies(in: ordner) else { return .unbekannt }
            let t = jetzt.timeIntervalSince1970
            let schluessel = hash(ereignis)
            if let ende = stand.fertig[schluessel], t - ende <= fertigGrenze {
                return .fertig
            }
            if stand.aktiv.values.contains(where: { t - $0 <= aktivGrenze }) {
                return .aktiv
            }
            return .unbekannt
        }

        /// Waits until the NSE finishes `ereignis` (returns `true`) or until `anlauf` (if NSE never started)
        /// or `maxWartezeit` (if NSE is still running) elapses (returns `false`). Returns immediately without
        /// waiting when `ordner == nil` or when `ereignis` is already marked finished.
        @discardableResult
        public static func warteAufNSE(
            ereignis: String,
            in ordner: URL?,
            maxWartezeit: Duration = maxWartezeit,
            anlauf: Duration = anlauf,
            takt: Duration = takt,
            jetzt: @Sendable () -> Date = { Date() },
            schlafe: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        ) async -> Bool {
            guard let ordner else { return false }
            var vergangen: Duration = .zero
            while !Task.isCancelled {
                switch zustand(ereignis: ereignis, in: ordner, jetzt: jetzt()) {
                case .fertig:
                    return true
                case .aktiv:
                    guard vergangen < maxWartezeit else { return false }
                case .unbekannt:
                    guard vergangen < anlauf else { return false }
                }
                await schlafe(takt)
                vergangen += takt
            }
            return false
        }

        static func hash(_ ereignis: String) -> String {
            SHA256.hash(data: Data(ereignis.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }

        private static func datei(in ordner: URL) -> URL { ordner.appendingPathComponent(dateiname) }

        private static func lies(in ordner: URL) -> Stand? {
            guard let daten = try? Data(contentsOf: datei(in: ordner)) else { return nil }
            return try? JSONDecoder().decode(Stand.self, from: daten)
        }

        private static func mutiere(in ordner: URL, jetzt t: Double, aendere: (inout Stand) -> Void) {
            let sperre = open(ordner.appendingPathComponent(dateiname + ".lock").path, O_CREAT | O_RDWR, 0o600)
            guard sperre >= 0 else { return }
            defer { close(sperre) }
            guard flock(sperre, LOCK_EX) == 0 else { return }
            defer { flock(sperre, LOCK_UN) }
            var stand = lies(in: ordner) ?? Stand(aktiv: [:], fertig: [:])
            stand.aktiv = stand.aktiv.filter { t - $0.value <= aktivGrenze }
            stand.fertig = stand.fertig.filter { t - $0.value <= fertigGrenze }
            aendere(&stand)
            if stand.aktiv.count > maxEintraege {
                stand.aktiv = Dictionary(uniqueKeysWithValues: stand.aktiv.sorted { $0.value > $1.value }.prefix(maxEintraege).map { ($0.key, $0.value) })
            }
            if stand.fertig.count > maxEintraege {
                stand.fertig = Dictionary(uniqueKeysWithValues: stand.fertig.sorted { $0.value > $1.value }.prefix(maxEintraege).map { ($0.key, $0.value) })
            }
            guard let daten = try? JSONEncoder().encode(stand) else { return }
            try? daten.write(to: datei(in: ordner), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var delegate: BoundedDataDelegate?
    private var cancelled = false

    func set(_ task: URLSessionDataTask, delegate: BoundedDataDelegate) -> Bool {
        lock.withLock {
            if cancelled { return false }
            self.task = task
            self.delegate = delegate
            return true
        }
    }

    func cancel() {
        let current: URLSessionDataTask? = lock.withLock {
            cancelled = true
            let t = task
            task = nil
            delegate = nil
            return t
        }
        current?.cancel()
    }
}

/// Chunk-buffered `URLSessionDataDelegate` that enforces HTTP 200, refuses all redirects (protecting bearer tokens)
/// and aborts as soon as `expectedContentLength` or accumulated bytes exceed `maxBytes`.
private final class BoundedDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var continuation: CheckedContinuation<Data?, Never>?
    private var data = Data()
    private var validResponse = false
    private var aborted = false

    init(maxBytes: Int, continuation: CheckedContinuation<Data?, Never>) {
        self.maxBytes = maxBytes
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.withLock { aborted = true }
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let ok = (response as? HTTPURLResponse)?.statusCode == 200
            && response.expectedContentLength <= Int64(maxBytes)
        lock.withLock {
            if ok {
                validResponse = true
                if response.expectedContentLength > 0 {
                    data.reserveCapacity(Int(response.expectedContentLength))
                }
            } else {
                aborted = true
            }
        }
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let exceeded: Bool = lock.withLock {
            guard !aborted else { return true }
            if data.count + chunk.count > maxBytes {
                aborted = true
                data = Data()
                return true
            }
            data.append(chunk)
            return false
        }
        if exceeded { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, result): (CheckedContinuation<Data?, Never>?, Data?) = lock.withLock {
            let c = continuation
            continuation = nil
            let payload: Data? = (error == nil && validResponse && !aborted) ? data : nil
            data = Data()
            return (c, payload)
        }
        cont?.resume(returning: result)
    }
}
