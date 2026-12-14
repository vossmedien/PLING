import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// The one silence rule: a service or the whole app stays quiet for a while, then the earlier choice applies again.
private func room(_ id: String = "!r", _ network: Network = .whatsapp, group: Bool = false,
                  muted: Bool = false, encrypted: Bool = false) -> RoomSummary {
    var room = RoomSummary(id: id, name: "Raum", network: network, preview: "Text", lastSender: "Anna",
                           timestamp: Date(), unread: 3, mentions: 0, isDirect: !group, isEncrypted: encrypted,
                           isArchived: false, isMuted: muted)
    room.isGroup = group
    return room
}

private let jetzt = Date(timeIntervalSince1970: 1_800_000_000)
private func spaeter(_ stunden: Double) -> Date { jetzt.addingTimeInterval(stunden * 3600) }

@Suite struct StummRegelTests {
    @Test func aMutedServiceStaysQuietAndAsksForAnOverrideRule() {
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: spaeter(1))
        #expect(!policy.allowsLocally(room(), mentioned: true, at: jetzt))
        #expect(!policy.allowsLocally(room(group: true), mentioned: true, at: jetzt))
        #expect(policy.pushRule(for: room(), at: jetzt) == .override)
        #expect(policy.pushRule(for: room(group: true, encrypted: true), at: jetzt) == .override)
        // Another service keeps its own choice.
        #expect(policy.allowsLocally(room("!t", .telegram), mentioned: false, at: jetzt))
        #expect(policy.pushRule(for: room("!t", .telegram), at: jetzt) == nil)
        #expect(!policy.isDefault(at: jetzt))
    }

    @Test func aMuteGoesBeforeAlwaysNotify() {
        var policy = NotificationPolicy()
        policy.setAlwaysNotifies("!r", on: true)
        policy.mute(.whatsapp, until: spaeter(1))
        #expect(!policy.allowsLocally(room(), mentioned: true, at: jetzt))
        #expect(policy.pushRule(for: room(), at: jetzt) == .override)
    }

    @Test func theWholeAppCanBeMuted() {
        var policy = NotificationPolicy()
        policy.muteEverything(until: spaeter(1))
        for network in [Network.whatsapp, .telegram, .matrix] {
            #expect(!policy.allowsLocally(room("!x", network), mentioned: true, at: jetzt))
            #expect(policy.pushRule(for: room("!x", network), at: jetzt) == .override)
        }
        #expect(policy.isEverythingMuted(at: jetzt))
        #expect(policy.nextMuteEnd(at: jetzt) == spaeter(1))
    }

    /// After the end the earlier choice stands, not "everything on": no setting is lost.
    @Test func afterTheEndTheEarlierChoiceAppliesAgain() {
        var policy = NotificationPolicy()
        policy.set(.telegram, on: false)
        policy.set(.group, on: false)
        policy.mute(.telegram, until: spaeter(1))
        #expect(!policy.allowsLocally(room("!t", .telegram), mentioned: false, at: jetzt))
        let danach = spaeter(1.001)
        // The service switch is still off, the group switch too, and the mute no longer adds anything.
        #expect(!policy.allowsLocally(room("!t", .telegram), mentioned: false, at: danach))
        #expect(policy.isMuted(.telegram, at: danach) == false)
        #expect(policy.pushRule(for: room("!t2", .telegram, group: true), at: danach) == .override)
        // Another service that was never muted is untouched.
        #expect(policy.allowsLocally(room("!w", .whatsapp), mentioned: false, at: danach))
    }

    @Test func anEndedMuteDropsOutOfTheStoredValue() {
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: spaeter(-1))
        policy.mute(.telegram, until: spaeter(2))
        policy.updatedAt = 9
        let sauber = policy.withoutEndedMutes(at: jetzt)
        #expect(sauber.mute(.whatsapp, at: jetzt) == nil)
        #expect(sauber.mute(.telegram, at: jetzt) != nil)
        // An ended mute alone leaves nothing behind, so no rule is written for it.
        var nurAbgelaufen = NotificationPolicy()
        nurAbgelaufen.mute(.whatsapp, until: spaeter(-1))
        #expect(nurAbgelaufen.withoutEndedMutes(at: jetzt).isDefault(at: jetzt))
    }

    @Test func theNextEndIsTheEarliestFutureOne() {
        var policy = NotificationPolicy()
        #expect(policy.nextMuteEnd(at: jetzt) == nil)
        policy.mute(.whatsapp, until: spaeter(8))
        policy.mute(.telegram, until: spaeter(1))
        policy.muteEverything(until: spaeter(4))
        #expect(policy.nextMuteEnd(at: jetzt) == spaeter(1))
        // A mute without an end never wakes the timer.
        var open = NotificationPolicy()
        open.mute(.signal, until: nil)
        #expect(open.nextMuteEnd(at: jetzt) == nil)
        #expect(open.isMuted(.signal, at: spaeter(1000)))
    }

    @Test func aMuteTravelsBetweenDevicesAndSurvivesTheWay() throws {
        var policy = NotificationPolicy()
        policy.mute(.whatsapp, until: Date(timeIntervalSince1970: 1_800_003_600))
        policy.mute(.slack, until: nil)
        policy.muteEverything(until: Date(timeIntervalSince1970: 1_800_007_200))
        policy.updatedAt = 42
        let decoded = try #require(NotificationPolicy(encoded: try policy.encoded()))
        #expect(decoded == policy)
        #expect(decoded.mute(.whatsapp, at: jetzt)?.endsAt == policy.mute(.whatsapp, at: jetzt)?.endsAt)
        #expect(decoded.mute(.slack, at: jetzt)?.endsAt == nil)
        #expect(decoded.isEverythingMuted(at: jetzt))
    }

    @Test func withoutAMuteTheEventStaysTheSameToTheByte() throws {
        let json = try #require(String(data: try NotificationPolicy().encoded(), encoding: .utf8))
        #expect(json == #"{"mentions":true,"off_kinds":[],"off_services":[],"updated_at":0,"version":1}"#)
    }
}

/// The badge follows the silence: a muted service is not in the icon, its tile keeps its own number.
@Suite struct StummAbzeichenTests {
    @Test func aMutedServiceIsNotInTheBadge() {
        let rooms = [room("!w"), room("!t", .telegram, group: true)]
        let alle = BadgeRule.state(rooms, snoozed: { _ in false })
        #expect(alle.count == 6)
        let ohneWhatsApp = BadgeRule.state(rooms, snoozed: { _ in false }, silenced: [.whatsapp])
        #expect(ohneWhatsApp.count == 3)
        #expect(!ohneWhatsApp.rooms.contains("!w"))
        // A push that still arrives for the silenced service must not raise the icon either.
        #expect(ohneWhatsApp.silenced.contains("!w"))
        // The tile's own number stays available, only the app badge leaves it out.
        #expect(BadgeRule.entryCounts(rooms, snoozed: { _ in false })[ServiceLoginRef(network: .whatsapp)] == 3)
    }

    @Test func aMutedAppHasNoBadgeAtAll() {
        let rooms = [room("!w"), room("!t", .telegram)]
        let stumm = BadgeRule.state(rooms, snoozed: { _ in false }, everythingSilenced: true)
        #expect(stumm.count == 0)
        #expect(stumm.rooms.isEmpty)
        #expect(stumm.silenced == Set(rooms.map(\.id)))
    }

    /// A room can be under the app's and its service's silence; the later end keeps it quiet.
    @Test func theLaterEndWinsWhenAppAndServiceAreSilenced() {
        let rooms = [room("!w")]
        let kurz = Date(timeIntervalSince1970: 1000)
        let lang = Date(timeIntervalSince1970: 2000)
        let stumm = BadgeRule.state(rooms, snoozed: { _ in false }, silenced: [.whatsapp],
                                    everythingSilenced: true,
                                    silenceEnd: { _ in lang }, appSilenceEnd: kurz)
        #expect(stumm.silencedUntil["!w"] == lang)
        // The app's short silence ends, the service's long one keeps the room out of the icon.
        #expect(MitteilungsPush.pushBadge(saved: stumm, room: "!w", now: kurz.addingTimeInterval(1)) == stumm.count)
        #expect(MitteilungsPush.pushBadge(saved: stumm, room: "!w", now: lang.addingTimeInterval(1)) == stumm.count + 1)
    }

    /// Two services can be silenced for different times: one end must not lift the other.
    @Test func eachSilencedServiceKeepsItsOwnEnd() {
        let rooms = [room("!w"), room("!t", .telegram)]
        let ende = Date(timeIntervalSince1970: 1000)
        let stumm = BadgeRule.state(rooms, snoozed: { _ in false }, silenced: [.whatsapp, .telegram],
                                    silenceEnd: { $0 == .whatsapp ? ende : nil })
        #expect(stumm.silenced == ["!w", "!t"])
        #expect(stumm.silencedUntil["!w"] == ende)
        #expect(stumm.silencedUntil["!t"] == .distantFuture)
        // After WhatsApp's end a push for it counts again; Telegram stays silent.
        #expect(MitteilungsPush.pushBadge(saved: stumm, room: "!w", now: Date(timeIntervalSince1970: 2000)) == stumm.count + 1)
        #expect(MitteilungsPush.pushBadge(saved: stumm, room: "!t", now: Date(timeIntervalSince1970: 2000)) == stumm.count)
        #expect(MitteilungsPush.pushBadge(saved: stumm, room: "!t", now: ende) == stumm.count)
    }
}

/// The rule reaches the model: one login shows no name under the service, two do.
@MainActor @Suite struct KontokennungModelTests {
    /// Every login with a chat of its own: only such a login is a tile, and only tiles count for the name rule.
    private func inbox(_ logins: [BridgeLogin], network: Network = .whatsapp) -> InboxModel {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-kontokennung"))
        inbox.takeBridgeLogins([network.rawValue: logins])
        inbox.labSeed(rooms: logins.map { login in
            var raum = RoomSummary(id: "!\(login.loginID):hs.invalid", name: "Demo", network: network, preview: "")
            raum.loginID = login.loginID
            return raum
        })
        return inbox
    }

    @Test func aLoginWithoutChatsDoesNotNameTheOther() {
        let inbox = InboxModel(defaults: Testsuite.defaults("mn-kontokennung"))
        inbox.takeBridgeLogins([Network.whatsapp.rawValue: [
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "+491622838535"),
            BridgeLogin(network: .whatsapp, loginID: "alt", remoteName: "Altes Konto"),
        ]])
        var raum = RoomSummary(id: "!a:hs.invalid", name: "Demo", network: .whatsapp, preview: "")
        raum.loginID = "a"
        inbox.labSeed(rooms: [raum])
        #expect(inbox.accountLabel(for: ServiceLoginRef(network: .whatsapp, loginID: "a")) == nil)
    }

    @Test func aSingleLoginIsNotNamedUnderTheService() {
        let inbox = inbox([BridgeLogin(network: .whatsapp, loginID: "491622838535", remoteName: "+491622838535")])
        let entry = ServiceLoginRef(network: .whatsapp, loginID: "491622838535")
        #expect(inbox.accountLabel(for: entry) == nil)
        #expect(inbox.displayName(for: entry) == "WhatsApp")
    }

    @Test func twoLoginsAreNamedToTellThemApart() {
        let inbox = inbox([
            BridgeLogin(network: .whatsapp, loginID: "a", remoteName: "+491622838535"),
            BridgeLogin(network: .whatsapp, loginID: "b", remoteName: "Arbeit"),
        ])
        #expect(inbox.accountLabel(for: ServiceLoginRef(network: .whatsapp, loginID: "a")) == "…8535")
        #expect(inbox.accountLabel(for: ServiceLoginRef(network: .whatsapp, loginID: "b")) == "Arbeit")
        #expect(inbox.displayName(for: ServiceLoginRef(network: .whatsapp, loginID: "b")) == "Arbeit")
    }

    @Test func aWorkspaceNameStandsBeforeTheNumber() {
        let inbox = inbox([
            BridgeLogin(network: .whatsapp, loginID: "491622838535", remoteName: "+49 162 2838535"),
            BridgeLogin(network: .whatsapp, loginID: "491622838536", remoteName: "49 162 2838536"),
        ])
        #expect(inbox.accountLabel(for: ServiceLoginRef(network: .whatsapp, loginID: "491622838535")) == "…8535")
        let slack = self.inbox([
            BridgeLogin(network: .slack, loginID: "t01-u1", remoteName: "vossmedien.slack.com"),
            BridgeLogin(network: .slack, loginID: "t01-u2", remoteName: "+491622838535"),
        ], network: .slack)
        #expect(slack.accountLabel(for: ServiceLoginRef(network: .slack, loginID: "t01-u1")) == "vossmedien")
        #expect(slack.accountLabel(for: ServiceLoginRef(network: .slack, loginID: "t01-u2")) == "…8535")
    }
}

/// A silence that ended while the app was closed is cleaned up at the next run, so the server rule goes with it.
@MainActor @Suite struct StummAblaufTests {
    @Test func aSilenceThatEndedWhileTheAppWasClosedIsGoneAtTheNextRun() async throws {
        let suite = Testsuite.name("stumm-ablauf")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(defaults: defaults)
        inbox.labSeedSilence(.whatsapp, until: Date().addingTimeInterval(-1))
        #expect(!inbox.isSilenced(.whatsapp))
        let vorher = try #require(inbox.preferences.notificationPolicy)
        #expect(vorher.withoutEndedMutes() != vorher)
        await inbox.expireSilencesIfNeeded()
        #expect(inbox.notificationPolicy.isDefault(at: Date()))
        let nachher = try #require(inbox.preferences.notificationPolicy)
        #expect(nachher.withoutEndedMutes() == nachher)
    }

    @Test func aRunningSilenceStaysAndItsEndIsKnown() async throws {
        let suite = Testsuite.name("stumm-ablauf")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(defaults: defaults)
        inbox.labSeedSilence(.whatsapp, until: Date().addingTimeInterval(1800))
        await inbox.expireSilencesIfNeeded()
        #expect(inbox.isSilenced(.whatsapp))
        #expect(inbox.notificationPolicy.nextMuteEnd() != nil)
        #expect(inbox.silence(.whatsapp) != nil)
    }

    /// The icon must follow the silence at once, not only after the next unread change.
    @Test func aSilenceMovesTheBadgeRightAway() throws {
        let suite = Testsuite.name("stumm-ablauf")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(defaults: defaults)
        var meldungen = 0
        inbox.preferences.onBadgeChange = { meldungen += 1 }
        inbox.labSeedSilence(.whatsapp, until: Date().addingTimeInterval(600))
        #expect(meldungen > 0)
    }

    /// A choice on an old copy would overwrite the other device's; without the server answer nothing is saved.
    @Test func withoutTheServerAnswerNoSilenceIsChosen() async throws {
        let suite = Testsuite.name("stumm-ablauf")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = InboxModel(defaults: defaults)
        await inbox.silence(.whatsapp, until: Date().addingTimeInterval(600))
        #expect(inbox.preferences.notificationPolicy == nil)
        #expect(inbox.errorMessage != nil)
    }
}

