import Foundation
import Testing
@testable import MNMatrix

private let hallo = LastMessage(date: Date(timeIntervalSince1970: 1000), preview: "Hallo", sender: "Kontakt", isOwn: false)

private func marker(_ latest: Date? = nil, unread: Int = 0) -> LastMessageMarker {
    LastMessageMarker(latest.map(LatestFact.nonMessage) ?? .none, unread: unread)
}

/// Stands in for the look-up through a timeline, and counts what runs at the same time.
private actor FakeLookUps {
    private(set) var calls: [String] = []
    private var running = 0
    private(set) var peak = 0
    var answer: LastMessageOutcome = .found(hallo)

    func set(_ outcome: LastMessageOutcome) { answer = outcome }

    func run(_ id: String) async -> LastMessageOutcome {
        calls.append(id)
        running += 1
        peak = max(peak, running)
        try? await Task.sleep(for: .milliseconds(5))
        running -= 1
        return answer
    }
}

@MainActor private func drained(_ resolver: LastMessageResolver<String>) async {
    await withCheckedContinuation { continuation in
        var done = false
        resolver.onChange = {
            guard !done else { return }
            done = true
            continuation.resume()
        }
    }
}

private func candidates(_ count: Int, marker: LastMessageMarker = marker()) -> [LastMessageResolver<String>.Candidate] {
    (0..<count).map { .init(id: "r\($0)", marker: marker, source: "r\($0)") }
}

/// `#expect` cannot hold a mutating call.
private final class Runs {
    private var runs = LastMessageRuns()
    func isDue(_ id: String, _ marker: LastMessageMarker) -> Bool { runs.isDue(id, marker) }
    func finished(_ id: String, failed: Bool) { runs.finished(id, failed: failed) }
    func retryFailed() -> Bool { runs.retryFailed() }
}

@Suite struct LastMessageRunsTests {
    @Test func aRoomWithoutMessageIsNotPagedAgainWithoutANewEvent() {
        let runs = Runs()
        #expect(runs.isDue("r", marker()))
        runs.finished("r", failed: false)
        for _ in 0..<5 { #expect(!runs.isDue("r", marker())) }
    }

    @Test func aNewEventCallsForOneMoreRun() {
        let join = Date(timeIntervalSince1970: 5)
        let runs = Runs()
        #expect(runs.isDue("r", marker()))
        #expect(runs.isDue("r", marker(join)))
        #expect(!runs.isDue("r", marker(join)))
    }

    @Test func aMessageStampedEarlierThanTheOneBeforeCallsForALook() {
        func gelistet(_ sekunden: TimeInterval) -> LastMessageMarker {
            LastMessageMarker(.message(LastMessage(date: Date(timeIntervalSince1970: sekunden), preview: "x", sender: nil,
                                                   isOwn: true)), unread: 0)
        }
        let runs = Runs()
        _ = runs.isDue("r", gelistet(100))
        runs.finished("r", failed: false)
        #expect(!runs.isDue("r", gelistet(120))) // a newer message in order needs no look: the row shows it
        #expect(runs.isDue("r", gelistet(90))) // a bridge stamped the next one earlier: look again
        // A lookup still ahead of the *new* SDK message would otherwise keep showing the old text.
        var mitVorschau = LastMessageRuns()
        _ = mitVorschau.isDue("r", gelistet(100))
        let voraus = Date(timeIntervalSince1970: 160)
        let neu = mitVorschau.isDue("r", gelistet(120), gefunden: voraus)
        let gleich = mitVorschau.isDue("r", gelistet(120), gefunden: voraus)
        let aufgeholt = mitVorschau.isDue("r", gelistet(161), gefunden: voraus)
        #expect(neu && !gleich && !aufgeholt)
    }

    @Test func aMessageTheRoomListHidesShowsInTheCount() {
        let runs = Runs()
        #expect(runs.isDue("r", marker(unread: 1)))
        #expect(runs.isDue("r", marker(unread: 2)))
        #expect(!runs.isDue("r", marker(unread: 2)))
    }

    @Test func readingElsewhereIsNoEvent() {
        let runs = Runs()
        #expect(runs.isDue("r", marker(unread: 4)))
        #expect(!runs.isDue("r", marker(unread: 0)))
        #expect(runs.isDue("r", marker(unread: 1)))
    }

    @Test func aFailedRunRepeatsAFewTimes() {
        let runs = Runs()
        for _ in 1..<LastMessageRuns.attempts {
            #expect(runs.isDue("r", marker()))
            runs.finished("r", failed: true)
        }
        #expect(runs.isDue("r", marker()))
        runs.finished("r", failed: true)
        #expect(!runs.isDue("r", marker()))
    }

    @Test func aCountThatRisesBehindTheSameMessageCallsForARun() {
        let listed = LatestFact.message(hallo)
        let runs = Runs()
        #expect(!runs.isDue("r", LastMessageMarker(listed, unread: 1)))
        #expect(!runs.isDue("r", LastMessageMarker(listed, unread: 1)))
        #expect(runs.isDue("r", LastMessageMarker(listed, unread: 2)))
    }

    @Test func aRoomWithAListedMessageGetsAFirstLookOnlyWhenTheServerKnowsMore() {
        let runs = Runs()
        #expect(!runs.isDue("a", LastMessageMarker(.message(hallo), unread: 1)))
        #expect(runs.isDue("b", LastMessageMarker(.message(hallo), unread: 40, behind: true)))
    }

    @Test func aCountThatFellIsKnownWhenItRisesAgain() {
        let listed = LatestFact.message(hallo)
        let runs = Runs()
        #expect(runs.isDue("r", LastMessageMarker(listed, unread: 40, behind: true)))
        #expect(!runs.isDue("r", LastMessageMarker(listed, unread: 0)))
        #expect(runs.isDue("r", LastMessageMarker(listed, unread: 1)))
    }

    @Test func aMessageThatMovedBeforeTheCountRoseDoesNotHideTheRise() {
        var newer = hallo
        newer.date = Date(timeIntervalSince1970: 2000)
        let runs = Runs()
        #expect(!runs.isDue("r", LastMessageMarker(.message(hallo), unread: 0)))
        #expect(!runs.isDue("r", LastMessageMarker(.message(newer), unread: 0)))
        #expect(runs.isDue("r", LastMessageMarker(.message(newer), unread: 1)))
    }

    @Test func roomsThatFailedGetANewTryWhenTheSyncIsBack() {
        let runs = Runs()
        for _ in 0..<LastMessageRuns.attempts {
            #expect(runs.isDue("r", marker()))
            runs.finished("r", failed: true)
        }
        #expect(!runs.isDue("r", marker()))
        #expect(runs.retryFailed())
        #expect(runs.isDue("r", marker()))
        runs.finished("r", failed: false)
        #expect(!runs.isDue("r", marker()))
        #expect(!runs.retryFailed())
    }

    @Test func aFailedLookAtARoomWithAListedMessageRepeats() {
        let listed = LatestFact.message(hallo)
        let runs = Runs()
        #expect(!runs.isDue("r", LastMessageMarker(listed, unread: 1)))
        #expect(runs.isDue("r", LastMessageMarker(listed, unread: 2)))
        runs.finished("r", failed: true)
        #expect(runs.isDue("r", LastMessageMarker(listed, unread: 2)))
    }

    @Test func aCountThatRisesWithTheMessageCallsForNone() {
        var newer = hallo
        newer.date = Date(timeIntervalSince1970: 2000)
        let runs = Runs()
        #expect(!runs.isDue("r", LastMessageMarker(.message(hallo), unread: 1)))
        #expect(!runs.isDue("r", LastMessageMarker(.message(newer), unread: 2)))
    }

    @Test func aMarkerSeesNoEventInATimeOfAnInvite() {
        // The time of an invite is the time of the sync, it says nothing about the room.
        #expect(LastMessageMarker(.invite(Date(timeIntervalSince1970: 9)), unread: 0) == marker())
    }
}

@Suite struct LatestFactTests {
    private var newer: LastMessage {
        var message = hallo
        message.date = Date(timeIntervalSince1970: 2000)
        return message
    }

    @Test func aFoundMessageFillsARoomListWithoutMessage() {
        #expect(LatestFact.none.completed(by: hallo) == .message(hallo))
        #expect(LatestFact.nonMessage(.now).completed(by: hallo) == .message(hallo))
    }

    @Test func theRoomListWinsWithTheSameOrANewerMessage() {
        #expect(LatestFact.message(hallo).completed(by: hallo) == .message(hallo))
        #expect(LatestFact.message(newer).completed(by: hallo) == .message(newer))
    }

    @Test func aNewerFoundMessageReplacesAnOldListedOne() {
        #expect(LatestFact.message(hallo).completed(by: newer) == .message(newer))
        #expect(LatestFact.message(hallo).isDisplaced(by: .message(newer)))
    }

    @Test func noOwnMessageIsDisplacedAndNoEmptyListEither() {
        var own = newer
        own.isOwn = true
        #expect(!LatestFact.message(hallo).isDisplaced(by: .message(own)))
        #expect(!LatestFact.none.isDisplaced(by: .message(newer)))
        #expect(!LatestFact.message(hallo).isDisplaced(by: .message(hallo)))
    }

    @Test func aMessageBehindAJoinIsDisplacedOnlyWhenItCameLater() {
        let join = Date(timeIntervalSince1970: 1500)
        #expect(LatestFact.nonMessage(join).isDisplaced(by: .message(newer)))
        #expect(!LatestFact.nonMessage(join).isDisplaced(by: .message(hallo)))
    }

    private func room(unread: Int, onServer: Int, statusFeed: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: "r", name: "Raum", network: .whatsapp, preview: "")
        room.unread = unread
        room.unreadOnServer = onServer
        room.isStatusFeed = statusFeed
        return room
    }

    private func counted(_ room: RoomSummary, _ listed: LatestFact, _ latest: LatestFact) -> Int {
        var room = room
        room.countDisplacedMessage(listed: listed, latest: latest)
        return room.unread
    }

    @Test func aDisplacedMessageCountsAsUnread() {
        #expect(counted(room(unread: 0, onServer: 1), .message(hallo), .message(newer)) == 1)
    }

    @Test func aChatReadElsewhereStaysRead() {
        #expect(counted(room(unread: 0, onServer: 0), .message(hallo), .message(newer)) == 0)
    }

    @Test func theCountOfTheSDKStays() {
        #expect(counted(room(unread: 3, onServer: 5), .message(hallo), .message(newer)) == 3)
    }

    @Test func aStatusFeedNeverGetsABadge() {
        #expect(counted(room(unread: 0, onServer: 1, statusFeed: true), .message(hallo), .message(newer)) == 0)
    }
}

@Suite struct LastMessageEventsTests {
    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    @Test func editsAndReactionsAreNoMessagesOfTheirOwn() throws {
        let page = try LastMessageEvents.decode(json(["end": "t2", "chunk": [
            ["event_id": "$edit", "origin_server_ts": 1, "content": ["m.relates_to": ["rel_type": "m.replace", "event_id": "$a"]]],
            ["event_id": "$reaction", "origin_server_ts": 2, "content": ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$a"]]],
            ["event_id": "$reply", "origin_server_ts": 3, "content": ["m.relates_to": ["m.in_reply_to": ["event_id": "$a"]]]],
            ["event_id": "$thread", "origin_server_ts": 4, "content": ["m.relates_to": ["rel_type": "m.thread", "event_id": "$a"]]],
            ["event_id": "$a", "origin_server_ts": 5, "content": ["body": "x"]],
        ]]))
        #expect(page.eventIDs == ["$reply", "$thread", "$a"])
        #expect(page.end == "t2")
    }

    @Test func redactedEventsAreNotPageMessages() throws {
        let page = try LastMessageEvents.decode(json(["chunk": [
            ["event_id": "$gone", "origin_server_ts": 1, "content": ["body": "gelöscht"],
             "unsigned": ["redacted_because": ["type": "m.room.redaction"]]],
            ["event_id": "$a", "origin_server_ts": 2, "content": ["body": "x"]],
        ]]))
        #expect(page.eventIDs == ["$a"])
    }

    @Test func thePageKeepsTimeSenderAndEncryptionOfEveryEvent() throws {
        // Without these the newest message would lose its place when the SDK cannot build a timeline for it.
        let page = try LastMessageEvents.decode(json(["chunk": [
            ["event_id": "$secret", "type": "m.room.encrypted", "sender": "@a:mn.test", "origin_server_ts": 2_000],
            ["event_id": "$a", "type": "m.room.message", "sender": "@b:mn.test", "origin_server_ts": 1_000],
        ]]))
        #expect(page.events == [
            LastMessagePage.Event(id: "$secret", isEncrypted: true, date: Date(timeIntervalSince1970: 2), sender: "@a:mn.test"),
            LastMessagePage.Event(id: "$a", isEncrypted: false, date: Date(timeIntervalSince1970: 1), sender: "@b:mn.test"),
        ])
    }

    @Test func theSingleEventCheckSeesTheRedaction() throws {
        let redacted = try json(["event_id": "$gone", "content": [:],
                                 "unsigned": ["redacted_because": ["type": "m.room.redaction"]]])
        #expect(LastMessageEvents.eventState(redacted, status: 200) == .redacted)
        #expect(LastMessageEvents.eventState(try json(["event_id": "$a", "content": ["body": "x"]]), status: 200) == .available)
        #expect(LastMessageEvents.eventState(Data(), status: 404) == .missing)
        let request = try LastMessageEvents.eventRequest(homeserver: "https://mn.test/", roomID: "!a b:mn.test",
                                                         eventID: "$x/y", accessToken: "t")
        let url = try #require(request.url?.absoluteString)
        #expect(url.hasPrefix("https://mn.test/_matrix/client/v3/rooms/%21a%20b%3Amn.test/event/%24x%2Fy"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func namesOfTheSendersComeFromTheState() throws {
        let page = try LastMessageEvents.decode(json(["chunk": [], "state": [
            ["type": "m.room.member", "state_key": "@a:mn.test", "content": ["displayname": "Anna (WA)"]],
            ["type": "m.room.member", "state_key": "@b:mn.test", "content": ["displayname": ""]],
            ["type": "m.room.member", "state_key": "@c:mn.test", "content": ["membership": "join"]],
            ["type": "m.room.name", "state_key": "", "content": ["displayname": "kein Mitglied"]],
        ]]))
        #expect(page.names == ["@a:mn.test": "Anna (WA)"])
    }

    @Test func thePageOfARoomWithoutMessagesEnds() throws {
        let page = try LastMessageEvents.decode(json(["chunk": []]))
        #expect(page.events.isEmpty)
        #expect(page.end == nil)
    }

    @Test func aBrokenAnswerIsAFailure() {
        #expect(throws: LastMessageEvents.Failure.self) { try LastMessageEvents.decode(Data("[]".utf8)) }
    }

    @Test func theRequestAsksBackwardsForMessagesOnly() throws {
        let request = try LastMessageEvents.request(homeserver: "https://mn.test/", roomID: "!a b:mn.test", accessToken: "t", from: "s+1")
        let url = try #require(request.url?.absoluteString)
        #expect(url.hasPrefix("https://mn.test/_matrix/client/v3/rooms/%21a%20b%3Amn.test/messages?"))
        #expect(url.contains("dir=b") && url.contains("from=s%2B1"))
        let filter = try #require(URLComponents(string: url)?.queryItems?.first { $0.name == "filter" }?.value)
        #expect(filter.contains("m.room.encrypted") && !filter.contains("m.room.member") && filter.contains("lazy_load_members"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aServerErrorIsAFailure() async {
        await #expect(throws: LastMessageEvents.Failure.self) {
            try await LastMessageEvents.fetch(homeserver: "https://mn.test", roomID: "!a", accessToken: "t", from: nil) { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
}

/// The page alone must be able to keep the newest message's place when the SDK cannot build a timeline for it.
@Suite struct LastMessageFallbackTests {
    private let page = LastMessagePage(
        events: [LastMessagePage.Event(id: "$secret", isEncrypted: true, date: Date(timeIntervalSince1970: 2_000), sender: "@a:mn.test")],
        end: nil, names: ["@a:mn.test": "Anna (WA)"])

    @Test func anEncryptedEventKeepsItsTimeSenderAndKeyNotice() {
        let found = LastMessageLookUp.fallback(for: page.events[0], page: page, ownUserID: "@ich:mn.test")
        #expect(found?.date == Date(timeIntervalSince1970: 2_000))
        #expect(found?.keyFailure == .unknown)
        #expect(found?.eventID == "$secret")
        #expect(found?.sender == "Anna")
        #expect(found?.preview.isEmpty == true)
        // As the inbox row reads it: the key notice, never nothing and never an older message.
        var room = RoomSummary(id: "!r", name: "Raum", network: .instagram, preview: found?.preview ?? "",
                               lastSender: found?.sender, timestamp: found?.date, keyFailure: found?.keyFailure)
        room.apply(RoomClassifier.classify(RoomFacts(homeserver: "mn.test", name: "Raum", topic: nil, isInvite: false,
                                                    isDirectFlag: true, inviter: nil, heroes: ["@a:mn.test"], serviceMembers: [],
                                                    joinedMembers: 2, memberEstimate: 2, canSend: true, bridgeType: .dm,
                                                    latest: .message(found!))))
        #expect(room.section == .active)
        #expect(room.previewLine.hasPrefix("🔒"))
    }

    @Test func aPlainEventIsRetriedInsteadOfCached() {
        // A plain read failure is transient (SDK or network): no neutral line may freeze in the room list.
        let event = LastMessagePage.Event(id: "$a", date: Date(timeIntervalSince1970: 1_000), sender: "@b:mn.test")
        #expect(LastMessageLookUp.fallback(for: event, page: page, ownUserID: "@ich:mn.test") == nil)
        #expect(!LastMessageLookUp.bridgeBotNotice(event, page: page, ownUserID: "@ich:mn.test"))
    }

    @Test func anEncryptedEventWithoutTimeInventsNone() {
        var event = page.events[0]
        event.date = nil
        #expect(LastMessageLookUp.fallback(for: event, page: page, ownUserID: "@ich:mn.test") == nil,
                "ohne origin_server_ts wird keine Zeit erfunden")
        // The event is not lost: decode keeps it for the timeline read.
        #expect(page.events[0].id == "$secret")
    }

    @Test func aBridgeBotsPlainNoticeIsNoMessageButItsEncryptedRelayIs() {
        let event = LastMessagePage.Event(id: "$broadcast", date: Date(timeIntervalSince1970: 1_000), sender: "@instagrambot:mn.test")
        let botPage = LastMessagePage(events: [event], end: nil, names: ["@instagrambot:mn.test": "Instagram bridge bot"])
        #expect(LastMessageLookUp.fallback(for: event, page: botPage, ownUserID: "@ich:mn.test") == nil)
        var encrypted = event
        encrypted.isEncrypted = true
        let relayed = LastMessageLookUp.fallback(for: encrypted, page: botPage, ownUserID: "@ich:mn.test")
        #expect(relayed?.keyFailure == .unknown)
        #expect(relayed?.sender == nil)
    }
}

@MainActor @Suite struct LastMessageResolverTests {
    @Test func aConfirmedReplyOutrunsAnUnchangedInboxMarker() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        let reply = LastMessage(date: hallo.date.addingTimeInterval(1), preview: "Antwort", sender: "Du", isOwn: true)
        await fake.set(.found(reply))
        resolver.look(at: candidates(1, marker: LastMessageMarker(.message(hallo), unread: 0)))
        resolver.lookAgain("r0")
        await drained(resolver)
        #expect(LatestFact.message(hallo).completed(by: resolver.found["r0"]) == .message(reply))
    }

    @Test func atMostThreeRoomsRunAtATimeAndEachOnce() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(40))
        await drained(resolver)
        while resolver.found.count < 40 { await drained(resolver) }
        #expect(await fake.peak == 3)
        #expect(await fake.calls.sorted() == (0..<40).map { "r\($0)" }.sorted())
    }

    /// Review 16.11.2026: hundreds of start checks must not hold up a look a row needs.
    @Test func derStartabgleichWartetHinterEinemNoetigenBlick() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        let abgleich = LastMessageMarker(.message(hallo), unread: 0, startabgleich: true)
        resolver.look(at: candidates(6, marker: abgleich))
        resolver.look(at: [.init(id: "noetig", marker: marker(), source: "noetig")])
        while resolver.found.count < 7 { await drained(resolver) }
        let calls = await fake.calls
        #expect(calls.firstIndex(of: "noetig") == 3) // right after the three that already ran
    }

    /// Start of build 1789 (16.11.2026): every report re-sorts and publishes the whole list. A pass of start checks
    /// that finds nothing newer reports once, at its end, however long it takes.
    @Test func einAbgleichOhneAenderungMeldetNurAmEnde() async {
        let fake = FakeLookUps()
        await fake.set(.nothing)
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        var meldungen = 0
        let abgleich = LastMessageMarker(.message(hallo), unread: 0, startabgleich: true)
        await withCheckedContinuation { (fertig: CheckedContinuation<Void, Never>) in
            resolver.onChange = {
                meldungen += 1
                if meldungen == 1 { fertig.resume() } // an early report fails below, never resumes twice
            }
            resolver.look(at: candidates(400, marker: abgleich))
        }
        #expect(await fake.calls.count == 400)
        #expect(meldungen == 1)
    }

    /// A room waiting for its start check whose row now needs a look does not wait behind the other start checks.
    @Test func einWartenderAbgleichRuecktVorWennDieZeileEinenBlickBraucht() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        let abgleich = LastMessageMarker(.message(hallo), unread: 0, startabgleich: true)
        resolver.look(at: candidates(6, marker: abgleich))
        let hinten = LastMessageMarker(.message(hallo), unread: 3, behind: true, startabgleich: true)
        resolver.look(at: [.init(id: "r5", marker: hinten, source: "r5")])
        while resolver.found.count < 6 { await drained(resolver) }
        let calls = await fake.calls
        #expect(calls.firstIndex(of: "r5") == 3)
        #expect(calls.count == 6)
        // The same marker again asks for no second look.
        resolver.look(at: [.init(id: "r5", marker: hinten, source: "r5")])
        #expect(await fake.calls.count == 6)
    }

    @Test func aSecondPassWithoutNewEventsLooksAtNothing() async {
        let fake = FakeLookUps()
        await fake.set(.nothing)
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(5))
        await drained(resolver)
        resolver.look(at: candidates(5))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await fake.calls.count == 5)
        #expect(resolver.found.isEmpty)
    }

    @Test func aNewEventIsLookedAtAgainAndCanBringAMessage() async {
        let fake = FakeLookUps()
        await fake.set(.nothing)
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(1))
        await drained(resolver)
        await fake.set(.found(hallo))
        resolver.look(at: candidates(1, marker: marker(unread: 1)))
        await drained(resolver)
        #expect(await fake.calls == ["r0", "r0"])
        #expect(resolver.found["r0"] == hallo)
    }

    @Test func aRoomUnderWayIsNotStartedTwice() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(1))
        resolver.look(at: candidates(1))
        await drained(resolver)
        #expect(await fake.calls.count == 1)
    }

    @Test func aFailedRoomComesBackWithTheNextUpdate() async {
        let fake = FakeLookUps()
        await fake.set(.failed)
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(1))
        await drained(resolver)
        await fake.set(.found(hallo))
        resolver.look(at: candidates(1))
        await drained(resolver)
        #expect(resolver.found["r0"] == hallo)
    }

    @Test func nothingFoundAfterAnEarlierMessageForgetsIt() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(1))
        await drained(resolver)
        await fake.set(.nothing)
        resolver.look(at: candidates(1, marker: marker(unread: 1)))
        await drained(resolver)
        #expect(resolver.found.isEmpty)
    }

    @Test func theSyncComingBackAsksAgainForWhatFailed() async {
        let fake = FakeLookUps()
        await fake.set(.failed)
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        for _ in 0..<LastMessageRuns.attempts {
            resolver.look(at: candidates(1))
            await drained(resolver)
        }
        await fake.set(.found(hallo))
        resolver.look(at: candidates(1))
        var asked = false
        resolver.onChange = { asked = true }
        resolver.retryFailed()
        #expect(asked)
        resolver.look(at: candidates(1))
        await drained(resolver)
        #expect(resolver.found["r0"] == hallo)
    }

    @Test func aResultFromBeforeASignOutIsDropped() async {
        let fake = FakeLookUps()
        let resolver = LastMessageResolver<String> { await fake.run($0) }
        resolver.look(at: candidates(3))
        resolver.reset()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(resolver.found.isEmpty)
    }
}

/// Report 16.11.2026: a chat row kept Friday's message after today's. Every room's first look of a session checks the
/// room list's stored last message against the server, and one page ends it when nothing is newer.
@Suite struct StartabgleichTests {
    private let heute = Date(timeIntervalSince1970: 2_000)

    private func seite(_ datum: Date?, reaktion: Bool = false) -> LastMessagePage {
        let reaktionsereignis = reaktion ? Reaktionsereignis(
            contentJSON: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m","key":"👍"}}"#,
            eventID: "$r", sender: "@kontakt:mn.test", timestamp: 3_000_000) : nil
        return LastMessagePage(events: [LastMessagePage.Event(id: "$m", date: datum, sender: "@kontakt:mn.test")],
                               end: nil, neuesteReaktion: reaktionsereignis)
    }

    @Test func derErsteBlickDerSitzungPrueftAuchEinenRaumMitNachricht() {
        let runs = Runs()
        let gelistet = LastMessageMarker(.message(hallo), unread: 0, startabgleich: true)
        #expect(gelistet.gelistet?.date == hallo.date)
        #expect(runs.isDue("r", gelistet))
        // Once per session: the same message asks for no second look.
        #expect(!runs.isDue("r", LastMessageMarker(.message(hallo), unread: 0, startabgleich: true)))
    }

    @Test func eineNachrichtOhneSchluesselBrauchtDenVollenBlick() {
        var ohneSchluessel = hallo
        ohneSchluessel.keyFailure = .unknown
        #expect(LastMessageMarker(.message(ohneSchluessel), unread: 0, startabgleich: true).gelistet == nil)
        #expect(LastMessageMarker(.nonMessage(heute), unread: 0, startabgleich: true).gelistet == nil)
    }

    @Test func nichtsNeueresAmServerBeendetDenBlickNachEinerSeite() {
        #expect(LastMessageLookUp.listeIstAktuell(seite(hallo.date), bekannt: hallo.date))
        #expect(LastMessageLookUp.listeIstAktuell(LastMessagePage(events: [], end: nil), bekannt: hallo.date))
        // An empty first page with more behind it may hide the newer message behind dropped edits.
        #expect(!LastMessageLookUp.listeIstAktuell(LastMessagePage(events: [], end: "t2"), bekannt: hallo.date))
    }

    @Test func eineNeuereNachrichtAmServerVerlangtDasNachlesen() {
        // The row named Friday, the server has today's message: the full look reads it.
        #expect(!LastMessageLookUp.listeIstAktuell(seite(heute), bekannt: hallo.date))
        #expect(!LastMessageLookUp.listeIstAktuell(seite(nil), bekannt: hallo.date))
        #expect(!LastMessageLookUp.listeIstAktuell(seite(hallo.date, reaktion: true), bekannt: hallo.date))
        #expect(!LastMessageLookUp.listeIstAktuell(seite(hallo.date), bekannt: nil))
    }

    /// What the look finds newer replaces the room list's stored message; the row derives from it.
    @Test func dieGefundeneNeuereNachrichtErsetztDieGespeicherte() {
        let heutige = LastMessage(date: heute, preview: "Guten Morgen", sender: "Du", isOwn: true)
        guard case .message(let gezeigt) = LatestFact.message(hallo).completed(by: heutige) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(gezeigt.preview == "Guten Morgen")
        #expect(gezeigt.date == heute)
        #expect(gezeigt.isOwn)
    }
}
