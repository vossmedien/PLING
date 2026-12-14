import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private typealias Rule = PushRuleSync.Rule

/// Answers like the homeserver: keeps rules per kind and logs what it was asked.
final class FakeRuleServer: @unchecked Sendable {
    private let lock = NSLock()
    /// The account's push rules as objects, because the reaction rule is judged by its content, not only its id.
    /// The global reaction rule is part of an account that has run this build once; it is not a room rule and stays
    /// through a reset. Tests that judge the room rules start from that state.
    private var rules: [String: [[String: Any]]] = [
        "override": [["rule_id": ".m.rule.master"], FakeRuleServer.testReactionRule],
        "underride": [["rule_id": ".m.rule.message"]],
        "room": [],
    ]
    static let testUser = "@ich:hs.invalid"
    static var testReactionRule: [String: Any] {
        var rule = PushRuleSync.reactionRule(userID: testUser)
        rule["rule_id"] = PushRuleSync.reactionsRuleID
        rule["enabled"] = true
        return rule
    }
    private var requests: [String] = []
    private var answers: [Int] = []
    /// Status for every further write, nil to work normally.
    var writeStatus: Int?
    var readStatus = 200

    func seed(_ kind: String, _ id: String) { lock.withLock { rules[kind, default: []].append(["rule_id": id]) } }
    /// Replaces the rules of one kind, for a mismatched or disabled reaction rule.
    func replace(_ kind: String, with values: [[String: Any]]) { lock.withLock { rules[kind] = values } }
    /// One status per coming write, before `writeStatus` applies.
    func queue(_ statuses: Int...) { lock.withLock { answers += statuses } }
    var log: [String] { lock.withLock { requests } }
    var writes: [String] { log.filter { !$0.hasPrefix("GET") } }
    func ids(_ kind: String) -> [String] {
        lock.withLock { (rules[kind] ?? []).compactMap { $0["rule_id"] as? String } }
    }

    func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let method = request.httpMethod ?? "GET"
        return lock.withLock {
            requests.append("\(method) \(url.path)")
            func reply(_ status: Int, _ body: Data = Data("{}".utf8)) -> (Data, URLResponse) {
                (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            guard method != "GET" else {
                guard readStatus == 200 else { return reply(readStatus) }
                return reply(200, try! JSONSerialization.data(withJSONObject: ["global": rules]))
            }
            if !answers.isEmpty {
                let status = answers.removeFirst()
                if status != 200 { return reply(status, Data(#"{"retry_after_ms":1}"#.utf8)) }
            } else if let writeStatus {
                return reply(writeStatus)
            }
            let parts = url.path.split(separator: "/").map(String.init)
            // `.../override/<id>` or `.../override/<id>/enabled`.
            let istAktiv = parts.last == "enabled"
            let kind = istAktiv ? parts[parts.count - 3] : parts[parts.count - 2]
            let id = istAktiv ? parts[parts.count - 2] : parts[parts.count - 1]
            var liste = rules[kind] ?? []
            if method == "PUT" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
                if istAktiv {
                    if let index = liste.firstIndex(where: { $0["rule_id"] as? String == id }) {
                        liste[index]["enabled"] = body["enabled"] as? Bool ?? true
                    }
                    rules[kind] = liste
                    return reply(200)
                }
                var rule = body
                rule["rule_id"] = id
                liste.removeAll { $0["rule_id"] as? String == id }
                liste.insert(rule, at: 0)
                rules[kind] = liste
                return reply(200)
            }
            guard let index = liste.firstIndex(where: { $0["rule_id"] as? String == id }) else { return reply(404) }
            liste.remove(at: index)
            rules[kind] = liste
            return reply(200)
        }
    }
}

private func id(_ room: String) -> String { PushRuleSync.ruleID(room: room) }
private func noWait(_: Duration) async {}

@Suite struct PushRuleRequestTests {
    @Test func aRoomMatchesThroughAMaskTheSDKDoesNotTakeForAMute() {
        #expect(PushRuleSync.pattern(room: "!abc:mn.test") == "?abc:mn.test")
    }

    @Test func onlyTheAppsOwnRulesAreRead() throws {
        let json = """
        {"global":{"override":[{"rule_id":".m.rule.master"},{"rule_id":"!fremd:mn.test"},{"rule_id":"\(id("!a:mn.test"))"}],
        "underride":[{"rule_id":"\(id("!b:mn.test"))"},{"rule_id":".m.rule.message"}],
        "room":[{"rule_id":"\(id("!c:mn.test"))"}]}}
        """
        #expect(try PushRuleSync.decode(Data(json.utf8)) == [Rule(room: "!a:mn.test", kind: .override), Rule(room: "!b:mn.test", kind: .underride)])
    }

    @Test func theRulesOfTheFinerChoicesAreReadToo() throws {
        let json = """
        {"global":{"override":[{"rule_id":"\(PushRuleSync.ruleID(room: "!a", family: .fine))"}],"underride":[{"rule_id":"\(id("!b"))"}]}}
        """
        #expect(try PushRuleSync.decode(Data(json.utf8)) == [Rule(room: "!a", kind: .override, family: .fine), Rule(room: "!b", kind: .underride)])
    }

    @Test func aBrokenAnswerIsNoEmptyList() {
        #expect(throws: PushRuleSync.Failure.malformed) { try PushRuleSync.decode(Data("{}".utf8)) }
    }

    @MainActor @Test func aRuleGoesOutSilentAndEscaped() async throws {
        final class Box: @unchecked Sendable { var request: URLRequest? }
        let box = Box()
        let plan = PushRuleSync.Plan(actual: [], wanted: ["!a:mn.test": .underride], decided: ["!a:mn.test"])
        let outcome = await PushRuleSync.run(plan, homeserver: "https://hs.invalid/", accessToken: "erfunden", with: { request in
            box.request = request
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        #expect(outcome.isClean)
        let request = try #require(box.request)
        #expect(request.url?.absoluteString == "https://hs.invalid/_matrix/client/v3/pushrules/global/underride/org.example.pling.quiet.%21a%3Amn.test")
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer erfunden")
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((body["actions"] as? [Any])?.isEmpty == true)
        let condition = try #require((body["conditions"] as? [[String: String]])?.first)
        #expect(condition == ["kind": "event_match", "key": "room_id", "pattern": "?a:mn.test"])
    }
}

@Suite struct PushRulePlanTests {
    @Test func onlyTheDifferenceIsWritten() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!a", kind: .override), Rule(room: "!b", kind: .override)],
                                     wanted: ["!a": .override, "!c": .underride], decided: ["!a", "!b", "!c"])
        #expect(plan.deletions == [Rule(room: "!b", kind: .override)])
        #expect(plan.additions == [Rule(room: "!c", kind: .underride)])
    }

    @Test func aRoomThatChangesKindSwapsItsRule() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!a", kind: .underride)], wanted: ["!a": .override], decided: ["!a"])
        #expect(plan.deletions == [Rule(room: "!a", kind: .underride)])
        #expect(plan.additions == [Rule(room: "!a", kind: .override)])
    }

    @Test func aRoomThisDeviceCannotJudgeKeepsItsRule() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!unklar", kind: .override)], wanted: [:], decided: ["!a"])
        #expect(plan.isEmpty)
    }

    /// Only the silence's own family may be lifted without judging the room: a finer choice of another device must
    /// never be lost because this device has not classified the room yet.
    @Test func anEndedSilenceLiftsOnlyItsOwnRuleOutsideTheJudgedRooms() {
        let target = PushRuleSync.Target(wanted: [:], status: ["!s"], decided: ["!s"])
        let plan = PushRuleSync.Plan(actual: [
            Rule(room: "!w", kind: .override, family: .silence),
            Rule(room: "!s", kind: .override, family: .status),
        ], target: target)
        #expect(plan.deletions == [Rule(room: "!w", kind: .override, family: .silence)])
        #expect(plan.additions.isEmpty)

        // A finer choice and a plain quiet rule of an unjudged room stay.
        let keepFine = PushRuleSync.Plan(actual: [Rule(room: "!fine", kind: .override, family: .fine)],
                                         target: PushRuleSync.Target(wanted: [:], decided: ["!s"]))
        #expect(keepFine.isEmpty)
        let keepQuiet = PushRuleSync.Plan(actual: [Rule(room: "!unklar", kind: .override)],
                                          target: PushRuleSync.Target(wanted: [:], decided: ["!s"]))
        #expect(keepQuiet.isEmpty)
    }

    @Test func aResetDropsEveryRuleOfTheApp() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!a", kind: .override), Rule(room: "!b", kind: .underride)], wanted: [:], decided: nil)
        #expect(plan.deletions.count == 2)
        #expect(plan.additions.isEmpty)
    }

    @Test func aRoomMovesBetweenFamiliesLoudFirst() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!a", kind: .override)], wanted: [:], fine: ["!a": .override], decided: ["!a"])
        #expect(plan.deletions == [Rule(room: "!a", kind: .override)])
        #expect(plan.additions == [Rule(room: "!a", kind: .override, family: .fine)])
    }

    @Test func aResetAlsoDropsTheRulesOfTheFinerChoices() {
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!a", kind: .override, family: .fine), Rule(room: "!b", kind: .underride)], wanted: [:], decided: nil)
        #expect(plan.deletions.count == 2)
    }

    /// Bridged and with the state the server has told, as `isCertain` wants it.
    private func certain(_ ids: [String: Network], group: Bool = true) -> (rooms: [RoomSummary], index: BridgeRoomIndex) {
        var index = BridgeRoomIndex()
        let rooms = ids.keys.sorted().map { id in
            index.set(.groupDM, for: id)
            var room = RoomSummary(id: id, name: "Raum", network: ids[id]!, preview: "")
            room.isGroup = group
            return room
        }
        return (rooms, index)
    }

    @Test func aRoomOnlyTheFinerChoicesSilenceGetsARuleOldBuildsCannotSee() {
        var policy = NotificationPolicy()
        policy.set(.slack, on: false)
        policy.set(.group, in: .telegram, on: false)
        let (rooms, index) = certain(["!s": .slack, "!t": .telegram, "!w": .whatsapp])
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: index)
        #expect(target.wanted == ["!s": .override])
        #expect(target.fine == ["!t": .underride])
        #expect(target.decided == ["!s", "!t", "!w"])
    }

    @Test func aChatThatNotifiesAlwaysGetsNoRuleAndTheOthersLeaveTheOldBuildsSight() {
        var policy = NotificationPolicy()
        policy.set(.slack, on: false)
        policy.setAlwaysNotifies("!immer", on: true)
        let (rooms, index) = certain(["!immer": .slack, "!s": .slack])
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: index)
        #expect(target.wanted.isEmpty)
        #expect(target.fine == ["!s": .override])
    }

    @Test func aChatThatNotifiesAlwaysLosesItsRuleAlsoBeforeItIsCertain() {
        var policy = NotificationPolicy()
        policy.set(.slack, on: false)
        policy.setAlwaysNotifies("!unklar", on: true)
        let target = PushRuleSync.target(rooms: [], policy: policy, index: BridgeRoomIndex())
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!unklar", kind: .override, family: .fine)], target: target)
        #expect(plan.deletions.count == 1)
    }

    /// A silence needs its rule on the server, where the phone hears it with the app closed. It travels in the fine
    /// family, so an older build neither reads nor deletes it; after the end the earlier choice stands again.
    @Test func aSilencedServiceWritesASilenceRuleThatLeavesAgainAtItsEnd() {
        let jetzt = Date()
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: jetzt.addingTimeInterval(3600))
        let (rooms, index) = certain(["!w": .whatsapp, "!t": .telegram])
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: index)
        #expect(target.silence == ["!w"])
        #expect(target.fine.isEmpty)
        #expect(target.wanted.isEmpty)
        #expect(!target.status.contains("!w"))

        // After the end the same value asks for nothing; a plan removes the silence rule.
        let danach = policy.withoutEndedMutes(at: jetzt.addingTimeInterval(3601))
        let endTarget = PushRuleSync.target(rooms: rooms, policy: danach, index: index)
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!w", kind: .override, family: .silence)],
                                     target: endTarget, families: [.quiet, .fine, .silence])
        #expect(plan.deletions == [Rule(room: "!w", kind: .override, family: .silence)])
        #expect(plan.additions.isEmpty)
    }

    /// A silence needs no room classification: a room the index has not judged yet still belongs to its service.
    @Test func aSilencedServiceGetsItsRuleAlsoInARoomNotYetJudged() {
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: Date().addingTimeInterval(600))
        let rooms = [RoomSummary(id: "!neu", name: "Neu", network: .whatsapp, preview: "")]
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: BridgeRoomIndex())
        #expect(target.silence == ["!neu"])
        // Not "judged": a rule another device wrote for this room must survive.
        #expect(target.decided == [])
        let plan = PushRuleSync.Plan(actual: [Rule(room: "!neu", kind: .override)], target: target)
        #expect(plan.deletions.isEmpty)
        #expect(plan.additions == [Rule(room: "!neu", kind: .override, family: .silence)])
    }

    private func summary(_ id: String, _ network: Network = .whatsapp, invite: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum", network: network, preview: "", isInvite: invite)
        room.isGroup = true
        return room
    }

    @Test func aRoomCountsOnceItsKindIsCertain() {
        var index = BridgeRoomIndex()
        index.set(.groupDM, for: "!bridged")
        index.set(nil, for: "!matrix")
        index.set(.groupDM, for: "!ohneDienst")
        index.set(nil, for: "!ohneBridge")
        index.set(.groupDM, for: "!einladung")
        let off = {
            var policy = NotificationPolicy()
            policy.set(.group, on: false)
            return policy
        }()
        let rooms = [summary("!bridged"), summary("!matrix", .matrix), summary("!ohneDienst", .matrix), summary("!ohneBridge"),
                     summary("!neu"), summary("!einladung", invite: true)]
        let target = PushRuleSync.target(rooms: rooms, policy: off, index: index)
        #expect(target.decided == ["!bridged", "!matrix"])
        #expect(target.wanted == ["!bridged": .underride, "!matrix": .underride])
    }

    @Test func nothingSwitchedOffAsksForNoRoomAtAll() {
        let target = PushRuleSync.target(rooms: [summary("!a")], policy: NotificationPolicy(), index: BridgeRoomIndex())
        #expect(target.wanted.isEmpty)
        #expect(target.decided == nil)
    }

    @Test func aStatusFeedIsSilencedWithoutANotificationSetting() {
        // Status and broadcast feeds are never unread; their server count must not reach the badge.
        var index = BridgeRoomIndex()
        index.set(.groupDM, for: "!status")
        var status = summary("!status")
        status.isStatusFeed = true
        let target = PushRuleSync.target(rooms: [status, summary("!normal")], policy: NotificationPolicy(), index: index)
        #expect(target.status == ["!status"])
        #expect(target.decided == ["!status"])
        #expect(target.wanted.isEmpty)
    }

    @Test func aStatusOnlyRunNeverTouchesTheNotificationRules() {
        let actual: Set<Rule> = [Rule(room: "!still", kind: .override),
                                 Rule(room: "!status", kind: .override, family: .status)]
        let target = PushRuleSync.Target(wanted: [:], status: ["!status"], decided: ["!status"])
        let plan = PushRuleSync.Plan(actual: actual, target: target, families: [.status])
        #expect(plan.deletions.isEmpty)
        #expect(plan.additions.isEmpty)
    }

    @Test func aStatusRuleIsAddedWithItsOwnPrefix() async throws {
        final class Box: @unchecked Sendable { var request: URLRequest? }
        let box = Box()
        let target = PushRuleSync.Target(wanted: [:], status: ["!status:mn.test"], decided: ["!status:mn.test"])
        let plan = PushRuleSync.Plan(actual: [], target: target, families: [.status])
        let outcome = await PushRuleSync.run(plan, homeserver: "https://hs.invalid", accessToken: "erfunden", with: { request in
            box.request = request
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, wait: noWait)
        #expect(outcome.isClean)
        let request = try #require(box.request)
        #expect(request.url?.absoluteString.contains("override/org.example.pling.status.%21status%3Amn.test") == true)
        let bodyData = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect((body["actions"] as? [Any])?.isEmpty == true)
    }
}

@MainActor @Suite struct PushRuleRunTests {
    private func run(_ server: FakeRuleServer, deleting: [String] = [], adding: [String]) async -> PushRuleSync.Outcome {
        let actual = Set(deleting.map { Rule(room: $0, kind: .override) })
        let wanted = Dictionary(uniqueKeysWithValues: adding.map { ($0, PushRuleSync.Kind.override) })
        let plan = PushRuleSync.Plan(actual: actual, wanted: wanted, decided: Set(deleting + adding))
        return await PushRuleSync.run(plan, homeserver: "https://hs.invalid", accessToken: "erfunden", with: server.transport, wait: noWait)
    }

    @Test func deletionsComeFirstSoACutShortRunEndsLoud() async {
        let server = FakeRuleServer()
        server.seed("override", id("!alt"))
        #expect(await run(server, deleting: ["!alt"], adding: ["!neu"]).isClean)
        #expect(server.writes.map { $0.split(separator: " ")[0] } == ["DELETE", "PUT"])
    }

    @Test func aRuleAlreadyGoneIsDone() async {
        #expect(await run(FakeRuleServer(), deleting: ["!weg"], adding: []).isClean)
    }

    @Test func aServerThatSaysWaitIsWaitedFor() async {
        let server = FakeRuleServer()
        server.queue(429, 429)
        #expect(await run(server, adding: ["!a"]).isClean)
        #expect(server.ids("override").contains(id("!a")))
        #expect(server.writes.count == 3)
    }

    @Test func aRoomThatCouldNotBeSilencedIsCounted() async {
        let server = FakeRuleServer()
        server.queue(500)
        let outcome = await run(server, adding: ["!a", "!b"])
        #expect(outcome == PushRuleSync.Outcome(notSilenced: 1, notRestored: 0))
    }

    @Test func aRoomThatCouldNotBeRestoredIsCounted() async {
        let server = FakeRuleServer()
        server.seed("override", id("!a"))
        server.writeStatus = 500
        let outcome = await run(server, deleting: ["!a"], adding: [])
        #expect(outcome == PushRuleSync.Outcome(notSilenced: 0, notRestored: 1))
    }

    @Test func threeRefusalsInARowEndTheRun() async {
        let server = FakeRuleServer()
        server.writeStatus = 500
        let rooms = (0..<100).map { "!r\($0)" }
        let outcome = await run(server, adding: rooms)
        #expect(server.writes.count == PushRuleSync.failuresInARow)
        #expect(outcome.notSilenced == 100)
    }
}

/// The whole way through the model, with the setting, the rooms and the rule server in place.
@MainActor @Suite struct PushRuleModelTests {
    private static let indexKey = "messingno.bridgeRooms.v1"
    private let suite = Testsuite.name("rules")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-rules-\(UUID().uuidString)")

    private func inbox(_ defaults: UserDefaults, _ server: FakeRuleServer, rooms ids: [String]) throws -> InboxModel {
        var index = BridgeRoomIndex()
        for id in ids { index.set(.groupDM, for: id) }
        defaults.set(try JSONEncoder().encode(index), forKey: Self.indexKey)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        let inbox = InboxModel(store: MemorySessionStore(session), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
        inbox.pushRuleTransport = server.transport
        inbox.policyWriter = { _ in }
        inbox.policyReader = { nil }
        inbox.show(ids.map { id in
            var room = RoomSummary(id: id, name: "Raum", network: .whatsapp, preview: "")
            room.isGroup = true
            return room
        })
        return inbox
    }

    private func settled(_ inbox: InboxModel) async {
        for _ in 0..<500 {
            if case .applying = inbox.pushRuleState {} else if !inbox.isApplyingPushRules { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private var groupsOff: NotificationPolicy {
        var policy = NotificationPolicy()
        policy.set(.group, on: false)
        return policy
    }

    @Test func withoutASettingNothingReachesTheServer() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.applyPushRules()
        await settled(inbox)
        #expect(server.log.isEmpty)
        #expect(inbox.pushRuleState == .idle)
    }

    @Test func aChoiceIsSavedAndBecomesRules() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a", "!b"])
        var saved: [String] = []
        inbox.policyWriter = { saved.append($0) }
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        #expect(saved.count == 1)
        #expect(Set(server.ids("underride").filter { $0.hasPrefix(PushRuleSync.prefix) }) == [id("!a"), id("!b")])
        #expect(inbox.pushRuleState == .idle)
        #expect(!(inbox.preferences.notificationPolicy?.isOn(.group) ?? true))
    }

    @Test func aDisabledReactionRuleIsSwitchedOn() async throws {
        let server = FakeRuleServer()
        var aus = FakeRuleServer.testReactionRule
        aus["enabled"] = false
        server.replace("override", with: [["rule_id": ".m.rule.master"], aus])
        let vorher = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                        userID: FakeRuleServer.testUser, with: server.transport)
        #expect(vorher.reactionsVorhanden && vorher.reactionsPasst && !vorher.reactionsAktiv && !vorher.reactions)
        #expect(await PushRuleSync.runReaction(enabled: true, homeserver: "https://hs.invalid", accessToken: "x",
                                               userID: FakeRuleServer.testUser, bestand: vorher, with: server.transport))
        #expect(server.log.contains { $0.hasSuffix("/enabled") })
        let nachher = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                         userID: FakeRuleServer.testUser, with: server.transport)
        #expect(nachher.reactions)
    }

    @Test func anOldReactionRuleIsRewritten() async throws {
        let server = FakeRuleServer()
        var alt = FakeRuleServer.testReactionRule
        alt["conditions"] = [["kind": "event_match", "key": "type", "pattern": "m.room.message"]]
        server.replace("override", with: [["rule_id": ".m.rule.master"], alt])
        let vorher = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                        userID: FakeRuleServer.testUser, with: server.transport)
        #expect(vorher.reactionsVorhanden && !vorher.reactionsPasst && !vorher.reactions)
        #expect(await PushRuleSync.runReaction(enabled: true, homeserver: "https://hs.invalid", accessToken: "x",
                                               userID: FakeRuleServer.testUser, bestand: vorher, with: server.transport))
        let nachher = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                         userID: FakeRuleServer.testUser, with: server.transport)
        #expect(nachher.reactions)
    }

    /// The rule an account wrote before the own sound stays as it is: no write at all, so a reaction push keeps its
    /// rule and an older build on another device does not rewrite it back. New rules carry `pling.caf`.
    @Test func aReactionRuleWithTheSystemSoundStaysUntouched() async throws {
        let server = FakeRuleServer()
        var alt = FakeRuleServer.testReactionRule
        alt["actions"] = ["notify", ["set_tweak": "sound", "value": "default"]]
        server.replace("override", with: [["rule_id": ".m.rule.master"], alt])
        let vorher = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                        userID: FakeRuleServer.testUser, with: server.transport)
        #expect(vorher.reactionsVorhanden && vorher.reactionsPasst && vorher.reactions)
        #expect(await PushRuleSync.runReaction(enabled: true, homeserver: "https://hs.invalid", accessToken: "x",
                                               userID: FakeRuleServer.testUser, bestand: vorher, with: server.transport))
        #expect(server.writes.isEmpty)
        let tweak = (PushRuleSync.reactionRule(userID: FakeRuleServer.testUser)["actions"] as? [Any])?
            .compactMap { $0 as? [String: String] }.first
        #expect(tweak?["value"] == "pling.caf")
    }

    @Test func turningReactionsOffRemovesAnOldRule() async throws {
        let server = FakeRuleServer()
        var alt = FakeRuleServer.testReactionRule
        alt["conditions"] = [["kind": "event_match", "key": "type", "pattern": "m.room.message"]]
        server.replace("override", with: [["rule_id": ".m.rule.master"], alt])
        let bestand = try await PushRuleSync.readBestand(homeserver: "https://hs.invalid", accessToken: "x",
                                                         userID: FakeRuleServer.testUser, with: server.transport)
        #expect(bestand.reactionsVorhanden && !bestand.reactions)
        #expect(await PushRuleSync.runReaction(enabled: false, homeserver: "https://hs.invalid", accessToken: "x",
                                               userID: FakeRuleServer.testUser, bestand: bestand, with: server.transport))
        #expect(!server.ids("override").contains(PushRuleSync.reactionsRuleID))
    }

    @Test func aResetTakesTheRulesOfTheFinerChoicesToo() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a", "!b"])
        var choice = NotificationPolicy()
        choice.set(.group, in: .whatsapp, on: false)
        choice.setAlwaysNotifies("!b", on: true)
        await inbox.setNotificationPolicy(choice)
        await settled(inbox)
        #expect(server.ids("underride").contains(PushRuleSync.ruleID(room: "!a", family: .fine)))
        #expect(!server.ids("underride").contains { $0.hasSuffix("!b") })
        await inbox.resetNotifications()
        await settled(inbox)
        #expect(Set(server.ids("override")) == [".m.rule.master", PushRuleSync.reactionsRuleID])
        #expect(server.ids("underride") == [".m.rule.message"])
        #expect(inbox.notificationPolicy.isDefault)
    }

    @Test func alwaysNotifyWaitsForTheServerAndSaysSoWhenItCannot() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        var saved: [String] = []
        inbox.policyWriter = { saved.append($0) }
        inbox.policyReader = { throw PushRuleSync.Failure.status(503) }
        await inbox.setAlwaysNotifies("!a", true)
        #expect(saved.isEmpty)
        #expect(inbox.errorMessage != nil)
        #expect(!inbox.alwaysNotifies("!a"))

        inbox.errorMessage = nil
        inbox.policyReader = { nil }
        await inbox.setAlwaysNotifies("!a", true)
        await settled(inbox)
        #expect(saved.count == 1)
        #expect(inbox.alwaysNotifies("!a"))
        #expect(inbox.errorMessage == nil)
    }

    @Test func theExceptionsListNamesEveryChatAndCanBeEmptied() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: [])
        var quiet = RoomSummary(id: "!stumm", name: "Beta", network: .telegram, preview: "", isMuted: true)
        quiet.isGroup = true
        inbox.show([quiet, RoomSummary(id: "!immer", name: "Alpha", network: .whatsapp, preview: "")])
        await inbox.setAlwaysNotifies("!immer", true)
        await inbox.setAlwaysNotifies("!weg", true) // a chat left since
        await settled(inbox)
        #expect(inbox.notificationExceptions.map(\.kind) == [.always, .muted, .always])
        #expect(inbox.notificationExceptions.map(\.name) == ["Alpha", "Beta", "Unbekannter Chat"])
        #expect(inbox.notificationExceptions.last?.network == nil)
        for exception in inbox.notificationExceptions where exception.kind == .always { await inbox.remove(exception) }
        await settled(inbox)
        #expect(inbox.notificationExceptions.map(\.kind) == [.muted])
        #expect(inbox.notificationPolicy.isDefault)
    }

    @Test func aRuleThatCannotBeWrittenLeavesTheRoomLoudAndSaysSo() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        server.writeStatus = 500
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        #expect(server.ids("underride") == [".m.rule.message"])
        #expect(inbox.pushRuleState == .incomplete(notSilenced: 1, notRestored: 0))
        #expect(inbox.pushRuleState.message?.contains("meldet weiter") == true)
    }

    @Test func aSecondTryFinishesWhatFailed() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        server.writeStatus = 500
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        server.writeStatus = nil
        inbox.applyPushRules()
        await settled(inbox)
        #expect(server.ids("underride").contains(id("!a")))
        #expect(inbox.pushRuleState == .idle)
    }

    @Test func aServerOutOfReachKeepsTheRulesAndSaysSo() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        server.readStatus = 503
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        #expect(server.writes.isEmpty)
        #expect(inbox.pushRuleState == .unreachable)
        #expect(inbox.pushRuleState.message != nil)
    }

    @Test func aSettingThatCannotBeSavedSpringsBack() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.policyWriter = { _ in throw PushRuleSync.Failure.status(500) }
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        #expect(inbox.preferences.notificationPolicy == nil)
        #expect(server.writes.isEmpty)
        #expect(inbox.pushRuleState == .notSaved)
    }

    @Test func aResetTakesTheAppsRulesAndNothingElse() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        server.seed("override", "!stumm:hs.invalid") // the SDK's mute
        server.seed("underride", "element.fremd")
        server.seed("override", id("!weg")) // a room left since
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        await inbox.resetNotifications()
        await settled(inbox)
        #expect(Set(server.ids("override")) == [".m.rule.master", "!stumm:hs.invalid", PushRuleSync.reactionsRuleID])
        #expect(Set(server.ids("underride")) == [".m.rule.message", "element.fremd"])
        #expect(inbox.notificationPolicy.isDefault)
        #expect(inbox.pushRuleState == .idle)
    }

    @Test func aNewerSettingFromTheOtherDeviceIsTakenUpAnOlderOneIsNot() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: [])
        var newer = groupsOff
        newer.updatedAt = 10
        inbox.takeNotificationPolicy(try newer.encoded())
        #expect(inbox.preferences.notificationPolicy == newer)
        var older = NotificationPolicy()
        older.updatedAt = 9
        inbox.takeNotificationPolicy(try older.encoded())
        #expect(inbox.preferences.notificationPolicy == newer)
        inbox.takeNotificationPolicy(Data("kaputt".utf8))
        #expect(inbox.preferences.notificationPolicy == newer)
    }

    @Test func signingOutForgetsTheCopyAndLeavesTheServerAlone() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        let writes = server.writes.count
        await inbox.logout()
        #expect(inbox.preferences.notificationPolicy == nil)
        #expect(server.writes.count == writes)
        #expect(server.ids("underride").contains(id("!a")))
    }

    private func wire(_ policy: NotificationPolicy) throws -> Data { try policy.encoded() }

    @Test func aStaleCopyYieldsToTheServerBeforeAnyRuleIsWritten() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        var stale = groupsOff
        stale.updatedAt = 50
        inbox.preferences.notificationPolicy = stale
        var reset = NotificationPolicy()
        reset.updatedAt = 40 // a clock behind: what the server holds counts all the same
        let answer = try wire(reset)
        inbox.policyReader = { answer }
        inbox.applyPushRules()
        await settled(inbox)
        #expect(server.writes.isEmpty)
        #expect(inbox.notificationPolicy.isDefault)
    }

    @Test func aServerOutOfReachAtAStartWritesNothing() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.preferences.notificationPolicy = groupsOff
        inbox.policyReader = { throw PushRuleSync.Failure.status(503) }
        inbox.applyPushRules()
        await settled(inbox)
        #expect(server.log.isEmpty)
        #expect(inbox.pushRuleState == .unreachable)
    }

    @Test func aCopyTheServerNeverHeardOfIsDropped() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.preferences.notificationPolicy = groupsOff
        inbox.applyPushRules()
        await settled(inbox)
        #expect(server.writes.isEmpty)
        #expect(inbox.preferences.notificationPolicy == nil)
    }

    @Test func aRoomUpdateDuringAFailingSaveLeavesNoRuleBehind() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.policyWriter = { _ in
            try await Task.sleep(for: .milliseconds(40))
            throw PushRuleSync.Failure.status(500)
        }
        let groupsOff = groupsOff
        let choosing = Task { await inbox.setNotificationPolicy(groupsOff) }
        try await Task.sleep(for: .milliseconds(10))
        #expect(!inbox.notificationPolicy.isOn(.group)) // the page shows the choice meanwhile
        inbox.followRoomsWithPushRules()
        inbox.applyPushRules()
        await choosing.value
        await settled(inbox)
        #expect(server.writes.isEmpty)
        #expect(inbox.preferences.notificationPolicy == nil)
        #expect(inbox.notificationPolicy.isDefault)
        #expect(inbox.pushRuleState == .notSaved)
    }

    @Test func twoQuickChoicesEndOnTheLast() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: ["!a"])
        var saved: [String] = []
        inbox.policyWriter = { json in
            try await Task.sleep(for: .milliseconds(10))
            await MainActor.run { saved.append(json) }
        }
        var first = groupsOff, second = groupsOff
        first.set(.direct, on: false)
        second.set(.status, on: false)
        let one = Task { await inbox.setNotificationPolicy(first) }
        try await Task.sleep(for: .milliseconds(2))
        let two = Task { await inbox.setNotificationPolicy(second) }
        await one.value
        await two.value
        await settled(inbox)
        #expect(!inbox.notificationPolicy.isOn(.status) && inbox.notificationPolicy.isOn(.direct))
        #expect(inbox.preferences.notificationPolicy == inbox.notificationPolicy)
        #expect(saved.last.flatMap { NotificationPolicy(encoded: Data($0.utf8)) } == inbox.notificationPolicy)
    }

    @Test func twoQuickChoicesThatBothFailKeepWhatWasSaved() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: ["!a"])
        inbox.policyWriter = { _ in
            try await Task.sleep(for: .milliseconds(10))
            throw PushRuleSync.Failure.status(500)
        }
        var first = NotificationPolicy(), second = NotificationPolicy()
        first.set(.group, on: false)
        second.set(.direct, on: false)
        let one = Task { await inbox.setNotificationPolicy(first) }
        try await Task.sleep(for: .milliseconds(2))
        let two = Task { await inbox.setNotificationPolicy(second) }
        await one.value
        await two.value
        #expect(inbox.preferences.notificationPolicy == nil)
        #expect(inbox.notificationPolicy.isDefault)
    }

    @Test func anAnswerAfterSigningOutIsDropped() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: ["!a"])
        let answer = try wire(groupsOff)
        inbox.policyReader = {
            try? await Task.sleep(for: .milliseconds(20))
            return answer
        }
        let reading = Task { await inbox.reloadNotificationPolicy() }
        try await Task.sleep(for: .milliseconds(5))
        await inbox.logout()
        await reading.value
        #expect(inbox.preferences.notificationPolicy == nil)
    }

    @Test func signingOutDuringARunLeavesNoProgressBehind() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        let inbox = try inbox(defaults, server, rooms: ["!a", "!b", "!c"])
        inbox.pushRuleTransport = { request in
            try? await Task.sleep(for: .milliseconds(10))
            return try await server.transport(request)
        }
        let groupsOff = groupsOff
        let choosing = Task { await inbox.setNotificationPolicy(groupsOff) }
        try await Task.sleep(for: .milliseconds(15))
        await inbox.logout()
        await choosing.value
        try await Task.sleep(for: .milliseconds(60))
        #expect(inbox.pushRuleState == .idle)
    }

    @Test func aFailedRunTriesAgainByItselfAndTellsTheInbox() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let server = FakeRuleServer()
        server.writeStatus = 500
        let inbox = try inbox(defaults, server, rooms: ["!a"])
        inbox.pushRuleRetryWait = .seconds(60)
        await inbox.setNotificationPolicy(groupsOff)
        await settled(inbox)
        #expect(inbox.pushRuleState == .incomplete(notSilenced: 1, notRestored: 0))
        #expect(inbox.errorMessage == inbox.pushRuleState.message)
        server.writeStatus = nil
        inbox.followRoomsWithPushRules() // the wait has not passed yet
        await settled(inbox)
        #expect(!server.ids("underride").contains(id("!a")))
        inbox.pushRuleRetryAt = .now - .seconds(1) // the wait has passed, without waiting
        inbox.followRoomsWithPushRules()
        await settled(inbox)
        #expect(inbox.pushRuleState == .idle)
        #expect(server.ids("underride").contains(id("!a")))
    }

    @Test func aRoomThatTurnsCertainStartsARunEvenIfNoRuleChanges() throws {
        var policy = NotificationPolicy()
        policy.set(.direct, on: false)
        var index = BridgeRoomIndex()
        index.set(.dm, for: "!a")
        var unsure = RoomSummary(id: "!b", name: "Raum", network: .whatsapp, preview: "")
        unsure.isGroup = true
        var other = RoomSummary(id: "!a", name: "Raum", network: .whatsapp, preview: "")
        other.isGroup = true
        let before = PushRuleSync.target(rooms: [other, unsure], policy: policy, index: index)
        index.set(.groupDM, for: "!b")
        let after = PushRuleSync.target(rooms: [other, unsure], policy: policy, index: index)
        #expect(before.wanted == after.wanted)
        #expect(before != after)
    }

    @Test func aRoomTheServerSaidTooLittleAboutGetsNoRule() {
        var policy = NotificationPolicy()
        policy.set(.group, on: false)
        var index = BridgeRoomIndex()
        index.set(.groupDM, for: "!a")
        var room = RoomSummary(id: "!a", name: "Raum", network: .whatsapp, preview: "")
        room.isGroup = true
        room.isKnownWell = false
        let target = PushRuleSync.target(rooms: [room], policy: policy, index: index)
        #expect(target.wanted.isEmpty)
        #expect(target.decided?.isEmpty == true)
    }

    @Test func theServiceListKeepsAServiceWithAChoiceInIt() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: ["!a"])
        var policy = NotificationPolicy()
        policy.set(.group, in: .slack, on: false)
        inbox.preferences.notificationPolicy = policy
        #expect(inbox.notificationServices == [.whatsapp, .slack])
    }

    @Test func serviceListKeepsAServiceSwitchedOff() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: ["!a"])
        #expect(inbox.notificationServices == [.whatsapp])
        var policy = NotificationPolicy()
        policy.set(.slack, on: false)
        inbox.preferences.notificationPolicy = policy
        #expect(inbox.notificationServices == [.whatsapp, .slack])
    }

    @Test func thePageCountsOnlyGroupsThatKeepRinging() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults, FakeRuleServer(), rooms: [])
        func group(_ id: String, encrypted: Bool, muted: Bool = false) -> RoomSummary {
            var room = RoomSummary(id: id, name: "Raum", network: .telegram, preview: "", isEncrypted: encrypted, isMuted: muted)
            room.isGroup = true
            return room
        }
        inbox.show([group("!a", encrypted: true), group("!b", encrypted: false), group("!c", encrypted: true, muted: true)])
        inbox.preferences.notificationPolicy = groupsOff
        #expect(inbox.roomsLoudOnPush == 1)
    }
}

/// The way from a tap into the chat, as far as it goes without a real room. The rest runs in the journey test.
@MainActor @Suite struct NotificationOpeningTests {
    private let suite = Testsuite.name("opening")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-opening-\(UUID().uuidString)")

    private func inbox(_ defaults: UserDefaults) -> InboxModel {
        InboxModel(store: MemorySessionStore(nil), dataDirectory: directory, defaults: defaults,
                   extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }

    @Test func aPushCarriesRoomAndMessage() {
        #expect(NotificationOpening(push: ["room_id": "!a", "event_id": "$e"]) == NotificationOpening(roomID: "!a", eventID: "$e"))
        #expect(NotificationOpening(push: ["room_id": "!a"]) == NotificationOpening(roomID: "!a", eventID: nil))
        #expect(NotificationOpening(push: ["room_id": "!a", "event_id": ""])?.eventID == nil)
        #expect(NotificationOpening(push: ["event_id": "$e"]) == nil)
        #expect(NotificationOpening(push: ["aps": ["alert": "x"]]) == nil)
    }

    @Test func aTapBeforeTheListHasTheRoomKeepsTheMessage() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.selectRoom(id: "!a", focusEventID: "$e")
        #expect(inbox.selectedRoomID == "!a")
        #expect(inbox.pendingSelection == PendingSelection(roomID: "!a", focusEventID: "$e"))
    }

    @Test func aWaitingTapRemembersItCameFromANotification() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.selectRoom(id: "!a", focusEventID: "$e", fromNotification: true)
        #expect(inbox.pendingSelection == PendingSelection(roomID: "!a", focusEventID: "$e", fromNotification: true))
    }

    @Test func aLaterChoiceReplacesAWaitingOne() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.selectRoom(id: "!a", focusEventID: "$e")
        inbox.selectRoom(id: "!b")
        #expect(inbox.pendingSelection == PendingSelection(roomID: "!b", focusEventID: nil))
        inbox.selectRoom(id: nil)
        #expect(inbox.pendingSelection == nil)
    }

    @Test func aTapWaitsForThePhonesListOnlyOnce() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        let opening = NotificationOpening(roomID: "!a", eventID: "$e")
        inbox.open(opening)
        #expect(inbox.notificationOpening == opening)
        #expect(inbox.takeNotificationOpening() == opening)
        #expect(inbox.takeNotificationOpening() == nil)
    }

    @Test func signingOutForgetsAWaitingChat() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = inbox(defaults)
        inbox.selectRoom(id: "!a", focusEventID: "$e")
        inbox.open(NotificationOpening(roomID: "!a", eventID: "$e"))
        await inbox.logout()
        #expect(inbox.pendingSelection == nil)
        #expect(inbox.notificationOpening == nil)
    }
}
