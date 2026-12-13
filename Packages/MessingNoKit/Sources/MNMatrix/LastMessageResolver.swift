import Foundation
import MatrixRustSDK
import os

/// A real message, whoever found it: the room list or `LastMessageResolver`.
nonisolated struct LastMessage: Hashable, Sendable {
    var date: Date
    var preview: String
    /// Nil for a message a bridge bot relayed: the preview keeps the text, no name.
    var sender: String?
    var isOwn: Bool
    /// Set when this message is the newest one and cannot be decrypted here.
    var keyFailure: KeyFailure?
    /// The newest message is a voice message: the inbox row may show a local short version instead of the placeholder.
    var isVoice = false
    /// Its length when the event carries one, for the fallback line and the short version's cache.
    var voiceSeconds: TimeInterval?
    /// The event this text was read from. Only a look-up can name it; the room list joins text and event only here,
    /// which is why the notification cache may be written only from this path (or from the open timeline).
    var eventID: String?
    /// The sender's Matrix id; nil for the local echo of an own message. A bridge ghost of the user's own login is
    /// only recognisable by it (`GhostLesestand`).
    var senderID: String?
    /// A reaction that came after this message and is the newest thing in the room. Only a look-up can name it: the
    /// room list knows messages only.
    var reaktion: LetzteReaktion?
    var ueberholt: LastMessagePage.Vorgaenger?
}

/// What the room list says is the newest thing in a room.
nonisolated enum LatestFact: Equatable, Sendable {
    case none
    /// A membership or other state event: it says nothing about the conversation.
    case nonMessage(Date)
    /// The time of the sync: an invite carries no event time.
    case invite(Date)
    case message(LastMessage)

    init(_ value: LatestEventValue) {
        switch value {
        case .none:
            self = .none
        case .remote(let ts, let senderID, let isOwn, let profile, let content):
            let at = SDKMapping.date(ts)
            guard let kind = SDKMapping.messageKind(content), let preview = SDKMapping.preview(content, receivedAt: at) else {
                self = .nonMessage(at)
                return
            }
            let author = PreviewAuthors.author(userID: senderID, displayName: SDKMapping.name(profile, fallback: senderID),
                                               kind: kind, isOwn: isOwn)
            if case .service = author { // a bridge bot's notice is no message for the preview
                self = .nonMessage(at)
                return
            }
            let sender: String? = if case .person(let name) = author { name } else { nil }
            let failure = SDKMapping.keyFailure(of: content)
            // The room derives the key notice from `keyFailure` at read time; `preview` keeps no copy that could freeze.
            self = .message(LastMessage(date: at, preview: failure == nil ? preview : "", sender: sender, isOwn: isOwn,
                                        keyFailure: failure, isVoice: SDKMapping.isVoice(kind),
                                        voiceSeconds: SDKMapping.voiceSeconds(of: content), senderID: senderID))
        case .local(let ts, _, _, let content, _):
            let at = SDKMapping.date(ts)
            let failure = SDKMapping.keyFailure(of: content)
            self = .message(LastMessage(date: at, preview: failure == nil ? SDKMapping.preview(content, receivedAt: at) ?? "" : "",
                                        sender: "Du", isOwn: true, keyFailure: failure,
                                        isVoice: SDKMapping.isVoice(SDKMapping.messageKind(content)),
                                        voiceSeconds: SDKMapping.voiceSeconds(of: content)))
        case .remoteInvite(let ts, _, _):
            self = .invite(SDKMapping.date(ts))
        }
    }

    /// The room list ends at the first event it can show, an own join for example, and looks no further back.
    /// A message without key counts too: only the look-up reports the UTD and asks for the key again.
    var needsLookUp: Bool {
        switch self {
        case .message(let message): message.keyFailure != nil
        case .none, .nonMessage, .invite: true
        }
    }

    /// What a look-up found counts only where the room list names nothing or something older. A decrypted message at
    /// the same time beats the placeholder it replaces, so the preview really leaves the key notice.
    func completed(by found: LastMessage?) -> LatestFact {
        guard let found else { return self }
        if case .message(var listed) = self {
            if let alt = found.ueberholt, alt == LastMessagePage.Vorgaenger(listed) {
                return .message(found)
            }
            if listed.date > found.date {
                // A message the room list names after the look-up is newer, unless a reaction came after it.
                if let reaktion = found.reaktion, reaktion.date > listed.date {
                    listed.reaktion = reaktion
                    return .message(listed)
                }
                return self
            }
            if listed.date == found.date, listed.keyFailure == nil || found.keyFailure != nil {
                // The same message: the room list keeps its text, the reaction after it comes from the look-up.
                listed.reaktion = found.reaktion
                return .message(listed)
            }
        }
        return .message(found)
    }

    /// True when a look-up found an incoming message newer than anything the room list names: late status events pushed
    /// it out of the window, so the SDK never saw it and its count cannot know it either. Older history found behind a
    /// join does not count, and without a listed event nothing tells new from old.
    func isDisplaced(by latest: LatestFact) -> Bool {
        guard case .message(let newest) = latest, !newest.isOwn else { return false }
        switch self {
        case .message(let listed): return newest.date > listed.date
        case .nonMessage(let date): return newest.date > date
        case .none, .invite: return false
        }
    }
}

/// Tells whether a room got a new event since its last look. The room list hides what it cannot show, a message without
/// key for example, or one that late status events pushed out of its window. The unread count has to tell then.
nonisolated struct LastMessageMarker: Hashable, Sendable {
    var latest: Date?
    /// The message the room list names. When it moves, the room list has seen what the count says.
    var message: Date?
    var unread: Int
    /// A first look is worth it: the room list names no message, or the server knows more than the SDK saw.
    var wanted: Bool
    /// The readable message the room list names: a look that finds nothing newer at the server stops after one page.
    var gelistet: LastMessagePage.Vorgaenger?
    /// Only the start check wants this look: it waits behind every look the row needs.
    var nurAbgleich = false

    /// `startabgleich` makes the first look of a session due for every room: the room list's stored last message may be
    /// older than the server's (report 16.11.2026), and one page per room tells (`LastMessageLookUp.run`).
    init(_ latest: LatestFact, unread: Int, behind: Bool = false, startabgleich: Bool = false) {
        switch latest {
        case .nonMessage(let date): self.latest = date
        case .message(let message): self.message = message.date
        case .none, .invite: break
        }
        self.unread = unread
        wanted = latest.needsLookUp || behind || startabgleich
        nurAbgleich = startabgleich && !latest.needsLookUp && !behind
        if !latest.needsLookUp, case .message(let message) = latest { gelistet = .init(message) }
    }
}

enum LastMessageOutcome: Equatable, Sendable {
    case found(LastMessage)
    case nothing
    /// Offline or a server error: says nothing about the room.
    case failed
}

/// Which rooms get a look-up. One run per room and session, again only for a new event: otherwise the rooms without a
/// message would be asked about over and over. It sees every joined room, so a count that fell is known when it rises
/// again. A failed run says nothing and may repeat a few times, and once more when the sync is back.
struct LastMessageRuns {
    static let attempts = 3

    private var looked: [String: LastMessageMarker] = [:]
    private var failures: [String: Int] = [:]

    mutating func isDue(_ id: String, _ marker: LastMessageMarker, gefunden: Date? = nil) -> Bool {
        guard let last = looked[id] else {
            looked[id] = marker
            return marker.wanted || failures[id] != nil
        }
        looked[id] = marker // a count that fell is no event, and the next rise starts from there

        if marker.latest != last.latest { return true }
        if marker.message == last.message { return marker.gelistet != last.gelistet || marker.unread > last.unread }
        guard let neu = marker.message else { return false }
        return neu < max(last.message ?? .distantPast, gefunden ?? .distantPast)
    }

    /// True once the room had its first look this session.
    func kennt(_ id: String) -> Bool { looked[id] != nil }

    mutating func finished(_ id: String, failed: Bool) {
        guard failed else {
            failures[id] = nil
            return
        }
        let count = failures[id, default: 0] + 1
        failures[id] = count
        if count < Self.attempts { looked[id] = nil }
    }

    /// True when rooms wait for a new try.
    mutating func retryFailed() -> Bool {
        for id in failures.keys {
            looked[id] = nil
            failures[id] = 0
        }
        return !failures.isEmpty
    }
}

/// At most `limit` rooms at a time. Reading sends nothing, and the result stays in memory.
@MainActor final class LastMessageResolver<Source: Sendable> {
    struct Candidate {
        var id: String
        var marker: LastMessageMarker
        var source: Source
    }

    nonisolated static var limit: Int { 3 }
    private nonisolated static var reportSpacing: Duration { .milliseconds(500) }
    /// A message without key is asked about again this often, at most `tries` times. Overridable for the test.
    nonisolated static var decryptionSpacing: Duration { .seconds(8) }
    nonisolated static var decryptionTries: Int { 4 }

    /// Called now and then during a pass and at its end: the rooms read the results from `found`.
    var onChange: (() -> Void)?
    private(set) var found: [String: LastMessage] = [:]

    private let lookUp: @Sendable (Source) async -> LastMessageOutcome
    private let log = Logger(subsystem: "org.example.pling.source", category: "bridge")
    private let decryptSpacing: Duration
    private let decryptTries: Int
    private var runs = LastMessageRuns()
    private var sendeabgleich = SendevorschauAbgleich()

    func bestaetigt(_ id: String, event: String?, txn: String?) -> Bool {
        sendeabgleich.neu(id, event: event, txn: txn)
    }
    private var waiting = Reihe()
    /// First looks only the start check wants (report 16.11.2026): with hundreds of rooms they must not hold up a look a
    /// row needs, a reaction or a key that arrived.
    private var abgleich = Reihe()
    private var running: [String: Task<Void, Never>] = [:]
    /// The room behind a result, so a message without key can be asked about again without a new event.
    private var sources: [String: Candidate] = [:]
    private var decryptionTries: [String: Int] = [:]
    private var decryptionRetry: Task<Void, Never>?
    /// Rooms that asked for another look while one was running.
    private var again: Set<String> = []
    /// Rooms that asked for another look before they had a source.
    private var nachgefragt: Set<String> = []
    private var session = 0
    private var pass = Pass()
    private var report: Task<Void, Never>?
    /// `found` changed since the last report. A pass of start checks that find nothing newer reports only at its end:
    /// every report re-sorts and publishes the whole list on the main thread (start of build 1789, 16.11.2026).
    private var ungemeldet = false

    /// For the measurement: numbers only.
    private struct Pass {
        var started: ContinuousClock.Instant?
        var found = 0
        var nothing = 0
        var failed = 0
        var peak = 0
    }

    init(lookUp: @escaping @Sendable (Source) async -> LastMessageOutcome,
         spacing: Duration = LastMessageResolver.decryptionSpacing, tries: Int = LastMessageResolver.decryptionTries) {
        self.lookUp = lookUp
        self.decryptSpacing = spacing
        self.decryptTries = tries
    }

    /// Takes the rooms that need a look-up. A room already being looked at is passed over, and asked about again by
    /// the update that follows its result.
    func look(at candidates: [Candidate]) {
        for candidate in candidates {
            sources[candidate.id] = candidate
            if nachgefragt.remove(candidate.id) != nil {
                _ = runs.isDue(candidate.id, candidate.marker) // the run counts for this marker
                abgleich.entferne(candidate.id)
                if running[candidate.id] != nil {
                    again.insert(candidate.id)
                } else if !waiting.enthaelt(candidate.id) {
                    waiting.append(candidate)
                }
                continue
            }
            // A room waiting for its start check whose row now needs a look moves up, with the newer candidate.
            if !candidate.marker.nurAbgleich, abgleich.entferne(candidate.id) != nil {
                _ = runs.isDue(candidate.id, candidate.marker) // the run counts for this marker
                waiting.append(candidate)
                continue
            }
            guard running[candidate.id] == nil, !wartet(candidate.id) else { continue }
            let erster = !runs.kennt(candidate.id)
            guard runs.isDue(candidate.id, candidate.marker, gefunden: found[candidate.id]?.date) else { continue }
            if erster && candidate.marker.nurAbgleich { abgleich.append(candidate) } else { waiting.append(candidate) }
        }
        startNext()
    }

    /// A reaction, or the removal of one, moves neither the room list's message nor a count the marker could see: the
    /// room gets another look without a new marker. Several in a row during one look are one more look.
    func lookAgain(_ id: String) {
        if let wartend = abgleich.entferne(id) {
            waiting.append(wartend)
            startNext()
            return
        }
        guard let source = sources[id] else {
            // Before the room's first published row (start, reconnect) there is no source yet: the look runs once
            // the row arrives instead of being lost.
            nachgefragt.insert(id)
            return
        }
        guard !waiting.enthaelt(id) else { return }
        guard running[id] == nil else {
            again.insert(id)
            return
        }
        waiting.append(source)
        startNext()
    }

    /// What failed while offline says nothing about the room, and no new event may ever come for it.
    func retryFailed() {
        if runs.retryFailed() { onChange?() }
    }

    func reset() {
        session += 1
        running.values.forEach { $0.cancel() }
        running = [:]
        waiting = Reihe()
        abgleich = Reihe()
        again = []
        nachgefragt = []
        runs = LastMessageRuns()
        sendeabgleich = SendevorschauAbgleich()
        found = [:]
        sources = [:]
        decryptionTries = [:]
        decryptionRetry?.cancel()
        decryptionRetry = nil
        pass = Pass()
        report?.cancel()
        report = nil
        ungemeldet = false
    }

    private func wartet(_ id: String) -> Bool {
        waiting.enthaelt(id) || abgleich.enthaelt(id)
    }

    private func startNext() {
        while running.count < Self.limit, !waiting.isEmpty || !abgleich.isEmpty {
            let next = waiting.isEmpty ? abgleich.removeFirst() : waiting.removeFirst()
            if pass.started == nil { pass.started = .now }
            let session = session
            let lookUp = lookUp
            running[next.id] = Task { [weak self] in
                let outcome = await lookUp(next.source)
                self?.finished(next.id, outcome, session: session)
            }
            pass.peak = max(pass.peak, running.count)
        }
    }

    private func finished(_ id: String, _ outcome: LastMessageOutcome, session: Int) {
        guard session == self.session else { return } // signed out or restarted meanwhile
        running[id] = nil
        runs.finished(id, failed: outcome == .failed)
        switch outcome {
        case .found(let message):
            if found[id] != message { ungemeldet = true }
            found[id] = message
            pass.found += 1
            trackDecryption(id, message)
        case .nothing:
            if found[id] != nil { ungemeldet = true }
            found[id] = nil
            decryptionTries[id] = nil
            pass.nothing += 1
        case .failed:
            sendeabgleich.fehlgeschlagen(id)
            pass.failed += 1
            countDecryptionAttempt(id)
        }
        if again.remove(id) != nil, let source = sources[id] { waiting.append(source) }
        startNext()
        guard running.isEmpty else { return reportSoon() }
        logPass()
        report?.cancel()
        report = nil
        ungemeldet = false
        onChange?()
    }

    /// A message whose key may still arrive is asked about again a few times. The wording comes from
    /// `SchluesselAnzeige` at read time, so nothing is frozen here; after the tries the loop simply stops.
    private func trackDecryption(_ id: String, _ message: LastMessage) {
        guard message.keyFailure?.canStillArrive == true else {
            decryptionTries[id] = nil
            return
        }
        let tries = decryptionTries[id, default: 0] + 1
        guard tries < decryptTries else {
            decryptionTries[id] = nil
            return
        }
        decryptionTries[id] = tries
        scheduleDecryptionRetry()
    }

    /// A failed or empty look-up still counts as an attempt: otherwise the eight-second retry would run forever.
    private func countDecryptionAttempt(_ id: String) {
        guard let tries = decryptionTries[id] else { return }
        let next = tries + 1
        guard next < decryptTries else {
            decryptionTries[id] = nil
            return
        }
        decryptionTries[id] = next
        scheduleDecryptionRetry()
    }

    private func scheduleDecryptionRetry() {
        guard decryptionRetry == nil else { return }
        let session = session
        let spacing = decryptSpacing
        decryptionRetry = Task { [weak self] in
            try? await Task.sleep(for: spacing)
            guard !Task.isCancelled, let self, session == self.session else { return }
            self.decryptionRetry = nil
            self.retryDecrypting()
        }
    }

    /// A message whose key may still arrive gets another look without waiting for a new event.
    private func retryDecrypting() {
        let due = found.filter {
            $0.value.keyFailure?.canStillArrive == true && decryptionTries[$0.key] != nil
        }.map(\.key)
        var asked = false
        for id in due where running[id] == nil && !wartet(id) {
            guard let source = sources[id] else { continue }
            waiting.append(source)
            asked = true
        }
        if asked { startNext() }
        if !decryptionTries.isEmpty { scheduleDecryptionRetry() }
    }

    /// A refresh reads every room, so a pass over hundreds asks for one at a time, not for one per result.
    private func reportSoon() {
        guard report == nil, ungemeldet else { return }
        report = Task { [weak self] in
            try? await Task.sleep(for: Self.reportSpacing)
            guard !Task.isCancelled, let self else { return }
            self.report = nil
            self.ungemeldet = false
            self.onChange?()
        }
    }

    /// Candidates in arrival order that know which rooms they hold. A refresh offers every room of the list, and asking
    /// both queues by walking them made each offer cost the length of the queues: hundreds of start checks turned one

    private struct Reihe {
        private var eintraege: [Candidate] = []
        private var anzahl: [String: Int] = [:]

        var isEmpty: Bool { eintraege.isEmpty }

        func enthaelt(_ id: String) -> Bool { anzahl[id] != nil }

        mutating func append(_ candidate: Candidate) {
            eintraege.append(candidate)
            anzahl[candidate.id, default: 0] += 1
        }

        mutating func removeFirst() -> Candidate {
            let erster = eintraege.removeFirst()
            vergiss(erster.id)
            return erster
        }

        /// Takes the room's first candidate out of the queue, if it waits there.
        @discardableResult
        mutating func entferne(_ id: String) -> Candidate? {
            guard enthaelt(id), let stelle = eintraege.firstIndex(where: { $0.id == id }) else { return nil }
            vergiss(id)
            return eintraege.remove(at: stelle)
        }

        private mutating func vergiss(_ id: String) {
            if let zahl = anzahl[id], zahl > 1 { anzahl[id] = zahl - 1 } else { anzahl[id] = nil }
        }
    }

    private func logPass() {
        guard let started = pass.started else { return }
        let time = (ContinuousClock.now - started).components
        let ms = time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000
        log.notice("last messages found \(self.pass.found, privacy: .public) nothing \(self.pass.nothing, privacy: .public) failed \(self.pass.failed, privacy: .public) at once \(self.pass.peak, privacy: .public) in \(ms, privacy: .public) ms")
        pass = Pass()
    }
}

/// Reads `/messages` directly. The events of a paginated timeline land in the event cache, and the SDK then counts them
/// as unread in every room without a read receipt: imported history would come back as a badge of 40 and open up there.
enum LastMessageEvents {
    enum Failure: Error { case status(Int), format }

    /// Encrypted events stay in: a message without key is still a message at a real time, and such a room must not
    /// pass for empty.
    private static let types = ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"]
    private static let defaultPageSize = 20
    private static let pathSegment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    /// Only the newest page asks for reactions as well: a reaction counts while no message is newer, and the pages
    /// behind it keep their whole size for messages.
    static func request(homeserver: String, roomID: String, accessToken: String, from: String?, pageSize: Int = defaultPageSize) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let types = from == nil ? types + ["m.reaction"] : types
        let filter = try JSONSerialization.data(withJSONObject: ["types": types, "lazy_load_members": true])
        let values = ["dir": "b", "limit": "\(max(1, min(100, pageSize)))", "filter": String(decoding: filter, as: UTF8.self), "from": from]
        let query = values.compactMap { key, value in
            value?.addingPercentEncoding(withAllowedCharacters: pathSegment).map { "\(key)=\($0)" }
        }.sorted().joined(separator: "&")
        guard let room = roomID.addingPercentEncoding(withAllowedCharacters: pathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(room)/messages?\(query)") else { throw Failure.format }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// An edit or a reaction is no message of its own, its relation stays readable in an encrypted event.
    static func decode(_ data: Data) throws -> LastMessagePage {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chunk = json["chunk"] as? [[String: Any]] else { throw Failure.format }
        var redacted: [String] = []
        var reaktion: Reaktionsereignis?
        // Only the newest thing of the page can be the reaction the row shows: after a message or another reaction
        // (even an unreadable one) nothing older is looked at.
        var vorne = true
        let events = chunk.compactMap { event -> LastMessagePage.Event? in
            // A redacted event still arrives in `/messages` with its old event_id. The text is gone at the server,
            // but the SDK's focused timeline keeps what it saw until the process ends; never ask it for this event.
            let unsigned = event["unsigned"] as? [String: Any]
            if unsigned?["redacted_because"] != nil {
                if let id = event["event_id"] as? String { redacted.append(id) }
                return nil
            }
            let content = event["content"] as? [String: Any]
            let relation = content?["m.relates_to"] as? [String: Any]
            let ts = (event["origin_server_ts"] as? NSNumber)?.doubleValue
            if relation?["rel_type"] as? String == "m.annotation" {
                if vorne, let content, let id = event["event_id"] as? String, let sender = event["sender"] as? String, let ts {
                    reaktion = Reaktionsereignis(content: content, eventID: id, sender: sender,
                                                 timestamp: Date(timeIntervalSince1970: ts / 1000))
                }
                vorne = false
                return nil
            }
            guard relation?["rel_type"] as? String != "m.replace" else { return nil }
            guard let id = event["event_id"] as? String else { return nil }
            vorne = false
            return LastMessagePage.Event(id: id, isEncrypted: event["type"] as? String == "m.room.encrypted",
                                         date: ts.map { Date(timeIntervalSince1970: $0 / 1000) },
                                         sender: event["sender"] as? String)
        }
        return LastMessagePage(events: events, end: json["end"] as? String,
                               names: names(in: json["state"] as? [[String: Any]] ?? []),
                               redactedEventIDs: redacted, neuesteReaktion: reaktion)
    }

    private static func names(in state: [[String: Any]]) -> [String: String] {
        var names: [String: String] = [:]
        for event in state where event["type"] as? String == "m.room.member" {
            guard let id = event["state_key"] as? String,
                  let name = (event["content"] as? [String: Any])?["displayname"] as? String, !name.isEmpty else { continue }
            names[id] = name
        }
        return names
    }

    /// State of one event as the server sees it now. The focused timeline may still hold an older copy, so the

    enum EventState: Equatable, Sendable { case available, redacted, missing }

    static func eventRequest(homeserver: String, roomID: String, eventID: String, accessToken: String) throws -> URLRequest {
        let base = homeserver.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let room = roomID.addingPercentEncoding(withAllowedCharacters: pathSegment),
              let event = eventID.addingPercentEncoding(withAllowedCharacters: pathSegment),
              let url = URL(string: "\(base)/_matrix/client/v3/rooms/\(room)/event/\(event)") else { throw Failure.format }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func eventState(_ data: Data, status: Int) -> EventState {
        if status == 403 || status == 404 { return .missing }
        guard (200..<300).contains(status) else { return .missing }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .missing }
        return (json["unsigned"] as? [String: Any])?["redacted_because"] != nil ? .redacted : .available
    }

    static func eventState(homeserver: String, roomID: String, eventID: String, accessToken: String,
                           with transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> EventState {
        let (data, response) = try await transport(try eventRequest(homeserver: homeserver, roomID: roomID,
                                                                    eventID: eventID, accessToken: accessToken))
        return eventState(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func fetch(homeserver: String, roomID: String, accessToken: String, from: String?,
                      pageSize: Int = defaultPageSize,
                      with transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> LastMessagePage {
        let (data, response) = try await transport(try request(homeserver: homeserver, roomID: roomID, accessToken: accessToken, from: from, pageSize: pageSize))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.status(status) }
        return try decode(data)
    }
}

struct LastMessageSource: Sendable {
    var room: Room
    var page: @Sendable (String?) async throws -> LastMessagePage
    /// The exact readable row at the start of this look. A changed preview invalidates the proof.
    var gelistet: LastMessagePage.Vorgaenger?
}

/// Finds the newest event that can be a message, and reads it through a timeline focused on it, which keys it and leaves
/// the event cache alone.
enum LastMessageLookUp {
    private static let pages = 3
    private static let reads = 5

    private enum Read {
        case message(LastMessage)
        case noMessage
        case failed
    }

    static func run(_ source: LastMessageSource) async -> LastMessageOutcome {
        var from: String?
        var left = reads
        var seiten = 0
        // The reaction and the names that came with it: only the newest page can name one.
        var reaktion: (ereignis: Reaktionsereignis, namen: [String: String], geloescht: [String])?
        while seiten < pages {
            guard let page = try? await source.page(from) else { return .failed }
            if from == nil, Self.listeIstAktuell(page, bekannt: source.gelistet?.date, gelistet: source.gelistet) { return .nothing }
            if from == nil, let ereignis = page.neuesteReaktion { reaktion = (ereignis, page.names, page.redactedEventIDs) }
            // A newest page of reactions only names no message and uses up none of the message pages.
            if from != nil || !page.events.isEmpty { seiten += 1 }
            for event in page.events.prefix(left) {
                left -= 1
                let message: LastMessage
                switch await read(event.id, in: source.room, names: page.names) {
                case .message(let result): message = result
                case .noMessage: continue
                case .failed:
                    // The SDK could not build a timeline around this event here. A bridge bot's plain notice stays no
                    // message, an encrypted event keeps its place from the page, and everything else is retried: a
                    // transient read must never freeze a neutral line in the room list.
                    if bridgeBotNotice(event, page: page, ownUserID: source.room.ownUserId()) { continue }
                    guard let fallback = fallback(for: event, page: page, ownUserID: source.room.ownUserId()) else {
                        return .failed
                    }
                    message = fallback
                }
                // A failed decryption at the same clock and sender cannot by itself displace the SDK text.
                // Verify the exact older message, within the existing per-room read limit.
                var gelesen: LastMessage?
                if message.keyFailure != nil, let gelistet = source.gelistet,
                   message.date == gelistet.date, message.senderID == gelistet.sender, left > 0,
                   let id = page.vorgaenger(von: event.id, gelistet: gelistet),
                   case .message(let alt) = await read(id, in: source.room, names: page.names) {
                    gelesen = alt
                }
                let aktuell = page.nachServerfolge(message, gelistet: source.gelistet, gelesen: gelesen)
                return .found(await ergaenzt(aktuell, um: reaktion, in: source.room))
            }
            guard left > 0, let end = page.end else { break }
            from = end
        }
        return .nothing
    }

    /// True when the newest page names nothing newer than the room list's readable message: the row is right, and the
    /// look ends without reading an event (`.nothing` leaves the room list's message in place). A reaction after it,
    /// or a newest event without a time, still asks for the full look.
    static func listeIstAktuell(_ page: LastMessagePage, bekannt: Date?, gelistet: LastMessagePage.Vorgaenger? = nil) -> Bool {
        guard let bekannt, page.neuesteReaktion == nil else { return false }
        // An empty first page may only mean the client dropped edits and redactions: nothing newer only at the start.
        guard let neuestes = page.events.first else { return page.end == nil }
        guard let date = neuestes.date, date <= bekannt else { return false }
        return gelistet.map { !page.hatVorgaenger(von: neuestes.id, gelistet: $0) } ?? true
    }

    /// Adds the reaction that came after the message. The quote is the message itself where the reaction points at
    /// it, else one more read of the reacted-to event; an unreadable or deleted target leaves the line without a quote.
    private static func ergaenzt(_ message: LastMessage, um reaktion: (ereignis: Reaktionsereignis, namen: [String: String], geloescht: [String])?,
                                 in room: Room) async -> LastMessage {
        guard let reaktion else { return message }
        var ziel: LastMessage? = message
        if reaktion.geloescht.contains(reaktion.ereignis.zielEventID) {
            // A deleted message is never quoted, whatever a timeline still remembers of it.
            ziel = nil
        } else if reaktion.ereignis.zielEventID != message.eventID {
            if case .message(let gelesen) = await read(reaktion.ereignis.zielEventID, in: room, names: reaktion.namen) {
                ziel = gelesen
            } else {
                ziel = nil
            }
        }
        var message = message
        message.reaktion = LetzteReaktion(reaktion.ereignis, name: reaktion.namen[reaktion.ereignis.sender],
                                          ownUserID: room.ownUserId(), ziel: ziel)
        return message
    }

    /// What the page alone can say about an event whose timeline read failed. Only an encrypted event qualifies: it
    /// is unreadable here by nature, keeps its real time from the server and stays a key notice. A plain event's read
    /// failure is transient (SDK or network), so no neutral text is invented or cached for it, and without
    /// `origin_server_ts` no time is made up either.
    static func fallback(for event: LastMessagePage.Event, page: LastMessagePage, ownUserID: String) -> LastMessage? {
        guard event.isEncrypted, let date = event.date else { return nil }
        let name = displayName(of: event, page: page)
        let isOwn = event.sender == ownUserID
        let isBot = event.sender.map { Network.isBridgeBot($0, displayName: name) } ?? false
        let sender: String? = isOwn ? "Du" : isBot ? nil : name
        return LastMessage(date: date, preview: "", sender: sender, isOwn: isOwn,
                           keyFailure: .unknown, eventID: event.id, senderID: event.sender)
    }

    /// A bridge bot's plain notice says what the bridge did; the message behind it counts, so the look-up goes on.
    static func bridgeBotNotice(_ event: LastMessagePage.Event, page: LastMessagePage, ownUserID: String) -> Bool {
        guard !event.isEncrypted, event.sender != ownUserID else { return false }
        return event.sender.map { Network.isBridgeBot($0, displayName: displayName(of: event, page: page)) } ?? false
    }

    private static func displayName(of event: LastMessagePage.Event, page: LastMessagePage) -> String? {
        event.sender.map { displayName($0, known: page.names[$0]) }
    }

    /// The name the server sent with the page, else the localpart: never an invented one.
    static func displayName(_ id: String, known: String?) -> String {
        known.map(SDKMapping.cleanServiceSuffix)
            ?? id.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? id
    }

    private static func read(_ id: String, in room: Room, names: [String: String]) async -> Read {
        // `reportUtds` off: asking the sync service to report the missing key makes the SDK throw for a focused
        // timeline around an undecryptable event, which cost the room its time and its preview. The key is still
        // asked for below, and the content keeps its real cause, so an honest key notice stays possible.
        guard let timeline = try? await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .event(eventId: id, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)), filter: .all,
            internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false)) else { return .failed }
        guard let event = try? await timeline.getEventTimelineItemByEventId(eventId: id) else { return .noMessage }
        let at = SDKMapping.date(event.timestamp)
        let failure = SDKMapping.keyFailure(of: event.content)
        // A message without key is still the newest message. Reporting the UTD asks for the key again; the resolver
        // repeats the look-up while the cause can still arrive.
        if let encrypted = SDKMapping.encrypted(event.content),
           case .megolmV1AesSha2(let sessionId, _) = encrypted {
            timeline.retryDecryption(sessionIds: [sessionId])
        }
        let known = names[event.sender].map(SDKMapping.cleanServiceSuffix)
        let displayName = known ?? SDKMapping.name(event.senderProfile, fallback: event.sender)
        let kind = SDKMapping.messageKind(event.content) ?? .undecryptable
        let author = PreviewAuthors.author(userID: event.sender, displayName: displayName, kind: kind, isOwn: event.isOwn)
        if case .service = author { return .noMessage } // the bot says what it did, the message behind it counts
        let sender: String? = if case .person(let name) = author { name } else { nil }
        guard let preview = SDKMapping.preview(event.content, receivedAt: at) else { return .noMessage }
        return .message(LastMessage(date: at, preview: failure == nil ? preview : "", sender: sender, isOwn: event.isOwn,
                                    keyFailure: failure, isVoice: SDKMapping.isVoice(kind),
                                    voiceSeconds: SDKMapping.voiceSeconds(of: event.content), eventID: id,
                                    senderID: event.sender))
    }
}
