import Foundation
import MNCore
import Testing
import MNTestSupport
@testable import MNMatrix

/// Issue #78: after reading everything in the app, a service tile kept a number. The tile added the web page's own
/// counter to its chats, and the service counts what the app cannot read away (a chat without a room, a reaction, a
/// followed chat whose receipt stays private). These tests hold the two halves of the fix together: what a tile
/// counts, and that "Alles als gelesen markieren" on a tile leaves none of its chats unread.
@MainActor
@Suite struct GelesenStatusTests {
    private let scratch = GelesenScratch()
    private let instagram = ServiceLoginRef(network: .instagram)

    private func room(_ id: String, network: Network = .instagram, unread: Int = 0, server: Int = 0,
                      marked: Bool = false, imported: Bool = false) -> RoomSummary {
        var room = RoomSummary(id: id, name: "Raum \(id)", network: network, preview: "Erfunden", unread: unread)
        room.timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        room.unreadOnServer = server
        room.isMarkedUnread = marked
        room.isImported = imported
        return room
    }

    private func inbox(_ rooms: [RoomSummary]) -> InboxModel {
        let inbox = scratch.inbox()
        inbox.show(rooms)
        for network in Set(rooms.map(\.network)) {
            inbox.markBridgeLoggedIn(network)
            inbox.markBridgeConnected(network)
        }
        #if DEBUG
        inbox.labReadWithoutSession = true
        #endif
        return inbox
    }

    private func webKonto() -> Account {
        Account(serviceID: "custom", displayName: "Instagram Web", url: URL(string: "https://www.instagram.com/"))
    }

    /// One tile with both sides, as the rail builds it for a login and its web page.
    private func gekoppelt(_ web: Account) -> DienstEintrag {
        DienstKacheln.bauen(eintraege: [instagram], konten: [web], eindeutig: { _ in true })[0]
    }

    // MARK: What a tile counts

    @Test func aTileWithChatsIgnoresWhatItsWebPageCounts() {
        let web = webKonto()
        let kachel = gekoppelt(web)
        #expect(kachel.hatBeideSeiten)
        // The service still counts one thread (a reaction) while every chat in the app is read.
        #expect(kachel.ungelesen(nativ: { _ in 0 }, web: { _ in 1 }) == 0)
        #expect(kachel.ungelesen(nativ: { _ in 3 }, web: { _ in 1 }) == 3)
    }

    @Test func aWebOnlyTileKeepsItsPageCounter() {
        let web = webKonto()
        let kachel = DienstKacheln.bauen(eintraege: [], konten: [web])[0]
        #expect(!kachel.hatNativ)
        #expect(kachel.ungelesen(nativ: { _ in 9 }, web: { $0 == web.id ? 4 : 0 }) == 4)
        #expect(DienstKachelRegeln.webOhneZaehler([kachel]).isEmpty)
    }

    /// Dock and menu bar use the same list of silent web accounts as the tile, so the three never disagree.
    @Test func theDockLeavesOutTheSameWebAccountsAsTheTile() {
        let gekoppeltesKonto = webKonto()
        let allein = Account(serviceID: "custom", displayName: "Teams", url: URL(string: "https://teams.microsoft.com/"))
        let kacheln = DienstKacheln.bauen(eintraege: [instagram], konten: [gekoppeltesKonto, allein],
                                          eindeutig: { _ in true })
        let ohne = DienstKachelRegeln.webOhneZaehler(kacheln)
        #expect(ohne == [gekoppeltesKonto.id])
        let zaehler = [gekoppeltesKonto.id: 1, allein.id: 5]
        let web = zaehler.filter { !ohne.contains($0.key) }.map(\.value)
        #expect(MNCore.BadgeRule.total(matrix: 0, web: web) == 5)
    }

    // MARK: Reading everything brings the tile to zero

    @Test func markingATileReadLeavesNoneOfItsChatsUnread() async {
        let inbox = inbox([
            room("nachricht", unread: 2, server: 2),
            // Only the server counts it. `InboxModel.markImported` leaves an imported history that way: the app's own
            // count is zeroed, the server's stands, and the tile counts the chat.
            room("import", server: 3, imported: true),
            room("markiert", marked: true),
            room("anderer-dienst", network: .whatsapp, unread: 3, server: 3),
        ])
        #expect(inbox.unread(for: instagram) == 6)

        await inbox.markAllRead(for: instagram)

        #expect(inbox.rooms.filter { $0.network == .instagram }.allSatisfy { !$0.hasUnread })
        #expect(inbox.unread(for: instagram) == 0)
        // The other service is not this tile's business.
        #expect(inbox.unread(for: ServiceLoginRef(network: .whatsapp)) == 3)

        // The whole journey of the issue: everything read, the page still counts one, the tile shows nothing.
        let web = webKonto()
        let zahl = gekoppelt(web).ungelesen(nativ: { inbox.unread(for: $0) }, web: { _ in 1 })
        #expect(zahl == 0)
    }

    @Test func markingATileReadKeepsToItsLogin() async {
        var eins = room("eins", server: 1)
        eins.loginID = "ig-1"
        var zwei = room("zwei", server: 1)
        zwei.loginID = "ig-2"
        let inbox = inbox([eins, zwei])

        await inbox.markAllRead(for: ServiceLoginRef(network: .instagram, loginID: "ig-1"))

        #expect(inbox.rooms.first { $0.id == "eins" }?.hasUnread == false)
        #expect(inbox.rooms.first { $0.id == "zwei" }?.hasUnread == true)
    }
}

private final class GelesenScratch {
    let name = Testsuite.name("messingno.gelesenstatus")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-gelesen-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
