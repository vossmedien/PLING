import Foundation
import Testing
@testable import MNMatrix

private final class Chat {
    let name: String
    init(_ name: String) { self.name = name }
}

/// Which chats stay warm after a switch, and that a warm chat in the background reads nothing (16.11.2026).
@MainActor
@Suite struct WarmeChatsTests {
    @Test func theOpenedChatMovesToTheEndAndTheOldestLeavesBeyondTheLimit() {
        let a = Chat("a"), b = Chat("b"), c = Chat("c")
        let (bleibt, geht) = WarmeChats.nachOeffnen([a, b], neu: c, grenze: 2)
        #expect(bleibt.map(\.name) == ["b", "c"])
        #expect(geht.map(\.name) == ["a"])
    }

    @Test func reopeningAWarmChatKeepsEveryChat() {
        let a = Chat("a"), b = Chat("b"), c = Chat("c")
        let (bleibt, geht) = WarmeChats.nachOeffnen([a, b, c], neu: a, grenze: 3)
        #expect(bleibt.map(\.name) == ["b", "c", "a"])
        #expect(geht.isEmpty)
    }

    @Test func onlyAPlainOpenStaysWarm() {
        #expect(WarmeChats.bleibtWarm(focusEventID: nil, silentOpen: false, nurVorwaermen: false, abgebrochen: false,
                                      statusFeed: false))
        #expect(!WarmeChats.bleibtWarm(focusEventID: "$treffer", silentOpen: false, nurVorwaermen: false,
                                       abgebrochen: false, statusFeed: false))
        #expect(!WarmeChats.bleibtWarm(focusEventID: nil, silentOpen: true, nurVorwaermen: false, abgebrochen: false,
                                       statusFeed: false))
        #expect(!WarmeChats.bleibtWarm(focusEventID: nil, silentOpen: false, nurVorwaermen: true, abgebrochen: false,
                                       statusFeed: false))
        #expect(!WarmeChats.bleibtWarm(focusEventID: nil, silentOpen: false, nurVorwaermen: false, abgebrochen: true,
                                       statusFeed: false))
        #expect(!WarmeChats.bleibtWarm(focusEventID: nil, silentOpen: false, nurVorwaermen: false, abgebrochen: false,
                                       statusFeed: true))
    }

    @Test func aSearchHitANotificationOrTheAssistantNeverReuseAWarmChat() {
        #expect(WarmeChats.wiederverwendbar(focusEventID: nil, silentOpen: false, fromNotification: false))
        #expect(!WarmeChats.wiederverwendbar(focusEventID: "$treffer", silentOpen: false, fromNotification: false))
        #expect(!WarmeChats.wiederverwendbar(focusEventID: nil, silentOpen: true, fromNotification: false))
        #expect(!WarmeChats.wiederverwendbar(focusEventID: nil, silentOpen: false, fromNotification: true))
    }

    @Test func aChatInTheBackgroundIsNotInTheForegroundUntilItWakes() async {
        let modell = ConversationModel(labRoomID: "!warm:labor", summary: nil, rows: [])
        #expect(modell.imVordergrund)
        modell.ruhen()
        #expect(!modell.imVordergrund)
        await modell.aufwachen(ungelesen: 0).value
        #expect(modell.imVordergrund)
        // Without unread messages there is no marker to jump to.
        #expect(modell.markenSprung == 0)
    }

    @Test func anEndedChatNeverWakes() async {
        let modell = ConversationModel(labRoomID: "!warm:labor", summary: nil, rows: [])
        modell.ruhen()
        modell.abbrechen()
        await modell.aufwachen(ungelesen: 3).value
        #expect(!modell.imVordergrund)
        #expect(modell.istAbgebrochen)
    }

    @Test func aReturnWithUnreadHoldsTheReceiptUntilItsMarkerAndLetsGoWithoutOne() async {
        let modell = ConversationModel(labRoomID: "!warm:labor", summary: nil, rows: [])
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 3)
        // In the switch itself: on screen, but no receipt before the marker is.
        #expect(modell.imVordergrund)
        #expect(modell.markeAusstehend)
        await lauf.value
        // No message to put the marker in front of: the lock goes, there is no jump.
        #expect(!modell.markeAusstehend)
        #expect(modell.markenSprung == 0)
    }

    @Test func aSecondSwitchRightAfterTheReturnSendsTheChatBackToRest() async {
        let modell = ConversationModel(labRoomID: "!warm:labor", summary: nil, rows: [])
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 2)
        modell.ruhen()
        await lauf.value
        #expect(!modell.imVordergrund)
        #expect(!modell.markeAusstehend)
    }

    @Test func theReaderTakingOverReleasesTheMarkerLock() async {
        let modell = ConversationModel(labRoomID: "!warm:labor", summary: nil, rows: [])
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 2)
        await modell.leserUebernimmt()
        #expect(!modell.markeAusstehend)
        await lauf.value
    }
}
