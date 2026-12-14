import Foundation
import MNMatrix
import MNTestSupport
import XCTest

/// The open chat's facts follow the inbox with one tracking chain: chat switches must not stack chains that each
/// re-read the facts on every change (lead review of board-21). Invented rooms and private defaults only.
nonisolated final class ChatFaktenStandTests: XCTestCase {
    @MainActor private func inbox() throws -> InboxModel {
        let defaults = Testsuite.defaults("chatfakten")
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-chatfakten-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}),
                          repairTokens: MemoryRepairTokenStore())
    }

    @MainActor private func raum(_ id: String, favorit: Bool) -> RoomSummary {
        var raum = RoomSummary(id: id, name: "Demo", network: .whatsapp, preview: "")
        raum.isFavourite = favorit
        return raum
    }

    /// Waits for the live chain to deliver `bedingung`, then drains the main actor: an older chain's re-read is a
    /// main-actor task queued by the same change, so yielding lets it run (and be counted) without a fixed time.
    @MainActor private func abwarten(_ bedingung: @MainActor () -> Bool) async {
        let da = await Warten.bis { bedingung() }
        XCTAssertTrue(da, "Die lebende Kette lieferte die Änderung nicht")
        for _ in 0..<50 { await Task.yield() }
    }

    @MainActor func testDreiWechselEineAenderungEinAbgleich() async throws {
        let inbox = try inbox()
        inbox.labSeed(rooms: [raum("!a:hs.invalid", favorit: false), raum("!b:hs.invalid", favorit: false)])
        let stand = ChatFaktenStand()
        stand.verfolge(inbox: inbox, roomID: "!a:hs.invalid")
        stand.verfolge(inbox: inbox, roomID: "!b:hs.invalid")
        stand.verfolge(inbox: inbox, roomID: "!a:hs.invalid")
        XCTAssertEqual(stand.abgleiche, 3)
        inbox.labSeed(rooms: [raum("!a:hs.invalid", favorit: true), raum("!b:hs.invalid", favorit: false)])
        await abwarten { stand.fakten?.isFavourite == true }
        XCTAssertEqual(stand.abgleiche, 4, "Ältere Ketten glichen nach dem Wechsel weiter ab")
        XCTAssertEqual(stand.fakten?.isFavourite, true)
        // The live chain registered again: the next change still arrives, once.
        inbox.labSeed(rooms: [raum("!a:hs.invalid", favorit: false), raum("!b:hs.invalid", favorit: false)])
        await abwarten { stand.fakten?.isFavourite == false }
        XCTAssertEqual(stand.abgleiche, 5)
        XCTAssertEqual(stand.fakten?.isFavourite, false)
    }
}
