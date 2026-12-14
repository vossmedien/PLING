import Foundation
import Testing
@testable import MNMatrix

/// Build 8 as it shipped, copied from commit 54a7dcd and not to be changed: Mac and iPhone run different builds for a
/// while, and that build cannot be updated any more. Its event and its push rules meet the new ones on the server.
private struct Build8Policy: Equatable {
    static let eventType = "org.example.pling.notifications"
    private static let version = 1

    var offServices: Set<String> = []
    var offTypes: Set<String> = []
    var mentionsBreakThrough = true
    var updatedAt: Int64 = 0

    init() {}

    func isOn(_ network: Network) -> Bool { !offServices.contains(network.rawValue) }
    func isOn(_ type: NotificationPolicy.ChatType) -> Bool { !offTypes.contains(type.rawValue) }

    mutating func set(_ network: Network, on: Bool) { Self.set(&offServices, network.rawValue, on: on) }
    mutating func set(_ type: NotificationPolicy.ChatType, on: Bool) { Self.set(&offTypes, type.rawValue, on: on) }

    private static func set(_ off: inout Set<String>, _ value: String, on: Bool) {
        if on { off.remove(value) } else { off.insert(value) }
    }

    var isDefault: Bool { offServices.isEmpty && offTypes.isEmpty }

    func allowsLocally(_ room: RoomSummary, mentioned: Bool) -> Bool {
        guard isOn(room.network) else { return false }
        let type = NotificationPolicy.type(of: room)
        return isOn(type) || (mentioned && mentionsBreakThrough && (type == .group || type == .followed))
    }

    func pushRule(for room: RoomSummary) -> PushRuleSync.Kind? {
        guard isOn(room.network) else { return .override }
        let type = NotificationPolicy.type(of: room)
        guard !isOn(type) else { return nil }
        guard mentionsBreakThrough, type == .group || type == .followed else { return .override }
        return room.isEncrypted ? nil : .underride
    }

    private struct Stored: Codable {
        var version: Int
        var updatedAt: Int64
        var offServices: [String]?
        var offTypes: [String]?
        var mentions: Bool?

        enum CodingKeys: String, CodingKey {
            case version, mentions
            case updatedAt = "updated_at"
            case offServices = "off_services"
            case offTypes = "off_kinds"
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Stored(version: Self.version, updatedAt: updatedAt, offServices: offServices.sorted(),
                                         offTypes: offTypes.sorted(), mentions: mentionsBreakThrough))
    }

    init?(encoded data: Data) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version else { return nil }
        offServices = Set(stored.offServices ?? [])
        offTypes = Set(stored.offTypes ?? [])
        mentionsBreakThrough = stored.mentions ?? true
        updatedAt = stored.updatedAt
    }
}

/// What build 8 does with the server's rules: it knows one prefix and removes what it does not ask for.
private enum Build8Rules {
    static let prefix = "org.example.pling.quiet."

    static func certain(_ room: RoomSummary, _ index: BridgeRoomIndex) -> Bool {
        !room.isInvite && room.isKnownWell && index.knows(room.id) && (index.type(of: room.id) == nil) == (room.network == .matrix)
    }

    /// The deletions and additions of one run, as requests against the server.
    static func requests(rooms: [RoomSummary], policy: Build8Policy, index: BridgeRoomIndex, on server: FakeRuleServer) -> (deletions: [String], additions: [String]) {
        var actual: [(room: String, kind: String)] = []
        for kind in ["override", "underride"] {
            for id in server.ids(kind) where id.hasPrefix(prefix) { actual.append((String(id.dropFirst(prefix.count)), kind)) }
        }
        var wanted: [String: String] = [:]
        var decided: Set<String>?
        if !policy.isDefault {
            let sure = rooms.filter { certain($0, index) }
            for room in sure { wanted[room.id] = policy.pushRule(for: room)?.rawValue }
            decided = Set(sure.map(\.id))
        }
        let deletions = actual.filter { wanted[$0.room] != $0.kind && decided?.contains($0.room) != false }.map { "\($0.kind)/\(prefix)\($0.room)" }
        let additions = wanted.filter { want in !actual.contains { $0.room == want.key && $0.kind == want.value } }.map { "\($0.value)/\(prefix)\($0.key)" }
        return (deletions, additions)
    }

    @MainActor static func run(rooms: [RoomSummary], policy: Build8Policy, index: BridgeRoomIndex, on server: FakeRuleServer) async throws {
        let (deletions, additions) = requests(rooms: rooms, policy: policy, index: index, on: server)
        for (method, rule) in deletions.map({ ("DELETE", $0) }) + additions.map({ ("PUT", $0) }) {
            let id = rule.replacingOccurrences(of: "!", with: "%21")
            var request = URLRequest(url: try #require(URL(string: "https://hs.invalid/_matrix/client/v3/pushrules/global/\(id)")))
            request.httpMethod = method
            _ = try await server.transport(request)
        }
    }
}

private func room(_ id: String, _ network: Network, group: Bool = true) -> RoomSummary {
    var room = RoomSummary(id: id, name: "Raum", network: network, preview: "")
    room.isGroup = group
    return room
}

private func index(for rooms: [RoomSummary]) -> BridgeRoomIndex {
    var index = BridgeRoomIndex()
    for room in rooms { index.set(.groupDM, for: room.id) }
    return index
}

private func fineID(_ room: String) -> String { PushRuleSync.ruleID(room: room, family: .fine) }
private func quietID(_ room: String) -> String { PushRuleSync.ruleID(room: room) }

/// Telegram groups off, Slack off, one Slack chat always: the user's wish with every part in it.
private var everything: NotificationPolicy {
    var policy = NotificationPolicy()
    policy.set(.group, in: .telegram, on: false)
    policy.set(.slack, on: false)
    policy.setAlwaysNotifies("!immer", on: true)
    policy.updatedAt = 100
    return policy
}

@Suite struct OldBuildEventTests {
    @Test func theEventStaysOneAnOldBuildReads() throws {
        let old = try #require(Build8Policy(encoded: try everything.encoded()))
        #expect(old.updatedAt == 100)
        #expect(old.mentionsBreakThrough)
    }

    @Test func anOldBuildKeepsEveryFinerChoiceWhenItSaves() throws {
        let original = everything
        var old = try #require(Build8Policy(encoded: try original.encoded()))
        old.set(.signal, on: false)
        old.set(.status, on: false)
        old.mentionsBreakThrough = false
        old.updatedAt = 200

        let back = try #require(NotificationPolicy(encoded: try old.encoded()))
        #expect(back.alwaysNotifies("!immer"))
        #expect(!back.isOn(.group, in: .telegram))
        #expect(back.isOn(.group, in: .whatsapp))
        #expect(!back.isOn(.slack)) // hidden from the old build, still off here
        #expect(!back.isOn(.signal) && !back.isOn(.status) && !back.mentionsBreakThrough) // and its own choice counts
        #expect(back.updatedAt == 200)
    }

    @Test func anOldBuildSwitchingBackDoesNotTouchTheFinerChoices() throws {
        var old = try #require(Build8Policy(encoded: try everything.encoded()))
        old.set(.signal, on: false)
        old.set(.signal, on: true)
        let back = try #require(NotificationPolicy(encoded: try old.encoded()))
        var expected = everything
        expected.updatedAt = old.updatedAt
        #expect(back == expected)
    }

    /// The old build must not silence what the new one keeps loud, so it sees nothing switched off then.
    @Test func anOldBuildNeverSilencesWhatIsToBeHeard() throws {
        let old = try #require(Build8Policy(encoded: try everything.encoded()))
        let always = room("!immer", .slack)
        #expect(old.allowsLocally(always, mentioned: false))
        #expect(old.pushRule(for: always) == nil)
        #expect(old.isOn(.slack))

        var groupsOnlyInWhatsApp = NotificationPolicy()
        groupsOnlyInWhatsApp.set(.group, on: false)
        groupsOnlyInWhatsApp.set(.group, in: .whatsapp, on: true)
        let oldToo = try #require(Build8Policy(encoded: try groupsOnlyInWhatsApp.encoded()))
        #expect(oldToo.pushRule(for: room("!w", .whatsapp)) == nil)
    }

    @Test func withoutAnExceptionAnOldBuildGoesOnSeeingThePlainSwitches() throws {
        var plain = NotificationPolicy()
        plain.set(.slack, on: false)
        plain.set(.group, on: false)
        plain.set(.direct, in: .telegram, on: false)
        let old = try #require(Build8Policy(encoded: try plain.encoded()))
        #expect(!old.isOn(.slack) && !old.isOn(.group))
    }

    @Test func whatAnOldBuildSavedIsTakenOverAsItIs() throws {
        var old = Build8Policy()
        old.set(.slack, on: false)
        old.set(.group, on: false)
        old.mentionsBreakThrough = false
        old.updatedAt = 7
        let json = try old.encoded()
        let new = try #require(NotificationPolicy(encoded: json))
        #expect(!new.isOn(.slack) && !new.isOn(.group) && !new.mentionsBreakThrough)
        #expect(new.updatedAt == 7)
        #expect(new.alwaysRooms.isEmpty && !new.hasOwnChoices(in: .telegram))
        #expect(try new.encoded() == json) // to the byte
    }

    @Test func aResetOnAnOldBuildEndsTheFinerChoicesToo() throws {
        var old = Build8Policy()
        old.updatedAt = 300
        #expect(try #require(NotificationPolicy(encoded: try old.encoded())).isDefault)
    }

    /// A silence is a value in `off_services` the old build cannot place: it keeps it, reads it as nothing and
    /// stays loud, which is the safe side. Its own next save must not lose the silence.
    @Test func anOldBuildKeepsAMuteWhenItSaves() throws {
        let bis = Date(timeIntervalSince1970: 1_800_003_600)
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: bis)
        policy.updatedAt = 70
        var old = try #require(Build8Policy(encoded: try policy.encoded()))
        #expect(old.isOn(.whatsapp))
        old.set(.telegram, on: false)
        let back = try #require(NotificationPolicy(encoded: try old.encoded()))
        #expect(back.mute(.whatsapp, at: Date(timeIntervalSince1970: 1_800_000_000))?.endsAt == bis)
        #expect(!back.isOn(.telegram))
    }
}

/// Both builds on one rule server, each running its own plan, in turns.
@MainActor @Suite struct OldBuildRuleTests {
    private let rooms = [room("!tg", .telegram), room("!wa", .whatsapp), room("!immer", .slack), room("!sl", .slack), room("!sg", .signal)]

    private func runNew(_ policy: NotificationPolicy, on server: FakeRuleServer) async throws {
        let target = PushRuleSync.target(rooms: rooms, policy: policy, index: index(for: rooms))
        let actual = try await PushRuleSync.read(homeserver: "https://hs.invalid", accessToken: "erfunden", with: server.transport)
        let plan = PushRuleSync.Plan(actual: actual, target: target)
        #expect(await PushRuleSync.run(plan, homeserver: "https://hs.invalid", accessToken: "erfunden", with: server.transport).isClean)
    }

    private func appRules(_ server: FakeRuleServer) -> Set<String> {
        // Room rules only: the global reaction rule is no room rule and is judged by its own test.
        Set((server.ids("override") + server.ids("underride"))
            .filter { !$0.hasPrefix(".m.") && $0 != PushRuleSync.reactionsRuleID })
    }

    @Test func anOldBuildLeavesTheRulesOfTheFinerChoicesAlone() async throws {
        let server = FakeRuleServer()
        let policy = everything
        try await runNew(policy, on: server)
        let silent: Set<String> = [fineID("!sl"), fineID("!tg")]
        #expect(appRules(server) == silent)

        let old = try #require(Build8Policy(encoded: try policy.encoded()))
        try await Build8Rules.run(rooms: rooms, policy: old, index: index(for: rooms), on: server)
        #expect(appRules(server) == silent) // nothing removed, the chat that always notifies not silenced

        let writes = server.writes.count
        try await runNew(policy, on: server)
        #expect(server.writes.count == writes) // and the two do not chase each other
    }

    @Test func rulesEveryBuildAgreesOnStayWhereAnOldBuildKnowsThem() async throws {
        let server = FakeRuleServer()
        var policy = NotificationPolicy()
        policy.set(.signal, on: false)
        policy.set(.group, in: .telegram, on: false)
        try await runNew(policy, on: server)
        #expect(appRules(server) == [quietID("!sg"), fineID("!tg")])
        let old = try #require(Build8Policy(encoded: try policy.encoded()))
        let plan = Build8Rules.requests(rooms: rooms, policy: old, index: index(for: rooms), on: server)
        #expect(plan.deletions.isEmpty && plan.additions.isEmpty)
    }

    @Test func aSavedChoiceOfAnOldBuildBecomesARuleAndTheFinerOnesStay() async throws {
        let server = FakeRuleServer()
        var policy = NotificationPolicy()
        policy.set(.group, in: .telegram, on: false)
        try await runNew(policy, on: server)
        var old = try #require(Build8Policy(encoded: try policy.encoded()))
        old.set(.signal, on: false)
        old.updatedAt = 400
        try await Build8Rules.run(rooms: rooms, policy: old, index: index(for: rooms), on: server)
        #expect(appRules(server) == [quietID("!sg"), fineID("!tg")])

        let back = try #require(NotificationPolicy(encoded: try old.encoded()))
        let writes = server.writes.count
        try await runNew(back, on: server)
        #expect(server.writes.count == writes)
    }

    @Test func theFirstNewBuildChangesNothingInAnOldBuildsRules() async throws {
        let server = FakeRuleServer()
        var old = Build8Policy()
        old.set(.signal, on: false)
        old.set(.group, on: false)
        try await Build8Rules.run(rooms: rooms, policy: old, index: index(for: rooms), on: server)
        let before = appRules(server)
        #expect(before.count == rooms.count)
        let writes = server.writes.count
        try await runNew(try #require(NotificationPolicy(encoded: try old.encoded())), on: server)
        #expect(server.writes.count == writes)
        #expect(appRules(server) == before)
    }

    @Test func aResetOnAnOldBuildIsFinishedByTheNewOne() async throws {
        let server = FakeRuleServer()
        try await runNew(everything, on: server)
        let reset = Build8Policy()
        try await Build8Rules.run(rooms: rooms, policy: reset, index: index(for: rooms), on: server)
        #expect(!appRules(server).isEmpty) // it cannot see these
        try await runNew(try #require(NotificationPolicy(encoded: try reset.encoded())), on: server)
        #expect(appRules(server).isEmpty)
    }

    /// The first always-notifying chat hides the plain switches, so their rules move out of the old build's sight.
    @Test func hidingTheSwitchesMovesTheirRulesAndNothingIsLeftBehind() async throws {
        let server = FakeRuleServer()
        var policy = NotificationPolicy()
        policy.set(.slack, on: false)
        try await runNew(policy, on: server)
        #expect(appRules(server) == [quietID("!immer"), quietID("!sl")])
        policy.setAlwaysNotifies("!immer", on: true)
        try await runNew(policy, on: server)
        #expect(appRules(server) == [fineID("!sl")])
        policy.setAlwaysNotifies("!immer", on: false)
        try await runNew(policy, on: server)
        #expect(appRules(server) == [quietID("!immer"), quietID("!sl")])
    }
}
