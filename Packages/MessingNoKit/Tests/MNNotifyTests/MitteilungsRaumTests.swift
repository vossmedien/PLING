import Testing
@testable import MNNotify

/// Which chat a delivered notification belongs to. Every removal of a read chat goes through this answer, so a wrong
/// one leaves the banner of that chat behind or removes a foreign notification.
@Suite struct MitteilungsRaumTests {
    @Test func aPushedMessageNamesItsRoomEvenWithoutAThread() {
        // A remote push whose extension could not set the thread still carries `room_id`; opening that chat must
        // remove it. Before this rule the iPhone matched the thread only and left it in the centre.
        let push = Mitteilungsherkunft(thread: "", roomID: "!gruppe:hs")
        #expect(MitteilungsRaum.raum(push) == "!gruppe:hs")
    }

    @Test func aPushedMessageWithAThreadNamesTheSameRoom() {
        let push = Mitteilungsherkunft(thread: "!gruppe:hs", roomID: "!gruppe:hs")
        #expect(MitteilungsRaum.raum(push) == "!gruppe:hs")
    }

    @Test func anotherRoomsPushNamesThatOtherChat() {
        let push = Mitteilungsherkunft(thread: "!direkt:hs", roomID: "!direkt:hs")
        #expect(MitteilungsRaum.raum(push) == "!direkt:hs")
        #expect(MitteilungsRaum.raum(push) != "!gruppe:hs")
    }

    @Test func theAppsOwnRoomNotificationNamesItsRoom() {
        // The Mac's local notification: the target is the room, the thread repeats it.
        let lokal = Mitteilungsherkunft(thread: "!gruppe:hs", kind: "room", id: "!gruppe:hs")
        #expect(MitteilungsRaum.raum(lokal) == "!gruppe:hs")
        // An older one without a thread is still found by its target.
        #expect(MitteilungsRaum.raum(Mitteilungsherkunft(kind: "room", id: "!gruppe:hs")) == "!gruppe:hs")
    }

    @Test func aWebAccountNotificationNamesNoChat() {
        // A web page's thread is the account, not a chat: reading a chat must never remove it.
        let web = Mitteilungsherkunft(thread: "3F2504E0-4F89-11D3-9A0C-0305E82C3301", kind: "web",
                                      id: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        #expect(MitteilungsRaum.raum(web) == nil)
    }

    @Test func theDailyDigestNamesNoChat() {
        #expect(MitteilungsRaum.raum(Mitteilungsherkunft(thread: "", kind: "plain")) == nil)
    }

    @Test func emptyValuesNameNoChat() {
        #expect(MitteilungsRaum.raum(Mitteilungsherkunft()) == nil)
        #expect(MitteilungsRaum.raum(Mitteilungsherkunft(thread: "", roomID: "", kind: "room", id: "")) == nil)
    }
}
