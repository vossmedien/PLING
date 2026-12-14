import Foundation
import Testing
@testable import MNNotify
import MNCore
import MNMatrix

/// Stub `URLProtocol` for deterministic, network-free testing of `NotificationCleanup.MatrixHTTP` and `LesestandAbruf`.
private final class StubHTTPProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case chunks(status: Int, expectedLength: Int64?, chunks: [Data])
        case redirect(to: String, status: Int)
    }

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: @Sendable (URLRequest) -> Reply] = [:]
        func set(_ id: String, _ handler: @escaping @Sendable (URLRequest) -> Reply) { lock.withLock { handlers[id] = handler } }
        func remove(_ id: String) { lock.withLock { _ = handlers.removeValue(forKey: id) } }
        func get(_ id: String) -> (@Sendable (URLRequest) -> Reply)? { lock.withLock { handlers[id] } }
    }

    private static let registry = Registry()

    static func register(id: String, handler: @escaping @Sendable (URLRequest) -> Reply) {
        registry.set(id, handler)
    }

    static func unregister(id: String) {
        registry.remove(id)
    }

    static func makeSession(id: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTPProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Stub-ID": id]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Test-Stub-ID") ?? ""
        let handler = Self.registry.get(id)
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch handler(request) {
        case .chunks(let status, let expectedLength, let chunks):
            var headers: [String: String] = ["Content-Type": "application/json"]
            if let expectedLength { headers["Content-Length"] = String(expectedLength) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target, let status):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target])!
            var next = URLRequest(url: URL(string: target)!)
            next.allHTTPHeaderFields = request.allHTTPHeaderFields
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}

private final class LockedList<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Element] = []
    func append(_ value: Element) { lock.withLock { values.append(value) } }
    var items: [Element] { lock.withLock { values } }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int
    init(_ initial: Int = 0) { value = initial }
    func increment() -> Int { lock.withLock { value += 1; return value } }
    var current: Int { lock.withLock { value } }
}

@Suite struct MatrixHTTPTests {
    @Test func bufferedMultiChunkLoadReturnsFullPayloadAndSendsBearer() async {
        let id = UUID().uuidString
        let seenAuth = LockedList<String>()
        StubHTTPProtocol.register(id: id) { req in
            if let auth = req.value(forHTTPHeaderField: "Authorization") { seenAuth.append(auth) }
            let part1 = Data(repeating: 0x41, count: 4096)
            let part2 = Data(repeating: 0x42, count: 4096)
            return .chunks(status: 200, expectedLength: Int64(part1.count + part2.count), chunks: [part1, part2])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let session = StubHTTPProtocol.makeSession(id: id)
        let data = await NotificationCleanup.MatrixHTTP.get(
            url: URL(string: "https://hs.example.invalid/test")!,
            bearerToken: "tok-labor",
            timeout: 5,
            maxBytes: 8192,
            session: session
        )
        #expect(data?.count == 8192)
        #expect(data?.prefix(4) == Data([0x41, 0x41, 0x41, 0x41]))
        #expect(data?.suffix(4) == Data([0x42, 0x42, 0x42, 0x42]))
        #expect(seenAuth.items == ["Bearer tok-labor"])
    }

    @Test func rejectsResponseWhenExpectedLengthExceedsMaxBytes() async {
        let id = UUID().uuidString
        StubHTTPProtocol.register(id: id) { _ in
            .chunks(status: 200, expectedLength: 500, chunks: [Data(repeating: 0x58, count: 500)])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let session = StubHTTPProtocol.makeSession(id: id)
        let data = await NotificationCleanup.MatrixHTTP.get(
            url: URL(string: "https://hs.example.invalid/big")!,
            bearerToken: "tok-labor",
            timeout: 5,
            maxBytes: 256,
            session: session
        )
        #expect(data == nil)
    }

    @Test func rejectsChunkedResponseExceedingMaxBytesWithoutContentLength() async {
        let id = UUID().uuidString
        StubHTTPProtocol.register(id: id) { _ in
            .chunks(status: 200, expectedLength: nil, chunks: [
                Data(repeating: 0x31, count: 128),
                Data(repeating: 0x32, count: 128),
                Data(repeating: 0x33, count: 1),
            ])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let session = StubHTTPProtocol.makeSession(id: id)
        let data = await NotificationCleanup.MatrixHTTP.get(
            url: URL(string: "https://hs.example.invalid/stream")!,
            bearerToken: "tok-labor",
            timeout: 5,
            maxBytes: 256,
            session: session
        )
        #expect(data == nil)
    }

    @Test func refusesRedirectAndNeverContactsRedirectTarget() async {
        let id = UUID().uuidString
        let requestedHosts = LockedList<String>()
        StubHTTPProtocol.register(id: id) { req in
            if let host = req.url?.host { requestedHosts.append(host) }
            if req.url?.host == "hs.example.invalid" {
                return .redirect(to: "https://evil.example.invalid/steal", status: 302)
            }
            return .chunks(status: 200, expectedLength: 2, chunks: [Data("{}".utf8)])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let session = StubHTTPProtocol.makeSession(id: id)
        let data = await NotificationCleanup.MatrixHTTP.get(
            url: URL(string: "https://hs.example.invalid/redir")!,
            bearerToken: "tok-secret",
            timeout: 5,
            maxBytes: 1024,
            session: session
        )
        #expect(data == nil)
        #expect(requestedHosts.items == ["hs.example.invalid"])
    }

    @Test func rejectsNon200StatusCodes() async {
        let id = UUID().uuidString
        StubHTTPProtocol.register(id: id) { _ in
            .chunks(status: 401, expectedLength: 2, chunks: [Data("{}".utf8)])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let session = StubHTTPProtocol.makeSession(id: id)
        let data = await NotificationCleanup.MatrixHTTP.get(
            url: URL(string: "https://hs.example.invalid/unauth")!,
            bearerToken: "tok-expired",
            timeout: 5,
            maxBytes: 1024,
            session: session
        )
        #expect(data == nil)
    }
}

@Suite struct LesestandAbrufTests {
    private let jetzt = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func parsesRoomStatesWithMutesArchivesStatusAndSnoozes() {
        let futureMs = Int64((jetzt.timeIntervalSince1970 + 3600) * 1000)
        let pastMs = Int64((jetzt.timeIntervalSince1970 - 60) * 1000)
        let syncJSON: [String: Any] = [
            "account_data": [
                "events": [
                    [
                        "type": "org.example.pling.settings",
                        "content": [
                            "entries": [
                                "snooze.!snoozed:hs": ["v": futureMs],
                                "snooze.!expired:hs": ["v": pastMs],
                            ]
                        ],
                    ]
                ]
            ],
            "rooms": [
                "join": [
                    "!read:hs": ["unread_notifications": ["notification_count": 0]],
                    "!unread:hs": ["unread_notifications": ["notification_count": 3]],
                    "!muted:hs": ["unread_notifications": ["notification_count": 2]],
                    "!archived:hs": [
                        "unread_notifications": ["notification_count": 4],
                        "account_data": ["events": [["type": "m.tag", "content": ["tags": ["m.low_priority": [:]]]]]],
                    ],
                    "!status:hs": [
                        "unread_notifications": ["notification_count": 7],
                        "state": ["events": [["type": "m.room.name", "content": ["name": "WhatsApp Status Broadcast"]]]],
                    ],
                    "!snoozed:hs": ["unread_notifications": ["notification_count": 5]],
                    "!expired:hs": ["unread_notifications": ["notification_count": 1]],
                ]
            ],
        ]
        let rulesJSON: [String: Any] = [
            "global": [
                "override": [
                    ["rule_id": "!muted:hs", "actions": ["dont_notify"]],
                    ["rule_id": "org.example.pling.quiet.!unread:hs", "actions": []],
                ]
            ]
        ]

        let states = NotificationCleanup.LesestandAbruf.parseRoomStates(
            syncJSON: syncJSON, pushRulesJSON: rulesJSON, now: jetzt
        )
        #expect(states["!read:hs"] == MNCore.BadgeRule.Room(unread: 0))
        #expect(states["!unread:hs"] == MNCore.BadgeRule.Room(unread: 3))
        #expect(states["!muted:hs"] == MNCore.BadgeRule.Room(unread: 2, isMuted: true))
        #expect(states["!archived:hs"] == MNCore.BadgeRule.Room(unread: 4, isArchived: true))
        #expect(states["!status:hs"] == MNCore.BadgeRule.Room(unread: 7, isStatusFeed: true))
        #expect(states["!snoozed:hs"] == MNCore.BadgeRule.Room(unread: 5, isSnoozed: true))
        #expect(states["!expired:hs"] == MNCore.BadgeRule.Room(unread: 1, isSnoozed: false))
        #expect(MNCore.BadgeRule.count(Array(states.values)) == 4) // !unread (3) + !expired (1)
    }

    @Test func roomStatesFetchesSyncAndPushRulesOverHTTP() async throws {
        let id = UUID().uuidString
        let paths = LockedList<String>()
        let syncBody = try JSONSerialization.data(withJSONObject: [
            "rooms": ["join": [
                "!a:hs": ["unread_notifications": ["notification_count": 0]],
                "!b:hs": ["unread_notifications": ["notification_count": 2]],
                "!c:hs": ["unread_notifications": ["notification_count": 5]],
            ]]
        ])
        let rulesBody = try JSONSerialization.data(withJSONObject: [
            "global": ["override": [["rule_id": "!c:hs", "actions": []]]]
        ])
        StubHTTPProtocol.register(id: id) { req in
            let path = req.url?.path ?? ""
            paths.append(path)
            if path == "/_matrix/client/v3/sync" {
                return .chunks(status: 200, expectedLength: Int64(syncBody.count), chunks: [syncBody])
            }
            if path == "/_matrix/client/v3/pushrules" {
                return .chunks(status: 200, expectedLength: Int64(rulesBody.count), chunks: [rulesBody])
            }
            return .chunks(status: 404, expectedLength: 0, chunks: [])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let abruf = NotificationCleanup.LesestandAbruf(
            homeserver: "https://hs.example.invalid/",
            accessToken: "tok-labor",
            session: StubHTTPProtocol.makeSession(id: id)
        )
        let states = try #require(await abruf.roomStates(now: jetzt))
        #expect(Set(paths.items) == ["/_matrix/client/v3/sync", "/_matrix/client/v3/pushrules"])
        #expect(states["!a:hs"]?.unread == 0)
        #expect(states["!b:hs"]?.unread == 2 && states["!b:hs"]?.isMuted == false)
        #expect(states["!c:hs"]?.unread == 5 && states["!c:hs"]?.isMuted == true)
    }

    @Test func roomStatesReturnsNilWhenSyncFails() async {
        let id = UUID().uuidString
        StubHTTPProtocol.register(id: id) { req in
            if req.url?.path == "/_matrix/client/v3/sync" {
                return .chunks(status: 503, expectedLength: 0, chunks: [])
            }
            return .chunks(status: 200, expectedLength: 2, chunks: [Data("{}".utf8)])
        }
        defer { StubHTTPProtocol.unregister(id: id) }

        let abruf = NotificationCleanup.LesestandAbruf(
            homeserver: "https://hs.example.invalid",
            accessToken: "tok-labor",
            session: StubHTTPProtocol.makeSession(id: id)
        )
        #expect(await abruf.roomStates(now: jetzt) == nil)
    }

    @Test func lesestandAuswertenClearsOnlyRawZeroAndAppliesLoweredAndSilencesToBadge() {
        let states: [String: MNCore.BadgeRule.Room] = [
            "!gelesen:hs": MNCore.BadgeRule.Room(unread: 0),
            "!ghost:hs": MNCore.BadgeRule.Room(unread: 2),
            "!stummDienst:hs": MNCore.BadgeRule.Room(unread: 3),
            "!normal:hs": MNCore.BadgeRule.Room(unread: 4),
        ]
        let saved = MitteilungsPush.BadgeState(
            count: 4,
            rooms: ["!normal:hs"],
            status: [],
            muted: [],
            ignored: [],
            silenced: ["!stummDienst:hs"],
            silencedUntil: ["!stummDienst:hs": jetzt.addingTimeInterval(600)],
            gesenkt: ["!ghost:hs": .init(zahl: 0, server: 2)]
        )
        let ergebnis = NotificationCleanup.lesestandAuswerten(
            states: states,
            gesenkt: { MitteilungsPush.gesenkt($0, saved: saved) },
            immerAus: saved.muted.union(saved.ignored),
            stummBis: saved.silencedUntil,
            jetzt: jetzt,
            fallbackBadge: 99
        )
        // Review R3-M1: `!ghost:hs` has raw server count 2, so it must NOT be cleared despite being lowered to 0.
        #expect(ergebnis.gelesen == .rooms(["!gelesen:hs"]))
        // Badge counts only `!normal:hs` (4); `!ghost:hs` lowered to 0, `!stummDienst:hs` actively silenced.
        #expect(ergebnis.badge == 4)
    }

    @Test func lesestandAuswertenFallsBackWhenStatesAreNil() {
        let ergebnis = NotificationCleanup.lesestandAuswerten(
            states: nil,
            gesenkt: { $0 },
            immerAus: [],
            stummBis: [:],
            jetzt: jetzt,
            fallbackBadge: 5
        )
        #expect(ergebnis.gelesen == .badgeOnly)
        #expect(ergebnis.badge == 5)
    }
}

@Suite struct NSELaufMerkerTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nse-merker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func tracksActiveToFinishedAndStoresNoRawEventID() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let event = "$geheim-ereignis-12345"

        #expect(NotificationCleanup.NSELaufMerker.zustand(ereignis: event, in: dir, jetzt: start) == .unbekannt)
        NotificationCleanup.NSELaufMerker.beginne(ereignis: event, in: dir, jetzt: start)
        #expect(NotificationCleanup.NSELaufMerker.zustand(ereignis: event, in: dir, jetzt: start.addingTimeInterval(1)) == .aktiv)

        // Content-free guarantee: raw event ID must not appear in the stored file.
        let raw = try String(contentsOf: dir.appendingPathComponent(NotificationCleanup.NSELaufMerker.dateiname), encoding: .utf8)
        #expect(!raw.contains(event))

        NotificationCleanup.NSELaufMerker.beende(ereignis: event, in: dir, jetzt: start.addingTimeInterval(2))
        #expect(NotificationCleanup.NSELaufMerker.zustand(ereignis: event, in: dir, jetzt: start.addingTimeInterval(3)) == .fertig)
    }

    @Test func staleActiveMarkerExpiresAfterAktivGrenze() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        NotificationCleanup.NSELaufMerker.beginne(ereignis: "$alt", in: dir, jetzt: start)
        let spaet = start.addingTimeInterval(NotificationCleanup.NSELaufMerker.aktivGrenze + 1)
        #expect(NotificationCleanup.NSELaufMerker.zustand(ereignis: "$alt", in: dir, jetzt: spaet) == .unbekannt)
    }

    @Test func warteAufNSEReturnsImmediatelyWhenAlreadyFinishedOrWithoutContainer() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        NotificationCleanup.NSELaufMerker.beginne(ereignis: "$fertig", in: dir, jetzt: start)
        NotificationCleanup.NSELaufMerker.beende(ereignis: "$fertig", in: dir, jetzt: start)

        let sleeps = LockedInt()
        let ok = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$fertig",
            in: dir,
            jetzt: { start },
            schlafe: { _ in _ = sleeps.increment() }
        )
        #expect(ok == true)
        #expect(sleeps.current == 0)

        let ohneOrdner = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$fertig",
            in: nil,
            jetzt: { start },
            schlafe: { _ in _ = sleeps.increment() }
        )
        #expect(ohneOrdner == false)
        #expect(sleeps.current == 0)
    }

    @Test func warteAufNSEYieldsUntilNSEFinishesWithinBudget() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        NotificationCleanup.NSELaufMerker.beginne(ereignis: "$lauf", in: dir, jetzt: start)

        let ticks = LockedInt()
        let ok = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$lauf",
            in: dir,
            maxWartezeit: .milliseconds(1500),
            anlauf: .milliseconds(250),
            takt: .milliseconds(50),
            jetzt: { start },
            schlafe: { _ in
                if ticks.increment() == 3 {
                    NotificationCleanup.NSELaufMerker.beende(ereignis: "$lauf", in: dir, jetzt: start)
                }
            }
        )
        #expect(ok == true)
        #expect(ticks.current == 3)
    }

    @Test func warteAufNSECapsAtMaxWartezeitWhenNSEStaysActive() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        NotificationCleanup.NSELaufMerker.beginne(ereignis: "$langsam", in: dir, jetzt: start)

        let ticks = LockedInt()
        let ok = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$langsam",
            in: dir,
            maxWartezeit: .milliseconds(1500),
            anlauf: .milliseconds(250),
            takt: .milliseconds(50),
            jetzt: { start },
            schlafe: { _ in _ = ticks.increment() }
        )
        #expect(ok == false)
        #expect(ticks.current == 30) // 1500 ms / 50 ms
    }

    @Test func warteAufNSEHandlesAppWakingBeforeNSEStarts() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        // Case A: NSE never starts -> stops after anlauf (250 ms = 5 ticks).
        let ticksNone = LockedInt()
        let noneOk = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$ohne-nse",
            in: dir,
            maxWartezeit: .milliseconds(1500),
            anlauf: .milliseconds(250),
            takt: .milliseconds(50),
            jetzt: { start },
            schlafe: { _ in _ = ticksNone.increment() }
        )
        #expect(noneOk == false)
        #expect(ticksNone.current == 5)

        // Case B: NSE starts on tick 2 and finishes on tick 6 -> waits for finish!
        let ticksLate = LockedInt()
        let lateOk = await NotificationCleanup.NSELaufMerker.warteAufNSE(
            ereignis: "$spaet",
            in: dir,
            maxWartezeit: .milliseconds(1500),
            anlauf: .milliseconds(250),
            takt: .milliseconds(50),
            jetzt: { start },
            schlafe: { _ in
                let n = ticksLate.increment()
                if n == 2 { NotificationCleanup.NSELaufMerker.beginne(ereignis: "$spaet", in: dir, jetzt: start) }
                if n == 6 { NotificationCleanup.NSELaufMerker.beende(ereignis: "$spaet", in: dir, jetzt: start) }
            }
        )
        #expect(lateOk == true)
        #expect(ticksLate.current == 6)
    }
}
