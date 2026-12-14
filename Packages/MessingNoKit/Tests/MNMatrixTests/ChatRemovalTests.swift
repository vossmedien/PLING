import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

private let own = "@ich:hs.invalid"
private let admin = "@admin:hs.invalid"
private let bot = "@instagrambot:hs.invalid"
private let ghost = "@instagram_123:hs.invalid"

private func facts(membership: RoomMembership, bridge: Bool = true, matrix: Bool = false,
                   sender: String? = nil, ownBot: Bool = false, reason: String? = nil,
                   tombstone: Bool = false, wasJoined: Bool = true, appInitiated: Bool = false) -> ChatRemovalFacts {
    ChatRemovalFacts(isOwnBridgeRoom: bridge, isMatrixRoom: matrix, membership: membership, ownUserID: own,
                     memberEventSender: sender, senderIsOwnBridgeBot: ownBot,
                     membershipChangeReason: reason, tombstone: tombstone,
                     wasJoined: wasJoined, appInitiated: appInitiated)
}

@Suite struct ChatRemovalRuleTests {
    @Test func onlyTheOwnBridgeBotWithDeletingPortalForgets() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, sender: bot, ownBot: true,
                                              reason: "Deleting portal"))
                == .forget(.deletedAtService))
    }

    @Test func aGhostAdminKickKeepsTheChat() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, sender: ghost, reason: "Removed by admin"))
                == .keepWithNotice("Du wurdest entfernt."))
        #expect(ChatRemovalRule.decide(facts(membership: .banned, sender: ghost, reason: "Banned"))
                == .keepWithNotice("Du wurdest entfernt."))
    }

    @Test func aResyncKickKeepsTheChat() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, sender: bot, ownBot: true,
                                              reason: "User is not in remote chat"))
                == .keepWithNotice("Nicht mehr im Chat beim Dienst."))
    }

    @Test func theOwnLeaveIsNoDeletion() {
        // Own leave in a bridge chat, here or on another device.
        #expect(ChatRemovalRule.decide(facts(membership: .left, sender: own))
                == .keepWithNotice("Du hast den Chat verlassen."))
        // Own leave in a plain Matrix room.
        #expect(ChatRemovalRule.decide(facts(membership: .left, bridge: false, matrix: true, sender: own))
                == .keepWithNotice("Du hast den Chat verlassen."))
    }

    @Test func aMatrixAdminKickKeepsTheChat() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, bridge: false, matrix: true, sender: admin))
                == .keepWithNotice("Du wurdest entfernt."))
        #expect(ChatRemovalRule.decide(facts(membership: .banned, bridge: false, matrix: true, sender: admin))
                == .keepWithNotice("Du wurdest entfernt."))
        #expect(ChatRemovalRule.decide(facts(membership: .left, bridge: false, matrix: true))
                == .keepWithNotice("Du wurdest entfernt."))
    }

    @Test func onlyTheExplicitRemoveActionForgetsWithoutABridgeProve() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, appInitiated: true))
                == .forget(.removedByUser))
        #expect(ChatRemovalRule.decide(facts(membership: .left, bridge: false, matrix: true, sender: own,
                                              appInitiated: true))
                == .forget(.removedByUser))
    }

    @Test func aTombstoneKeepsTheOldRoomForItsSuccessor() {
        #expect(ChatRemovalRule.decide(facts(membership: .joined, tombstone: true)) == .keep)
        #expect(ChatRemovalRule.decide(facts(membership: .joined, bridge: false, matrix: true, tombstone: true))
                == .keep)
    }

    @Test func oldStockIsNotRemovedAutomatically() {
        #expect(ChatRemovalRule.decide(facts(membership: .left, wasJoined: false)) == .keep)
        #expect(ChatRemovalRule.decide(facts(membership: .banned, wasJoined: false)) == .keep)
    }

    @Test func aNewInviteAfterARemovalStaysAnInvite() {
        #expect(ChatRemovalRule.decide(facts(membership: .invited, wasJoined: false)) == .keep)
        #expect(ChatRemovalRule.decide(facts(membership: .knocked, wasJoined: false)) == .keep)
    }

    @Test func joinedStaysJoined() {
        #expect(ChatRemovalRule.decide(facts(membership: .joined)) == .keep)
        #expect(ChatRemovalRule.decide(facts(membership: .joined, bridge: false, matrix: true)) == .keep)
    }

    @Test func aForeignBridgeIsNeverTreatedAsAnOwnBridge() {
        // The network stayed .matrix because no own ghost/bot is in the room; the rule gets isOwnBridgeRoom=false.
        #expect(ChatRemovalRule.decide(facts(membership: .left, bridge: false, matrix: true, sender: admin))
                == .keepWithNotice("Du wurdest entfernt."))
        #expect(!ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: false, membership: .left, wasJoined: true))
    }

    @Test func theCleanupNeedsAnOwnBridgeAndAJoinedHistory() {
        #expect(ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: true, membership: .left, wasJoined: true))
        #expect(ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: true, membership: .banned, wasJoined: true))
        #expect(!ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: true, membership: .left, wasJoined: false))
        #expect(!ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: true, membership: .joined, wasJoined: true))
        #expect(!ChatRemovalRule.isCleanupCandidate(isOwnBridgeRoom: false, membership: .left, wasJoined: true))
    }

    @Test func theRemovedChatShowsItsNoteInTheRow() {
        var room = RoomSummary(id: "!raum", name: "Gruppe", network: .matrix, preview: "", isInvite: false)
        room.membership = .left
        room.removalNotice = ChatRemovalRule.removedNotice
        #expect(room.rowLine == "Du wurdest entfernt.")
    }
}

@Suite struct TombstoneAndRemovalGateTests {
    @Test func theSuccessorLinkOnlyOpensARoomTheAppLists() {
        #expect(TombstoneSuccessor.destination(successorRoomID: "!neu", knownRoomIDs: ["!alt", "!neu"]) == "!neu")
        #expect(TombstoneSuccessor.destination(successorRoomID: "!neu", knownRoomIDs: ["!alt"]) == nil)
        #expect(TombstoneSuccessor.destination(successorRoomID: nil, knownRoomIDs: ["!neu"]) == nil)
        #expect(TombstoneSuccessor.destination(successorRoomID: "", knownRoomIDs: ["!neu"]) == nil)
    }

    @Test func localDataNeedsAConfirmedServerRoom() {
        #expect(RoomRemovalGate.mayClearLocal(hasServerRoom: true))
        #expect(!RoomRemovalGate.mayClearLocal(hasServerRoom: false))
    }

    @Test func anAutomaticRemovalAbortsAfterARejoin() {
        #expect(RoomRemovalGate.abortsAutomatic(freshMembership: .joined))
        #expect(!RoomRemovalGate.abortsAutomatic(freshMembership: .left))
        #expect(!RoomRemovalGate.abortsAutomatic(freshMembership: .banned))
        #expect(!RoomRemovalGate.abortsAutomatic(freshMembership: nil))
    }

    @Test func aRejoinedOrReinvitedRoomLeavesTheRemovalExclusion() {
        // After "Chat entfernen" the exclusion holds only while the room is really gone.
        #expect(RoomRemovalGate.keepsExclusion(membership: .left))
        #expect(RoomRemovalGate.keepsExclusion(membership: .banned))
        // Rejoined or invited anew: visible again at once, no restart.
        #expect(!RoomRemovalGate.keepsExclusion(membership: .joined))
        #expect(!RoomRemovalGate.keepsExclusion(membership: .invited))
        #expect(!RoomRemovalGate.keepsExclusion(membership: .knocked))
    }

    @Test func onlyTheOwnBotOnTheOwnServerCounts() {
        // Own bot, same homeserver.
        #expect(ChatRemovalRule.isOwnBridgeBot(sender: "@instagrambot:hs.invalid",
                                               ownUserID: "@ich:hs.invalid", network: .instagram))
        // A ghost with the service prefix is not the bot.
        #expect(!ChatRemovalRule.isOwnBridgeBot(sender: "@instagram_123:hs.invalid",
                                                ownUserID: "@ich:hs.invalid", network: .instagram))
        // The same localpart on a foreign homeserver is not our bot.
        #expect(!ChatRemovalRule.isOwnBridgeBot(sender: "@instagrambot:other.invalid",
                                                ownUserID: "@ich:hs.invalid", network: .instagram))
        // A different localpart on our server is not the bot.
        #expect(!ChatRemovalRule.isOwnBridgeBot(sender: "@admin:hs.invalid",
                                                ownUserID: "@ich:hs.invalid", network: .instagram))
        // Matrix has no bridge bot.
        #expect(!ChatRemovalRule.isOwnBridgeBot(sender: "@instagrambot:hs.invalid",
                                                ownUserID: "@ich:hs.invalid", network: .matrix))
    }
}

@Suite struct ChatRemovalActionTests {
    private func actionFacts(_ network: Network, direct: Bool = false, group: Bool = true,
                             invite: Bool = false) -> ChatActionFacts {
        ChatActionFacts(network: network, isDirect: direct, isGroup: group, isStatusFeed: false,
                        isFollowed: false, isInvite: invite)
    }

    @Test func removeChatIsOfferedForEveryJoinedBridgeChat() {
        for network in [Network.whatsapp, .telegram, .signal, .messenger, .instagram, .slack] {
            let actions = ChatActionCatalog.capabilities(for: actionFacts(network))
            #expect(actions.contains { $0.action == .removeChat }, "\(network)")
        }
    }

    @Test func removeChatForwardsTheLeaveForGroupsOfBridgesThatSupportIt() {
        for network in [Network.whatsapp, .telegram, .signal, .messenger, .instagram, .slack] {
            #expect(ChatActionCatalog.capability(.removeChat, in: actionFacts(network)).reach == .network,
                    "\(network)")
        }
    }

    @Test func removeChatStaysLocalForDirectChatsAndServicesWithoutForwardedLeave() {
        #expect(ChatActionCatalog.capability(.removeChat, in: actionFacts(.instagram, direct: true, group: false)).reach
                == .matrixOnly)
        for network in [Network.discord, .x, .reddit] {
            #expect(ChatActionCatalog.capability(.removeChat, in: actionFacts(network)).reach == .matrixOnly,
                    "\(network)")
        }
        #expect(ChatActionCatalog.capability(.removeChat, in: actionFacts(.matrix)).reach == .network)
    }

    @Test func anInviteOffersNoRemoveChat() {
        #expect(ChatActionCatalog.capability(.removeChat, in: actionFacts(.instagram, invite: true)).reach
                == .missing)
    }

    @Test func theConfirmationNamesBothSidesAndTheLocalLoss() {
        let text = ChatActionPrompt.message(.removeChat, roomName: "Labor", network: .instagram,
                                            facts: actionFacts(.instagram))
        #expect(text.contains("Instagram · Labor"))
        #expect(text.contains("Pling"))
        #expect(text.contains("nicht mehr abrufbar"))
    }

    @Test func theConfirmationSanitizesForeignRoomNames() {
        let nasty = "Böser\nName\u{202E} mit\tSteuerung"
        let title = ChatActionPrompt.title(.removeChat, roomName: nasty, network: .instagram)
        let message = ChatActionPrompt.message(.removeChat, roomName: nasty, network: .instagram,
                                               facts: actionFacts(.instagram))
        #expect(!title.contains("\n") && !title.contains("\u{202E}") && !title.contains("\t"))
        #expect(!message.contains("\n\nBöser") && !message.contains("\u{202E}"))
        #expect(message.contains("Böser Name"))
    }

    @Test @MainActor func forgettingARoomDropsItsScheduleAndSnooze() {
        let defaults = Testsuite.defaults("chat-removal")
        let prefs = InboxPreferences(defaults: defaults)
        prefs.snooze("!a", until: Date().addingTimeInterval(3600))
        prefs.schedule(ScheduledMessage(roomID: "!a", text: "später", sendAt: Date().addingTimeInterval(60)))
        prefs.setFollowChoice("!a", true)
        prefs.forgetRoom("!a")
        #expect(!prefs.isSnoozed("!a"))
        #expect(prefs.scheduled(in: "!a").isEmpty)
        #expect(prefs.followChoices["!a"] == nil)
    }
}
