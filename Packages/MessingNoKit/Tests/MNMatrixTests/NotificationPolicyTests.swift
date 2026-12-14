import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func room(_ id: String = "!r", _ network: Network = .whatsapp, group: Bool = false, followed: Bool = false, status: Bool = false,
                  encrypted: Bool = false, unread: Int = 1, mentions: Int = 0, muted: Bool = false, archived: Bool = false) -> RoomSummary {
    var room = RoomSummary(id: id, name: "Raum", network: network, preview: "Text", lastSender: "Anna", timestamp: Date(),
                           unread: unread, mentions: mentions, isDirect: !group, isEncrypted: encrypted, isArchived: archived, isMuted: muted)
    room.isGroup = group
    room.isFollowedByDetection = followed
    room.isStatusFeed = status
    return room
}

private func policy(_ change: (inout NotificationPolicy) -> Void) -> NotificationPolicy {
    var policy = NotificationPolicy()
    change(&policy)
    return policy
}

@Suite struct NotificationPolicyDecisionTests {
    private func followed() -> RoomSummary {
        var room = room(group: true)
        room.isFollowed = true
        return room
    }

    @Test func typesFollowTheRoomAsItsRowShowsIt() {
        #expect(NotificationPolicy.type(of: room()) == .direct)
        #expect(NotificationPolicy.type(of: room(group: true)) == .group)
        #expect(NotificationPolicy.type(of: followed()) == .followed)
        #expect(NotificationPolicy.type(of: room(group: true, status: true)) == .status)
        // `other`: neither direct nor group.
        var other = room()
        other.isDirect = false
        #expect(NotificationPolicy.type(of: other) == .direct)
    }

    @Test func nothingSwitchedOffAllowsEverythingAndAsksForNoRule() {
        let rooms = [room(), room(group: true), followed(), room(status: true), room("!r", .matrix)]
        for room in rooms {
            #expect(NotificationPolicy().allowsLocally(room, mentioned: false))
            #expect(NotificationPolicy().pushRule(for: room) == nil)
        }
        #expect(NotificationPolicy().isDefault)
    }

    @Test func aServiceSwitchedOffSilencesEverythingInIt() {
        let off = policy { $0.set(.whatsapp, on: false) }
        #expect(!off.allowsLocally(room(group: true), mentioned: true))
        #expect(off.pushRule(for: room(group: true)) == .override)
        #expect(off.pushRule(for: room(group: true, encrypted: true)) == .override)
        #expect(off.allowsLocally(room("!r", .telegram), mentioned: false))
        #expect(off.pushRule(for: room("!r", .telegram)) == nil)
    }

    @Test func aTypeSwitchedOffLetsTheOthersThrough() {
        let off = policy { $0.set(.direct, on: false) }
        #expect(!off.allowsLocally(room(), mentioned: false))
        #expect(off.pushRule(for: room()) == .override)
        #expect(off.allowsLocally(room(group: true), mentioned: false))
        #expect(off.pushRule(for: room(group: true)) == nil)
    }

    @Test func aMentionBreaksThroughAGroupWithoutNotifications() {
        let off = policy { $0.set(.group, on: false) }
        #expect(!off.allowsLocally(room(group: true), mentioned: false))
        #expect(off.allowsLocally(room(group: true), mentioned: true))
        #expect(off.pushRule(for: room(group: true)) == .underride)
    }

    @Test func aMentionMeansNothingInADirectChatOrAStatusFeed() {
        let off = policy {
            $0.set(.direct, on: false)
            $0.set(.status, on: false)
        }
        #expect(!off.allowsLocally(room(), mentioned: true))
        #expect(!off.allowsLocally(room(status: true), mentioned: true))
        #expect(off.pushRule(for: room(encrypted: true)) == .override)
    }

    @Test func withMentionsOffAGroupStaysSilent() {
        let off = policy {
            $0.set(.group, on: false)
            $0.mentionsBreakThrough = false
        }
        #expect(!off.allowsLocally(room(group: true), mentioned: true))
        #expect(off.pushRule(for: room(group: true)) == .override)
        #expect(off.pushRule(for: room(group: true, encrypted: true)) == .override)
    }

    /// The server cannot see a mention there, a rule would swallow it.
    @Test func anEncryptedGroupStaysLoudOnPushWhileMentionsMayBreakThrough() {
        let off = policy { $0.set(.group, on: false) }
        let encrypted = room(group: true, encrypted: true)
        #expect(off.pushRule(for: encrypted) == nil)
        #expect(off.staysLoudOnPush(encrypted))
        #expect(!off.allowsLocally(encrypted, mentioned: false))
        #expect(off.allowsLocally(encrypted, mentioned: true))
        #expect(!off.staysLoudOnPush(room(group: true)))
    }

    @Test func followedChatsHaveASwitchOfTheirOwn() {
        let off = policy { $0.set(.followed, on: false) }
        #expect(!off.allowsLocally(followed(), mentioned: false))
        #expect(off.pushRule(for: followed()) == .underride)
        #expect(off.allowsLocally(room(group: true), mentioned: false))
    }

    @Test func aStatusFeedCountsAsStatusWhateverItsMembersAre() {
        let off = policy { $0.set(.group, on: false) }
        #expect(off.pushRule(for: room(group: true, status: true)) == nil)
    }

    // MARK: Service × type

    /// The user's own example: groups of one service report, those of another do not.
    @Test func aServiceCanTurnOneTypeOff() {
        let telegramGroupsOff = policy { $0.set(.group, in: .telegram, on: false) }
        let whatsapp = room(group: true), telegram = room("!t", .telegram, group: true)
        #expect(telegramGroupsOff.allowsLocally(whatsapp, mentioned: false))
        #expect(telegramGroupsOff.pushRule(for: whatsapp) == nil)
        #expect(!telegramGroupsOff.allowsLocally(telegram, mentioned: false))
        #expect(telegramGroupsOff.pushRule(for: telegram) == .underride)
        #expect(telegramGroupsOff.allowsLocally(room("!d", .telegram), mentioned: false))
        #expect(telegramGroupsOff.isOn(.group)) // the plain switch stays as it was
    }

    @Test func aServiceCanKeepATypeTheSwitchTurnedOff() {
        let groupsOnlyInWhatsApp = policy {
            $0.set(.group, on: false)
            $0.set(.group, in: .whatsapp, on: true)
        }
        #expect(groupsOnlyInWhatsApp.allowsLocally(room(group: true), mentioned: false))
        #expect(groupsOnlyInWhatsApp.pushRule(for: room(group: true)) == nil)
        #expect(!groupsOnlyInWhatsApp.allowsLocally(room("!t", .telegram, group: true), mentioned: false))
        #expect(groupsOnlyInWhatsApp.pushRule(for: room("!t", .telegram, group: true)) == .underride)
    }

    @Test func aFinerChoiceFollowsTheRulesOfThePlainSwitch() {
        let off = policy { $0.set(.group, in: .telegram, on: false) }
        let encrypted = room("!e", .telegram, group: true, encrypted: true)
        #expect(off.allowsLocally(room("!t", .telegram, group: true), mentioned: true)) // a mention breaks through
        #expect(off.pushRule(for: encrypted) == nil) // and an encrypted group stays loud on the phone
        #expect(off.staysLoudOnPush(encrypted))
        var strict = off
        strict.mentionsBreakThrough = false
        #expect(strict.pushRule(for: encrypted) == .override)
        #expect(!strict.allowsLocally(room("!t", .telegram, group: true), mentioned: true))
        #expect(policy { $0.set(.direct, in: .telegram, on: false) }.pushRule(for: room("!d", .telegram)) == .override)
    }

    @Test func aFinerChoiceEqualToTheSwitchIsNotKept() {
        var choice = NotificationPolicy()
        choice.set(.group, in: .telegram, on: false)
        #expect(choice.hasOwnChoices(in: .telegram) && !choice.isDefault)
        choice.set(.group, in: .telegram, on: true)
        #expect(!choice.hasOwnChoices(in: .telegram))
        #expect(choice.isDefault)
    }

    @Test func aServiceSwitchedOffBeatsItsFinerChoices() {
        let off = policy {
            $0.set(.telegram, on: false)
            $0.set(.group, on: false)
            $0.set(.group, in: .telegram, on: true)
        }
        #expect(!off.allowsLocally(room("!t", .telegram, group: true), mentioned: true))
        #expect(off.pushRule(for: room("!t", .telegram, group: true)) == .override)
    }

    // MARK: Always notify

    @Test func aChatCanNotifyAgainstEverySwitch() {
        let off = policy {
            $0.set(.telegram, on: false)
            $0.set(.group, on: false)
            $0.set(.direct, on: false)
            $0.mentionsBreakThrough = false
            $0.setAlwaysNotifies("!t", on: true)
        }
        #expect(off.allowsLocally(room("!t", .telegram, group: true), mentioned: false))
        #expect(off.pushRule(for: room("!t", .telegram, group: true)) == nil)
        #expect(!off.staysLoudOnPush(room("!t", .telegram, group: true)))
        #expect(!off.allowsLocally(room("!anderer", .telegram, group: true), mentioned: false))
    }

    @Test func alwaysNotifyAloneIsNoDefault() {
        #expect(!policy { $0.setAlwaysNotifies("!a", on: true) }.isDefault)
        #expect(policy { $0.setAlwaysNotifies("!a", on: true); $0.setAlwaysNotifies("!a", on: false) }.isDefault)
    }
}

@Suite struct NotificationPolicyStorageTests {
    @Test func survivesTheWayBetweenDevices() throws {
        let policy = policy {
            $0.set(.slack, on: false)
            $0.set(.group, on: false)
            $0.mentionsBreakThrough = false
            $0.updatedAt = 42
        }
        let decoded = try #require(NotificationPolicy(encoded: try policy.encoded()))
        #expect(decoded == policy)
    }

    @Test func whatABuildDoesNotKnowSurvivesASave() throws {
        let json = #"{"version":1,"updated_at":5,"off_services":["neu"],"off_kinds":["neu"]}"#
        let decoded = try #require(NotificationPolicy(encoded: Data(json.utf8)))
        #expect(decoded.mentionsBreakThrough)
        let again = try #require(String(data: try decoded.encoded(), encoding: .utf8))
        #expect(again.contains("off_services\":[\"neu\"]") && again.contains("off_kinds\":[\"neu\"]"))
    }

    @Test func theFinerChoicesSurviveTheWayBetweenDevices() throws {
        let policy = policy {
            $0.set(.group, on: false)
            $0.set(.group, in: .whatsapp, on: true)
            $0.set(.direct, in: .telegram, on: false)
            $0.setAlwaysNotifies("!a:mn.test", on: true)
            $0.updatedAt = 42
        }
        #expect(try NotificationPolicy(encoded: try policy.encoded()) == policy)
    }

    @Test func nothingChosenStaysTheSameEventToTheByte() throws {
        let json = try #require(String(data: try NotificationPolicy().encoded(), encoding: .utf8))
        #expect(json == #"{"mentions":true,"off_kinds":[],"off_services":[],"updated_at":0,"version":1}"#)
    }

    @Test func anEventItCannotReadIsLeftAlone() {
        #expect(NotificationPolicy(encoded: Data("kaputt".utf8)) == nil)
        #expect(NotificationPolicy(encoded: Data(#"{"version":2,"updated_at":5}"#.utf8)) == nil)
    }

    @Test func aNewValueIsNewerAlsoAgainstAClockAhead() {
        let ahead = policy { $0.updatedAt = 9_000_000_000_000 }
        #expect(NotificationPolicy().advanced(from: ahead).updatedAt == 9_000_000_000_001)
        #expect(NotificationPolicy().advanced(from: nil, now: Date(timeIntervalSince1970: 2)).updatedAt == 2000)
    }

    @MainActor @Test func preferencesSavedBeforeThisExistedStillLoad() throws {
        let suite = Testsuite.name("policy")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let old = #"{"snoozes":{},"scheduled":[],"profiles":[],"personLinks":{"!r":"anna"},"followChoices":{"!f":true}}"#
        defaults.set(Data(old.utf8), forKey: "messingno.inbox.preferences")

        let loaded = InboxPreferences(defaults: defaults)
        #expect(loaded.notificationPolicy == nil)
        #expect(loaded.personLinks["!r"] == "anna")
        #expect(loaded.followChoices["!f"] == true)

        loaded.notificationPolicy = policy { $0.set(.signal, on: false) }
        loaded.setFollowChoice("!g", false)
        let again = InboxPreferences(defaults: defaults)
        #expect(again.notificationPolicy?.isOn(.signal) == false)
        #expect(again.followChoices["!g"] == false)
    }
}

/// The way a message takes on this device, with real rooms in the real model.
@MainActor @Suite struct LocalNotificationTests {
    private let suite = Testsuite.name("notify")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-notify-\(UUID().uuidString)")

    private func notified(_ rooms: [RoomSummary], policy: NotificationPolicy? = nil, snoozed: String? = nil,
                          previous: [RoomSummary] = [], unknown: Set<String> = [], heard: Bool = true) throws -> [String] {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        var index = BridgeRoomIndex()
        for room in rooms where !unknown.contains(room.id) { index.set(room.network == .matrix ? nil : .groupDM, for: room.id) }
        defaults.set(try JSONEncoder().encode(index), forKey: "messingno.bridgeRooms.v1")
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: directory, defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
        inbox.preferences.notificationPolicy = policy
        inbox.policyHeardFromServer = heard
        if let snoozed { inbox.preferences.snooze(snoozed, until: Date().addingTimeInterval(3600)) }
        var seen: [String] = []
        inbox.onNotify = { roomID, _, _, _, _ in seen.append(roomID) }
        inbox.show(rooms)
        inbox.notifyAboutNewMessages(previous: Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) }))
        return seen
    }

    @Test func aRoomNotYetCertainStillNotifies() throws {
        var off = NotificationPolicy()
        off.set(.group, on: false)
        #expect(try notified([room("!g", group: true)], policy: off, unknown: ["!g"]) == ["!g"])
        var unsure = room("!h", group: true)
        unsure.isKnownWell = false
        #expect(try notified([unsure], policy: off) == ["!h"])
    }

    @Test func withoutASettingEverythingStaysAsItWas() throws {
        let rooms = [room("!d"), room("!g", group: true), room("!e", group: true, encrypted: true), room("!m", .matrix)]
        #expect(try notified(rooms) == ["!d", "!g", "!e", "!m"])
    }

    @Test func anOldCopySilencesNothingBeforeTheServerAnswered() throws {
        var off = NotificationPolicy()
        off.set(.whatsapp, on: false)
        #expect(try notified([room("!w")], policy: off, heard: false) == ["!w"])
    }

    @Test func aServiceOff() throws {
        let off = policy { $0.set(.whatsapp, on: false) }
        #expect(try notified([room("!w"), room("!t", .telegram)], policy: off) == ["!t"])
    }

    @Test func aTypeOff() throws {
        let off = policy { $0.set(.group, on: false) }
        #expect(try notified([room("!g", group: true), room("!d")], policy: off) == ["!d"])
    }

    @Test func aMentionBreaksThrough() throws {
        let off = policy { $0.set(.group, on: false) }
        #expect(try notified([room("!g", group: true, mentions: 1)], policy: off) == ["!g"])
    }

    @Test func anOldMentionDoesNot() throws {
        let off = policy { $0.set(.group, on: false) }
        let earlier = room("!g", group: true, unread: 0, mentions: 1)
        #expect(try notified([room("!g", group: true, mentions: 1)], policy: off, previous: [earlier]).isEmpty)
    }

    @Test func mutedStaysSilentAlsoForAMention() throws {
        let off = policy { $0.set(.group, on: false) }
        #expect(try notified([room("!g", group: true, mentions: 1, muted: true)], policy: off).isEmpty)
        #expect(try notified([room("!g", group: true, mentions: 1, muted: true)]).isEmpty)
    }

    @Test func archivedStaysSilentAlsoForAMention() throws {
        #expect(try notified([room("!g", group: true, mentions: 1, archived: true)], policy: NotificationPolicy()).isEmpty)
    }

    @Test func snoozedStaysSilentAlsoForAMention() throws {
        #expect(try notified([room("!g", group: true, mentions: 1)], policy: NotificationPolicy(), snoozed: "!g").isEmpty)
    }

    /// WhatsApp groups report, Telegram groups do not, one group is muted, one chat reports although all is off.
    @Test func theUsersOwnExample() throws {
        let choice = policy {
            $0.set(.group, in: .telegram, on: false)
            $0.set(.slack, on: false)
            $0.setAlwaysNotifies("!immer", on: true)
        }
        let rooms = [room("!wa", group: true), room("!tg", .telegram, group: true), room("!stumm", group: true, muted: true),
                     room("!immer", .slack, group: true), room("!still", .slack, group: true)]
        #expect(try notified(rooms, policy: choice) == ["!wa", "!immer"])
    }

    @Test func aMuteGoesBeforeAlwaysNotify() throws {
        let always = policy { $0.setAlwaysNotifies("!g", on: true) }
        #expect(try notified([room("!g", group: true, muted: true)], policy: always).isEmpty)
    }
}
