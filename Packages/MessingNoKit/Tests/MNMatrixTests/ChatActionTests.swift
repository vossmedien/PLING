import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private func facts(_ network: Network, direct: Bool = false, group: Bool = false, status: Bool = false,
                   followed: Bool = false, invite: Bool = false, favourite: Bool = false, muted: Bool = false,
                   archived: Bool = false, bridge: BridgeRoomInfo? = nil) -> ChatActionFacts {
    ChatActionFacts(network: network, isDirect: direct, isGroup: group, isStatusFeed: status, isFollowed: followed,
                    isInvite: invite, isFavourite: favourite, isMuted: muted, isArchived: archived, bridge: bridge)
}

private func reach(_ action: ChatAction, _ facts: ChatActionFacts) -> ChatActionReach {
    ChatActionCatalog.capability(action, in: facts).reach
}

@Suite struct ChatActionCatalogTests {
    @Test func readingWorksForEveryService() {
        for network in [Network.whatsapp, .signal, .telegram, .slack, .messenger, .instagram, .matrix] {
            #expect(reach(.markRead, facts(network, direct: true)) == .network, "\(network)")
        }
    }

    @Test func aServiceWithoutReceiptsOnlyMarksReadHere() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(readReceipts: false))
        #expect(reach(.markRead, facts(.slack, direct: true, bridge: bridge)) == .matrixOnly)
    }

    @Test func pinAndArchiveStayInPling() {
        for network in [Network.whatsapp, .signal, .telegram, .slack, .messenger, .instagram, .matrix] {
            for action in [ChatAction.pin, .unpin, .archive, .unarchive] {
                #expect(reach(action, facts(network, group: true)) == .matrixOnly, "\(network) \(action)")
            }
        }
    }

    @Test func muteReachesTheThreeServicesWithAHandler() {
        for network in [Network.whatsapp, .telegram, .instagram] {
            for action in [ChatAction.mute, .unmute] {
                let capability = ChatActionCatalog.capability(action, in: facts(network, direct: true))
                #expect(capability.reach == .network, "\(network) \(action)")
                #expect(capability.note.contains(network.displayName), "\(network) \(action)")
                #expect(capability.note.contains("Matrix-Pushregel"), "\(network) \(action)")
                #expect(capability.reachLabel == nil, "\(network) \(action)")
            }
            #expect(ChatActionCatalog.capability(.mute, in: facts(network)).note.contains("erhält die Stummschaltung"),
                    "\(network)")
        }
    }

    @Test func muteStaysLocalWhereTheBridgeHasNoHandler() {
        for network in [Network.signal, .messenger, .slack, .matrix] {
            for action in [ChatAction.mute, .unmute] {
                let capability = ChatActionCatalog.capability(action, in: facts(network, group: true))
                #expect(capability.reach == .matrixOnly, "\(network) \(action)")
                #expect(capability.reachLabel == "nur Pling", "\(network) \(action)")
                #expect(capability.note.contains("Nur in Pling"), "\(network) \(action)")
            }
        }
    }

    @Test func blockIsForDirectChatsOfTheMessengersThatImplementIt() {
        for network in [Network.whatsapp, .signal, .telegram, .messenger, .instagram] {
            #expect(reach(.block, facts(network, direct: true)) == .network, "\(network)")
            #expect(reach(.unblock, facts(network, direct: true)) == .network, "\(network)")
        }
        #expect(reach(.block, facts(.slack, direct: true)) == .missing)
        #expect(reach(.block, facts(.matrix, direct: true)) == .missing)
        #expect(reach(.block, facts(.whatsapp, group: true)) == .missing)
    }

    @Test func deleteIsMissingWhereTheBridgeHasNoHandler() {
        for network in [Network.whatsapp, .signal, .telegram, .messenger, .instagram] {
            #expect(reach(.deleteChat, facts(network, direct: true)) == .network, "\(network)")
        }
        #expect(reach(.deleteChat, facts(.slack, direct: true)) == .missing)
        #expect(reach(.deleteChat, facts(.matrix, direct: true)) == .network)
    }

    @Test func leavingADirectChatIsNotOffered() {
        for network in [Network.whatsapp, .signal, .telegram, .slack, .messenger, .instagram] {
            #expect(reach(.leave, facts(network, direct: true)) == .missing, "\(network)")
        }
    }

    @Test func leavingAGroupReachesTheService() {
        for network in [Network.whatsapp, .signal, .telegram, .slack, .messenger, .instagram] {
            let capability = ChatActionCatalog.capability(.leave, in: facts(network, group: true))
            #expect(capability.reach == .network, "\(network)")
            #expect(capability.note.contains("auch in"), "\(network)")
        }
    }

    @Test func unfollowOnlyForBroadcasts() {
        #expect(reach(.unfollow, facts(.whatsapp, status: true)) == .network)
        // A group the user merely marked as followed stays a group: leaving it is the honest action, not "entfolgen".
        let followedGroup = facts(.telegram, group: true, followed: true)
        #expect(reach(.unfollow, followedGroup) == .missing)
        #expect(reach(.leave, followedGroup) == .network)
        #expect(ChatActionCatalog.capabilities(for: followedGroup).map(\.action).contains(.leave))
        #expect(!ChatActionCatalog.capabilities(for: followedGroup).map(\.action).contains(.unfollow))
    }

    @Test func leavingNeedsAKnownGroup() {
        // Neither direct nor group: the kind is unknown, and leaving would guess.
        let unknown = facts(.whatsapp)
        #expect(reach(.leave, unknown) == .missing)
        #expect(!ChatActionCatalog.capabilities(for: unknown).map(\.action).contains(.leave))
    }

    @Test func anInviteHasNoChatToActOn() {
        for action in [ChatAction.markRead, .leave, .unfollow, .deleteChat] {
            #expect(reach(action, facts(.whatsapp, group: true, invite: true)) == .missing, "\(action)")
        }
    }

    @Test func theRoomFeaturesRefuseWhatTheBridgeCannotDo() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(deleteChat: false, blockUser: false, canLeave: false))
        #expect(reach(.deleteChat, facts(.whatsapp, direct: true, bridge: bridge)) == .missing)
        #expect(reach(.block, facts(.whatsapp, direct: true, bridge: bridge)) == .missing)
        #expect(reach(.leave, facts(.whatsapp, group: true, bridge: bridge)) == .missing)
    }

    @Test func noUnblockTakesUnblockButKeepsBlock() {
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures(blockUser: true, noUnblock: true))
        #expect(reach(.block, facts(.telegram, direct: true, bridge: bridge)) == .network)
        #expect(reach(.unblock, facts(.telegram, direct: true, bridge: bridge)) == .missing)
    }

    @Test func aMissingFlagIsNotANo() {
        // `com.beeper.room_features` without the flags says nothing, so the source-backed rule decides.
        let bridge = BridgeRoomInfo(features: BridgeRoomFeatures())
        #expect(reach(.deleteChat, facts(.instagram, direct: true, bridge: bridge)) == .network)
        #expect(reach(.block, facts(.instagram, direct: true, bridge: bridge)) == .network)
        #expect(reach(.leave, facts(.instagram, group: true, bridge: bridge)) == .network)
    }

    @Test func theMenuShowsTheStateAndLeavesOutWhatCannotWork() {
        let muted = ChatActionCatalog.capabilities(for: facts(.whatsapp, group: true, favourite: true, muted: true, archived: true))
        let actions = muted.map(\.action)
        #expect(!actions.contains(.pin) && actions.contains(.unpin))
        #expect(!actions.contains(.mute) && actions.contains(.unmute))
        #expect(!actions.contains(.archive) && actions.contains(.unarchive))
        #expect(actions.contains(.leave))
        #expect(!actions.contains(.block))

        let blocked = ChatActionCatalog.capabilities(for: facts(.signal, direct: true,
                                                               bridge: BridgeRoomInfo(userBlocked: true)))
        #expect(blocked.map(\.action).contains(.unblock))
        #expect(!blocked.map(\.action).contains(.block))
    }

    @Test func aLocalActionSaysSoInTheMenu() {
        let capability = ChatActionCatalog.capability(.archive, in: facts(.whatsapp, direct: true))
        #expect(capability.reachLabel == "nur Pling")
        #expect(ChatActionCatalog.capability(.deleteChat, in: facts(.whatsapp, direct: true)).reachLabel == nil)
    }

    @Test func theUnfollowTitleSpeaksOfABroadcastLikeItsDialog() {
        #expect(ChatAction.unfollow.title == "Broadcast entfolgen")
        #expect(ChatActionPrompt.message(.unfollow, roomName: "Raum", network: .whatsapp,
                                         facts: facts(.whatsapp, status: true)).contains("Broadcast"))
    }
}

@Suite struct ChatActionPromptTests {
    @Test func theDialogNamesServiceAndChat() {
        let message = ChatActionPrompt.message(.block, roomName: "Erfundene Person", network: .signal,
                                               facts: facts(.signal, direct: true))
        #expect(message.contains("Signal"))
        #expect(message.contains("Erfundene Person"))
        #expect(message.contains("Direktchat"))
    }

    @Test func theImplicitReceiptIsNamedWhereTheBridgeSendsOne() {
        for network in [Network.whatsapp, .signal, .messenger, .instagram] {
            let message = ChatActionPrompt.message(.deleteChat, roomName: "Raum", network: network,
                                                   facts: facts(network, direct: true))
            #expect(message.contains("als gelesen"), "\(network)")
        }
        for network in [Network.telegram, .slack, .matrix] {
            let message = ChatActionPrompt.message(.deleteChat, roomName: "Raum", network: network,
                                                   facts: facts(network, direct: true))
            #expect(!message.contains("als gelesen"), "\(network)")
        }
    }

    @Test func noBulkActionIsOffered() {
        let message = ChatActionPrompt.message(.leave, roomName: "Gruppe", network: .whatsapp,
                                               facts: facts(.whatsapp, group: true))
        #expect(message.contains("keine Sammelaktionen"))
    }

    @Test func leavingNamesTheServiceAndTheBridge() {
        let message = ChatActionPrompt.message(.leave, roomName: "Erfundene Gruppe", network: .whatsapp,
                                               facts: facts(.whatsapp, group: true))
        #expect(message.contains("Du verlässt die Gruppe auch in WhatsApp"))
        #expect(message.contains("Bridge führt das Verlassen beim Dienst aus"))
        #expect(!message.contains("Kein Push"))
    }

    @Test func aMatrixRoomHasNoBridgeInItsConfirmation() {
        let message = ChatActionPrompt.message(.leave, roomName: "Erfundener Raum", network: .matrix,
                                               facts: facts(.matrix, group: true))
        #expect(message.contains("Du verlässt den Raum"))
        #expect(!message.contains("Bridge"))
        #expect(!message.contains("Push"))
        #expect(!message.contains("WhatsApp"))
    }

    @Test func unfollowingSpeaksOfABroadcastAndItsService() {
        let message = ChatActionPrompt.message(.unfollow, roomName: "Erfundener Broadcast", network: .telegram,
                                               facts: facts(.telegram, status: true))
        #expect(message.contains("Du entfolgst dem Broadcast auch in Telegram"))
        #expect(!message.contains("Kein Push"))
    }

    @Test func theMuteTextNamesTheServiceAndTheAdditionalPushRule() {
        for network in [Network.whatsapp, .telegram, .instagram] {
            let message = ChatActionPrompt.message(.mute, roomName: "Erfundene Person", network: network,
                                                   facts: facts(network, direct: true))
            #expect(message.contains("\(network.displayName) schaltet den Chat stumm"), "\(network)")
            #expect(message.contains("Matrix-Pushregel"), "\(network)")

            let lifted = ChatActionPrompt.message(.unmute, roomName: "Erfundene Person", network: network,
                                                  facts: facts(network, direct: true))
            #expect(lifted.contains("\(network.displayName) hebt die Stummschaltung auf"), "\(network)")
            #expect(lifted.contains("Matrix-Pushregel"), "\(network)")
        }
    }

    @Test func theMuteTextKeepsTheSilentServicesOut() {
        for network in [Network.signal, .messenger, .slack, .matrix] {
            let message = ChatActionPrompt.message(.mute, roomName: "Erfundener Raum", network: network,
                                                   facts: facts(network, direct: true))
            #expect(message.contains("nur in Pling"), "\(network)")
            #expect(message.contains("\(network.displayName) erfährt nichts davon"), "\(network)")
        }
    }

    @Test func theNoticeAboutAHandedOverMuteUsesTheSameWords() {
        #expect(ChatActionPrompt.muteText(.mute, network: .whatsapp).contains("WhatsApp schaltet den Chat stumm"))
        #expect(ChatActionPrompt.muteText(.unmute, network: .whatsapp).contains("hebt die Stummschaltung auf"))
        #expect(ChatActionPrompt.muteText(.mute, network: .signal).contains("nur in Pling"))
    }
}

@Suite struct ChatMuteCommandTests {
    @Test func foreverAndOffAreTheTwoSpecialValues() {
        #expect(ChatMuteCommand.content(muted: true) == #"{"muted_until":-1}"#)
        #expect(ChatMuteCommand.content(muted: false) == #"{"muted_until":0}"#)
        #expect(ChatMuteCommand.content(mutedUntil: ChatMuteCommand.mutedUntil(true)) == #"{"muted_until":-1}"#)
        #expect(ChatMuteCommand.mutedUntil(false) == 0)
    }

    @Test func aMuteWithAnEndCarriesUnixMilliseconds() {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(ChatMuteCommand.mutedUntil(until: end) == 1_800_000_000_000)
        #expect(ChatMuteCommand.content(muted: true, until: end) == #"{"muted_until":1800000000000}"#)
        #expect(ChatMuteCommand.content(muted: false, until: end) == #"{"muted_until":0}"#)
    }

    @Test func theEventTypeIsTheOneTheBridgeReads() {
        #expect(ChatMuteCommand.eventType == "org.example.pling.mute")
    }
}

@Suite struct BridgeMuteStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func foreverAndAFutureEndAreMuted() {
        #expect(BridgeMuteState(mutedUntil: -1).isMuted(at: now))
        #expect(BridgeMuteState(mutedUntil: 1_800_000_001_000).isMuted(at: now))
    }

    @Test func offAndAPastEndAreNot() {
        #expect(!BridgeMuteState(mutedUntil: 0).isMuted(at: now))
        #expect(!BridgeMuteState(mutedUntil: 1_799_999_999_000).isMuted(at: now))
    }

    @Test func theServiceMuteSpeaksForTheBridgedRoomAndEnds() {
        var quiet = RoomSummary(id: "!r", name: "Raum", network: .whatsapp, preview: "")
        quiet.applyServiceMute(BridgeMuteState(mutedUntil: -1), at: now)
        #expect(quiet.isMuted)

        // A passed end or an explicit 0 lifts the service mute.
        var ended = RoomSummary(id: "!r", name: "Raum", network: .whatsapp, preview: "", isMuted: true)
        ended.applyServiceMute(BridgeMuteState(mutedUntil: 1_799_999_999_000), at: now)
        #expect(!ended.isMuted)
        ended.isMuted = true
        ended.applyServiceMute(BridgeMuteState(mutedUntil: 0), at: now)
        #expect(!ended.isMuted)

        // No account data at all leaves the Matrix push rule alone (Signal, Messenger, Slack).
        var local = RoomSummary(id: "!r", name: "Raum", network: .signal, preview: "", isMuted: true)
        local.applyServiceMute(nil, at: now)
        #expect(local.isMuted)
    }
}

@Suite struct BridgeActionStateTests {
    private func roomState(_ events: String) -> Data { Data(#"[\#(events)]"#.utf8) }

    @Test func theFeaturesAreReadFromTheRoomsOwnEvent() throws {
        let json = #"""
        {"type": "m.bridge", "state_key": "whatsapp", "content": {"com.beeper.room_type.v2": "dm"}},
        {"type": "com.beeper.room_features", "state_key": "whatsapp", "content": {
          "read_receipts": true, "delete_chat": true, "block_user": true,
          "member_actions": {"leave": "fully_supported", "invite": "fully_supported"}}}
        """#
        let info = try BridgeStateFetch.decode(roomState(json))
        #expect(info?.features?.readReceipts == true)
        #expect(info?.features?.deleteChat == true)
        #expect(info?.features?.blockUser == true)
        #expect(info?.features?.canLeave == true)
        #expect(info?.features?.noUnblock == nil)
    }

    @Test func theSupportLevelIsAlsoANumberAndAMissingFlagStaysUnknown() throws {
        let json = #"""
        {"type": "m.bridge", "state_key": "", "content": {}},
        {"type": "com.beeper.room_features", "state_key": "", "content": {"member_actions": {"leave": 0, "kick": 2}}}
        """#
        let info = try BridgeStateFetch.decode(roomState(json))
        #expect(info?.features?.canLeave == false)
        #expect(info?.features?.deleteChat == nil)
        #expect(info?.features?.blockUser == nil)
    }

    @Test func theBridgeInfoCarriesTheBlockStateItConfirmed() throws {
        let json = #"""
        {"type": "m.bridge", "state_key": "signal", "content": {
          "com.beeper.room_type.v2": "dm",
          "channel": {"com.beeper.user_blocked": true, "com.beeper.message_request": false}}}
        """#
        let info = try BridgeStateFetch.decode(roomState(json))
        #expect(info?.type == .dm)
        #expect(info?.userBlocked == true)
    }

    @Test func aRoomWithoutBridgeEventSaysNothing() throws {
        let json = #"{"type": "m.room.name", "state_key": "", "content": {"name": "Raum"}}"#
        #expect(try BridgeStateFetch.decode(roomState(json)) == nil)
    }

    @Test func aMalformedAnswerIsAFailure() {
        #expect(throws: BridgeStateFetch.Failure.malformed) { try BridgeStateFetch.decode(Data(#"{"rooms": {}}"#.utf8)) }
    }

    private func reply(_ request: URLRequest, status: Int) throws -> URLResponse {
        let url = try #require(request.url)
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }

    @Test func leavingTheRoomReadsAsNotAMember() async throws {
        let answer = try await BridgeStateFetch.fetch(homeserver: "https://hs.invalid", roomID: "!r:hs.invalid",
                                                      accessToken: "erfunden") { request in
            (Data(), try reply(request, status: 403))
        }
        #expect(answer.isMember == false)
        #expect(answer.info == nil)
    }

    @Test func aStateReadAsksForTheRoomOnly() throws {
        let request = try BridgeStateFetch.request(homeserver: "https://hs.invalid/", roomID: "!r:hs.invalid", accessToken: "erfunden")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://hs.invalid/_matrix/client/v3/rooms/%21r%3Ahs.invalid/state")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer erfunden")
    }
}

@MainActor
@Suite struct ChatActionInboxTests {
    private let suite = Testsuite.name("chatactions")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-chatactions-\(UUID().uuidString)")

    private func inbox(_ defaults: UserDefaults) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session), dataDirectory: directory, defaults: defaults,
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {})).mitEigenenCaches()
    }

    private func room(_ id: String = "!r:hs.invalid") -> RoomSummary {
        var room = RoomSummary(id: id, name: "Erfundene Gruppe", network: .whatsapp, preview: "")
        room.isGroup = true
        return room
    }

    @Test func aDestructiveActionWaitsForTheDialogAndAQuietOneDoesNot() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.show([room()])

        inbox.requestChatAction(.archive, on: "!r:hs.invalid")
        #expect(inbox.pendingChatAction == nil)
        try await Task.sleep(for: .milliseconds(50))

        inbox.requestChatAction(.leave, on: "!r:hs.invalid")
        let pending = try #require(inbox.pendingChatAction)
        #expect(pending.action == .leave)
        #expect(pending.roomName == "Erfundene Gruppe")
        #expect(pending.network == .whatsapp)

        inbox.cancelPendingChatAction()
        #expect(inbox.pendingChatAction == nil)
        await inbox.logout()
    }

    @Test func theDialogsDismissalDoesNotSwallowTheConfirmation() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.show([room()])
        inbox.requestChatAction(.leave, on: "!r:hs.invalid")
        let pending = try #require(inbox.pendingChatAction)

        // Exactly what the dialog does: closing it clears the stored action before the button's task runs.
        inbox.dismissPendingChatAction()
        #expect(inbox.pendingChatAction == nil)

        // The button carries its own copy, so the action still runs (here it fails for the missing SDK room).
        await inbox.confirmChatAction(pending)
        let notice = try #require(inbox.chatActionNotice)
        #expect(notice.text.contains("nicht mehr geöffnet"))
        await inbox.logout()
    }

    @Test func aRefusedActionThatCannotFindTheRoomFailsWithAMessage() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.show([room()])
        inbox.requestChatAction(.deleteChat, on: "!r:hs.invalid")
        await inbox.confirmPendingChatAction()
        let notice = try #require(inbox.chatActionNotice)
        #expect(notice.isError)
        #expect(notice.text.contains("nicht mehr geöffnet"))
        await inbox.logout()
    }

    @Test func theMenuOfAMissingRoomIsEmpty() throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        #expect(inbox.chatActions(for: "!fehlt:hs.invalid").isEmpty)
    }

    @Test func aSecondDeleteWaitsOnlyForItsCooldown() {
        let now = ContinuousClock.now
        #expect(InboxModel.maySendDelete(last: nil, now: now, cooldown: .seconds(60)))
        #expect(!InboxModel.maySendDelete(last: now, now: now + .seconds(10), cooldown: .seconds(60)))
        #expect(InboxModel.maySendDelete(last: now, now: now + .seconds(61), cooldown: .seconds(60)))
    }

    /// Answers one prepared room state per call, so that the first poll can still be wrong and the second right.
    private final class StateSequence: @unchecked Sendable {
        private let lock = NSLock()
        private var index = 0
        private let answers: [Data]
        private(set) var calls = 0

        init(_ answers: [Data]) { self.answers = answers }

        func next(_ request: URLRequest) throws -> (Data, URLResponse) {
            let current: Data = lock.withLock {
                calls += 1
                return answers[min(index, answers.count - 1)]
            }
            lock.withLock { index += 1 }
            let url = try #require(request.url)
            return (current, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    private func bridgeState(userBlocked: Bool) -> Data {
        Data(#"""
        [{"type": "m.bridge", "state_key": "signal", "content": {
          "com.beeper.room_type.v2": "dm",
          "channel": {"com.beeper.user_blocked": \#(userBlocked)}}}]
        """#.utf8)
    }

    @Test func theBlockConfirmationOnlyCountsWhenTheBridgeSaysSo() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.chatActionWait = .milliseconds(400)
        inbox.chatActionPoll = .milliseconds(10)
        let sequence = StateSequence([bridgeState(userBlocked: false), bridgeState(userBlocked: true)])
        inbox.bridgeFetchTransport = sequence.next

        let confirmed = await inbox.awaitRoomState("!r:hs.invalid") { $0.info?.userBlocked == true }
        #expect(confirmed)
        #expect(sequence.calls >= 2)
        await inbox.logout()
    }

    @Test func withoutTheBridgesAnswerTheActionStaysUnconfirmed() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.chatActionWait = .milliseconds(120)
        inbox.chatActionPoll = .milliseconds(10)
        let sequence = StateSequence([bridgeState(userBlocked: false)])
        inbox.bridgeFetchTransport = sequence.next

        let confirmed = await inbox.awaitRoomState("!r:hs.invalid") { $0.info?.userBlocked == true }
        #expect(!confirmed)
        #expect(sequence.calls > 1)
        await inbox.logout()
    }

    @Test func aRoomThatIsGoneConfirmsTheDelete() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.chatActionWait = .milliseconds(400)
        inbox.chatActionPoll = .milliseconds(10)
        inbox.bridgeFetchTransport = { request in
            let url = try #require(request.url)
            return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)))
        }

        let gone = await inbox.awaitRoomState("!r:hs.invalid") { !$0.isMember }
        #expect(gone)
        await inbox.logout()
    }
}

