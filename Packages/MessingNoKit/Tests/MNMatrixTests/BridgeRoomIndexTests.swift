import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func bridge(_ content: String, key: String = "fi.mau.bridge://whatsapp/1") -> String {
    #"{"type": "m.bridge", "state_key": "\#(key)", "sender": "@whatsappbot:hs.invalid", "content": \#(content)}"#
}

private func room(_ events: String...) -> String {
    #"{"membership": "join", "name": "Erfundener Name", "timeline": [{"type": "m.room.message", "content": {"body": "Erfundener Klartext"}}], "required_state": [\#(events.joined(separator: ","))]}"#
}

private func answer(_ rooms: [String: String], count: Int? = nil) -> Data {
    let body = rooms.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
    return Data(#"{"pos": "7", "lists": {"bridge": {"count": \#(count ?? rooms.count)}}, "rooms": {\#(body)}}"#.utf8)
}

private func reply(_ request: URLRequest, status: Int) throws -> URLResponse {
    let url = try #require(request.url)
    return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
}

private func decoded(_ rooms: [String: String]) throws -> BridgeRoomIndex { try BridgeRoomFetch.decode(answer(rooms)).rooms }

private func index(_ rooms: [String: BridgeRoomType?]) -> BridgeRoomIndex {
    var index = BridgeRoomIndex()
    for (id, type) in rooms { index.set(type, for: id) }
    return index
}

@Suite struct BridgeRoomFetchTests {
    @Test func theRequestOnlyAsksForMBridgeOnItsOwnConnection() throws {
        let request = try BridgeRoomFetch.request(homeserver: "https://hs.invalid/", accessToken: "erfunden")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://hs.invalid/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer erfunden")
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(body.keys) == ["conn_id", "lists"])
        #expect(body["conn_id"] as? String == "messingno-bridge-info")
        let lists = try #require(body["lists"] as? [String: [String: Any]])
        let list = try #require(lists["bridge"])
        #expect(Array(lists.keys) == ["bridge"])
        #expect(list["ranges"] as? [[Int]] == [[0, 999]])
        #expect(list["timeline_limit"] as? Int == 1)
        #expect(list["required_state"] as? [[String]] == [["m.bridge", "*"], ["com.beeper.room_features", "*"],
                                                            ["m.space.child", "*"]])
    }

    @Test func theDecoderKnowsEveryRoomType() throws {
        let index = try decoded([
            "!dm": room(bridge(#"{"com.beeper.room_type.v2": "dm", "com.beeper.room_type": "dm"}"#)),
            "!group": room(bridge(#"{"com.beeper.room_type.v2": "group_dm", "com.beeper.room_type": "dm"}"#)),
            "!space": room(bridge(#"{"com.beeper.room_type.v2": "space", "com.beeper.room_type": "space"}"#)),
        ])
        #expect(index.type(of: "!dm") == .dm)
        #expect(index.type(of: "!group") == .groupDM)
        #expect(index.type(of: "!space") == .space)
    }

    @Test func aMissingOrUnknownKeyIsUnspecified() throws {
        let index = try decoded([
            "!missing": room(bridge(#"{"bridgebot": "@whatsappbot:hs.invalid"}"#)),
            "!empty": room(bridge(#"{"com.beeper.room_type.v2": ""}"#)),
            "!unknown": room(bridge(#"{"com.beeper.room_type.v2": "neu_erfunden"}"#)),
            "!wrongType": room(bridge(#"{"com.beeper.room_type.v2": 7}"#)),
            "!noContent": room(bridge("null")),
        ])
        for id in ["!missing", "!empty", "!unknown", "!wrongType", "!noContent"] {
            #expect(index.type(of: id) == .unspecified, "\(id)")
            #expect(index.knows(id), "\(id)")
        }
    }

    @Test func aRoomWithoutMBridgeIsSeenButHasNoType() throws {
        let index = try decoded(["!matrix": room()])
        #expect(index.type(of: "!matrix") == nil)
        #expect(index.knows("!matrix"))
    }

    @Test func theDecoderKeepsTheBridgesTeamAndChannelIDs() throws {
        let index = try decoded([
            "!channel": room(bridge(#"{"com.beeper.room_type.v2": "group_dm", "protocol": {"id": "slack"}, "network": {"id": "T0123ABCD", "displayname": "Demo"}, "channel": {"id": "C0456EFGH", "name": "demo"}}"#,
                                   key: "fi.mau.bridge://slack/1")),
            "!dm": room(bridge(#"{"com.beeper.room_type.v2": "dm", "protocol": {"id": "slack"}, "network": {"id": "T0123ABCD"}, "channel": {"id": "D0456EFGH"}}"#,
                               key: "fi.mau.bridge://slack/1")),
        ])
        #expect(index.ref(of: "!channel")?.networkID == "T0123ABCD")
        #expect(index.ref(of: "!channel")?.channelID == "C0456EFGH")
        #expect(index.ref(of: "!dm")?.networkID == "T0123ABCD")
        #expect(index.ref(of: "!dm")?.channelID == "D0456EFGH")
    }

    @Test func aMergeKeepsTheBridgeRefOfAnAskedRoom() {
        var known = BridgeRoomIndex()
        known.set(.dm, ref: BridgeRoomRef(networkID: "T0123ABCD", channelID: "D0456EFGH"), for: "!a")
        known.merge(BridgeRoomIndex(), asked: ["!a"])
        #expect(known.ref(of: "!a")?.networkID == "T0123ABCD")
        #expect(known.ref(of: "!a")?.channelID == "D0456EFGH")
    }

    @Test func anOlderStoredIndexStillDecodes() throws {
        let old = Data(#"{"types": {"!a": "dm"}, "unbridged": ["!b"]}"#.utf8)
        let index = try JSONDecoder().decode(BridgeRoomIndex.self, from: old)
        #expect(index.type(of: "!a") == .dm)
        #expect(index.knows("!b"))
        #expect(index.ref(of: "!a") == nil)
    }

    @Test func anInviteSaysNothingYet() throws {
        let index = try decoded([
            "!invite": #"{"membership": "invite", "invite_state": [{"type": "m.room.name"}]}"#,
            "!stripped": #"{"stripped_state": [{"type": "m.room.name"}]}"#,
            "!knock": #"{"membership": "knock"}"#,
            "!left": #"{"membership": "leave"}"#,
        ])
        #expect(index == BridgeRoomIndex())
    }

    @Test func aRoomWithoutMembershipFieldIsJoined() throws {
        #expect(try decoded(["!r": #"{"required_state": []}"#]).knows("!r"))
    }

    @Test func twoBridgesInOneRoomGiveTheSameResultEveryTime() throws {
        let events = [bridge(#"{}"#, key: "b"), bridge(#"{"com.beeper.room_type.v2": "dm"}"#, key: "c"), bridge(#"{"com.beeper.room_type.v2": "group_dm"}"#, key: "d")]
        #expect(try decoded(["!r": room(events[0], events[1], events[2])]).type(of: "!r") == .dm)
        #expect(try decoded(["!r": room(events[2], events[1], events[0])]).type(of: "!r") == .dm)
    }

    @Test func otherStateIsIgnored() throws {
        let other = #"{"type": "m.room.topic", "state_key": "", "content": {"com.beeper.room_type.v2": "dm"}}"#
        #expect(try decoded(["!r": room(other)]).type(of: "!r") == nil)
    }

    @Test func anEmptyAnswerIsValidAndNoAnswerIsNot() throws {
        #expect(try BridgeRoomFetch.decode(Data(#"{"pos": "1"}"#.utf8)) == .init(rooms: BridgeRoomIndex(), total: 0))
        #expect(throws: BridgeRoomFetch.Failure.malformed) { try BridgeRoomFetch.decode(Data("[]".utf8)) }
        #expect(throws: BridgeRoomFetch.Failure.malformed) { try BridgeRoomFetch.decode(Data("<html>".utf8)) }
        #expect(throws: BridgeRoomFetch.Failure.malformed) { try BridgeRoomFetch.decode(Data(#"{"errcode": "M_UNKNOWN"}"#.utf8)) }
    }

    @Test func theTotalTellsWhenTheRoomLimitCutsTheList() throws {
        #expect(try BridgeRoomFetch.decode(answer(["!r": room()], count: 1200)).total == 1200)
    }

    @Test func aRefusedFetchIsAFailureWithItsStatus() async {
        await #expect(throws: BridgeRoomFetch.Failure.status(401)) {
            try await BridgeRoomFetch.fetch(homeserver: "https://hs.invalid", accessToken: "erfunden") { request in
                (Data(), try reply(request, status: 401))
            }
        }
    }

    @Test func aFetchReadsTheAnswer() async throws {
        let result = try await BridgeRoomFetch.fetch(homeserver: "https://hs.invalid", accessToken: "erfunden") { request in
            (answer(["!r": room(bridge(#"{"com.beeper.room_type.v2": "dm"}"#))]), try reply(request, status: 200))
        }
        #expect(result.rooms.type(of: "!r") == .dm)
        #expect(result.total == 1)
    }
}

@Suite struct BridgeMuteFetchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theReadAsksForTheRoomsAccountDataOnly() throws {
        let request = try BridgeMuteFetch.request(homeserver: "https://hs.invalid/", userID: "@ich:hs.invalid",
                                                  roomID: "!wa:hs.invalid", accessToken: "erfunden")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://hs.invalid/_matrix/client/v3/user/%40ich%3Ahs.invalid/rooms/%21wa%3Ahs.invalid/account_data/com.beeper.mute")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer erfunden")
        #expect(request.httpBody == nil)
    }

    @Test func theAnswerReadsAsMutedExpiredOrNothing() throws {
        #expect(try BridgeMuteFetch.decode(Data(#"{"muted_until": -1}"#.utf8)) == BridgeMuteState(mutedUntil: -1))
        #expect(try BridgeMuteFetch.decode(Data(#"{"muted_until": 1800000001000}"#.utf8))?.isMuted(at: now) == true)
        #expect(try BridgeMuteFetch.decode(Data(#"{"muted_until": 1799999999000}"#.utf8))?.isMuted(at: now) == false)
        #expect(try BridgeMuteFetch.decode(Data(#"{"muted_until": 0}"#.utf8))?.isMuted(at: now) == false)
        #expect(try BridgeMuteFetch.decode(Data(#"{"other": true}"#.utf8)) == nil)
        #expect(throws: BridgeMuteFetch.Failure.malformed) { try BridgeMuteFetch.decode(Data("[]".utf8)) }
    }

    @Test func noAccountDataForTheRoomMeansNoServiceMute() async throws {
        let state = try await BridgeMuteFetch.fetch(homeserver: "https://hs.invalid", userID: "@ich:hs.invalid",
                                                    roomID: "!r:hs.invalid", accessToken: "erfunden") { request in
            (Data(#"{"errcode":"M_NOT_FOUND"}"#.utf8), try reply(request, status: 404))
        }
        #expect(state == nil)
    }

    @Test func aReadRoomYieldsTheState() async throws {
        let state = try await BridgeMuteFetch.fetch(homeserver: "https://hs.invalid", userID: "@ich:hs.invalid",
                                                    roomID: "!r:hs.invalid", accessToken: "erfunden") { request in
            (Data(#"{"muted_until": -1}"#.utf8), try reply(request, status: 200))
        }
        #expect(state == BridgeMuteState(mutedUntil: -1))
    }

    @Test func aRefusedReadIsAFailureWithItsStatus() async {
        await #expect(throws: BridgeMuteFetch.Failure.status(500)) {
            try await BridgeMuteFetch.fetch(homeserver: "https://hs.invalid", userID: "@ich:hs.invalid",
                                            roomID: "!r:hs.invalid", accessToken: "erfunden") { request in
                (Data(), try reply(request, status: 500))
            }
        }
    }

    @Test func aTransportFailureReachesTheCaller() async {
        struct Broken: Error {}
        await #expect(throws: Broken.self) {
            try await BridgeMuteFetch.fetch(homeserver: "https://hs.invalid", userID: "@ich:hs.invalid",
                                            roomID: "!r:hs.invalid", accessToken: "erfunden") { _ in throw Broken() }
        }
    }

    @Test func theIndexKeepsTheServiceMuteThroughAFetchAndTheStore() throws {
        var known = index(["!r": .dm, "!weg": .dm])
        known.setServiceMute(BridgeMuteState(mutedUntil: -1), for: "!r")
        known.setServiceMute(BridgeMuteState(mutedUntil: 1_800_000_000_000), for: "!weg")

        known.merge(index(["!r": .dm]), asked: ["!r"])
        #expect(known.serviceMute(of: "!r") == BridgeMuteState(mutedUntil: -1))
        #expect(known.serviceMute(of: "!weg") == nil)

        let data = try JSONEncoder().encode(known)
        #expect(try JSONDecoder().decode(BridgeRoomIndex.self, from: data).serviceMute(of: "!r") == BridgeMuteState(mutedUntil: -1))
    }

    @Test func onePassReadsOnlyABatchAndThenWaits() {
        var schedule = BridgeMuteSchedule()
        let start = ContinuousClock.now
        let rooms = (0..<30).map { "!r\($0)" }
        let first = schedule.due(rooms, at: start)
        #expect(first.count == BridgeMuteSchedule.batch)
        #expect(first == Array(rooms.prefix(BridgeMuteSchedule.batch)))

        for room in first { schedule.read(room, at: start) }
        #expect(schedule.due(rooms, at: start) == Array(rooms.dropFirst(BridgeMuteSchedule.batch).prefix(BridgeMuteSchedule.batch)))
        #expect(schedule.due(rooms, at: start + BridgeMuteSchedule.spacing) == Array(rooms.prefix(BridgeMuteSchedule.batch)))
    }

    @Test func theAppsOwnOrderWaitsBeforeTheNextRead() {
        var schedule = BridgeMuteSchedule()
        let start = ContinuousClock.now
        schedule.read("!r", at: start)
        #expect(schedule.due(["!r"], at: start).isEmpty)
        #expect(schedule.due(["!r"], at: start + BridgeMuteSchedule.spacing) == ["!r"])
    }
}

@Suite struct BridgeRoomIndexTests {
    @Test func aRoomAskedForIsSettledEvenIfTheAnswerLeftItOut() {
        var known = BridgeRoomIndex()
        known.merge(index(["!a": .dm]), asked: ["!a", "!fehlt"])
        #expect(known.knows("!fehlt"))
        #expect(known.type(of: "!fehlt") == nil)
    }

    @Test func aRoomMissingFromAnAnswerKeepsItsType() {
        var known = index(["!a": .dm, "!b": .unspecified])
        known.merge(index(["!b": .groupDM]), asked: ["!a", "!b"])
        #expect(known.type(of: "!a") == .dm)
        #expect(known.type(of: "!b") == .groupDM)
    }

    @Test func aRoomTheServerNowDescribesDifferentlyFollowsTheServer() {
        var known = index(["!a": nil, "!b": .dm])
        known.merge(index(["!a": .dm, "!b": nil]), asked: ["!a", "!b"])
        #expect(known.type(of: "!a") == .dm)
        #expect(known.type(of: "!b") == nil)
        #expect(known.knows("!b"))
    }

    @Test func aRoomNoLongerHereIsForgotten() {
        var known = index(["!weg": .dm])
        known.merge(index(["!a": .dm]), asked: ["!a"])
        #expect(!known.knows("!weg"))
    }

    @Test func theStoredIndexHoldsIDsAndTypesOnly() throws {
        let fetched = try decoded(["!r": room(bridge(#"{"com.beeper.room_type.v2": "group_dm"}"#)), "!s": room()])
        let data = try JSONEncoder().encode(fetched)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("Erfunden") && !text.contains("whatsapp"))
        #expect(try JSONDecoder().decode(BridgeRoomIndex.self, from: data) == fetched)
    }
}

@Suite struct BridgeRoomScheduleTests {
    private let start = ContinuousClock.now

    @Test func theFirstFetchIsDueAtOnce() {
        #expect(BridgeRoomSchedule().wait(roomsUnknown: false, at: start) == .zero)
    }

    @Test func aRoomMarkedAsLookedAtCausesNoNewFetch() throws {
        var known = BridgeRoomIndex()
        var schedule = BridgeRoomSchedule()
        schedule.started(at: start)
        known.merge(try decoded(["!matrix": room()]), asked: ["!matrix", "!fehlt"])
        schedule.finished(succeeded: true)
        let unknown = ["!matrix", "!fehlt"].contains { !known.knows($0) }
        #expect(!unknown)
        #expect(schedule.wait(roomsUnknown: unknown, at: start + .seconds(3600)) == nil)
    }

    @Test func aNewRoomFetchesAtMostOnceAMinute() {
        var schedule = BridgeRoomSchedule()
        schedule.started(at: start)
        schedule.finished(succeeded: true)
        #expect(schedule.wait(roomsUnknown: true, at: start + .seconds(10)) == .seconds(50))
        #expect(schedule.wait(roomsUnknown: true, at: start + .seconds(61)) == .zero)
    }

    @Test func aFailingServerWaitsLongerEachTimeUpToAnHour() {
        var schedule = BridgeRoomSchedule()
        var waits: [Duration?] = []
        for _ in 0..<8 {
            schedule.started(at: start)
            schedule.finished(succeeded: false)
            waits.append(schedule.wait(roomsUnknown: false, at: start))
        }
        #expect(waits == [120, 240, 480, 960, 1920, 3600, 3600, 3600].map { .seconds($0) })
    }

    @Test func aFetchThatWorksEndsTheWaiting() {
        var schedule = BridgeRoomSchedule()
        schedule.started(at: start)
        schedule.finished(succeeded: false)
        schedule.started(at: start)
        schedule.finished(succeeded: true)
        #expect(schedule.wait(roomsUnknown: false, at: start) == nil)
        #expect(schedule.wait(roomsUnknown: true, at: start) == .seconds(60))
    }
}

/// An answer the test hands over when it is ready, so that a fetch can be caught halfway.
private final class HeldAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    private let held: AsyncStream<Void>
    private let release: AsyncStream<Void>.Continuation

    init() { (held, release) = AsyncStream.makeStream() }

    var requestCount: Int { lock.withLock { requests } }

    func letGo() { release.finish() }

    func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { requests += 1 }
        for await _ in held {}
        let data = answer(["!r": room(bridge(#"{"com.beeper.room_type.v2": "dm"}"#)), "!matrix": room()])
        return (data, try reply(request, status: 200))
    }
}

@MainActor
@Suite struct BridgeRoomStorageTests {
    private static let key = "messingno.bridgeRooms.v1"
    private let suite = Testsuite.name("bridgerooms")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-bridgerooms-\(UUID().uuidString)")

    private func inbox(_ defaults: UserDefaults) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session), dataDirectory: directory, defaults: defaults,
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func room(_ id: String, invite: Bool = false) -> RoomSummary {
        RoomSummary(id: id, name: "Raum", network: .signal, preview: "", isInvite: invite)
    }

    @Test func signingOutRemovesTheIndex() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        defaults.set(try JSONEncoder().encode(index(["!r": .dm])), forKey: Self.key)
        let inbox = try inbox(defaults)
        await inbox.logout()
        #expect(defaults.data(forKey: Self.key) == nil)
    }

    @Test func aFetchIsStoredAndNotRepeated() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let answer = HeldAnswer()
        inbox.bridgeFetchTransport = answer.transport
        inbox.show([room("!r"), room("!matrix"), room("!fehlt")])
        inbox.fetchBridgeRoomsIfDue()
        await waitUntil { answer.requestCount == 1 }
        inbox.fetchBridgeRoomsIfDue() // a second refresh while the first fetch runs
        answer.letGo()
        await waitUntil { defaults.data(forKey: Self.key) != nil }

        let data = try #require(defaults.data(forKey: Self.key))
        let stored = try JSONDecoder().decode(BridgeRoomIndex.self, from: data)
        #expect(stored.type(of: "!r") == .dm)
        #expect(stored.knows("!matrix") && stored.knows("!fehlt"))
        inbox.show([room("!r"), room("!matrix"), room("!fehlt")])
        inbox.fetchBridgeRoomsIfDue()
        try await Task.sleep(for: .milliseconds(50))
        #expect(answer.requestCount == 1)
        await inbox.logout()
    }

    @Test func anInviteCallsForNoFetchAfterTheFirst() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let answer = HeldAnswer()
        answer.letGo()
        inbox.bridgeFetchTransport = answer.transport
        inbox.show([room("!r")])
        inbox.fetchBridgeRoomsIfDue()
        await waitUntil { defaults.data(forKey: Self.key) != nil }
        inbox.show([room("!r"), room("!neu", invite: true)])
        inbox.fetchBridgeRoomsIfDue()
        try await Task.sleep(for: .milliseconds(50))
        #expect(answer.requestCount == 1)
        await inbox.logout()
    }

    @Test func aFetchAnsweredAfterTheSignOutLeavesNothingBehind() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let answer = HeldAnswer()
        inbox.bridgeFetchTransport = answer.transport
        inbox.show([room("!r")])
        inbox.fetchBridgeRoomsIfDue()
        await waitUntil { answer.requestCount == 1 }
        await inbox.logout()
        answer.letGo()
        try await Task.sleep(for: .milliseconds(50))
        #expect(defaults.data(forKey: Self.key) == nil)
    }
}
