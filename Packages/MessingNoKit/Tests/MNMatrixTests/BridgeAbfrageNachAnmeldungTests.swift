import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

/// Live P1 (16.11.2026): after a sign-in that came later than the app's start, no `whoami` ran and every service
/// showed as not connected; a new store also logged „chat removal deferred without a server room“ 12 000 times.
/// Invented ids only.
@MainActor @Suite struct BridgeAbfrageNachAnmeldungTests {
    private let suite = Testsuite.name("bridge-abfrage")
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("mn-bridge-abfrage-\(UUID().uuidString)")

    private struct Store: SessionStore {
        func load() -> StoredSession? {
            StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                          accessToken: "erfunden", refreshToken: nil)
        }
        func save(_ session: StoredSession) throws {}
        func clear() {}
    }

    @MainActor final class Zaehler { var anfragen = 0 }

    private func inbox(_ defaults: UserDefaults) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return InboxModel(store: Store(), dataDirectory: directory, defaults: defaults,
                          extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                         removeTemporaryMedia: {})).mitEigenenCaches()
    }

    private let login = BridgeLogin(network: .whatsapp, loginID: "login-a")

    /// The account after a sign-out asks the bridges at once; the old account's one-minute fold does not hold it.
    @Test func dieNaechsteSitzungFragtDieBridgesSofort() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let zaehler = Zaehler()
        let login = login
        inbox.bridgeLoginAnswer = { bridge in
            guard bridge.network == .whatsapp else { return nil }
            await MainActor.run { zaehler.anfragen += 1 }
            return .success([login])
        }
        await inbox.refreshBridgeStatusIfNeeded()
        #expect(zaehler.anfragen == 1)
        await inbox.refreshBridgeStatusIfNeeded()
        #expect(zaehler.anfragen == 1, "Innerhalb einer Minute zusammengefasst")

        inbox.clearAccountData()
        #expect(inbox.loggedInBridges.isEmpty)
        await inbox.refreshBridgeStatusIfNeeded()

        #expect(zaehler.anfragen == 2)
        #expect(inbox.loggedInBridges == ["whatsapp"])
        #expect(inbox.bridgeStateKnown)
    }

    /// A load of the old account still running when the new session asks: the new one does not wait for an answer
    /// that is discarded anyway, it asks itself.
    @Test(.timeLimit(.minutes(1))) func eineLaufendeAbfrageDesAltenKontosHaeltDieNeueNicht() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        let zaehler = Zaehler()
        let login = login
        inbox.bridgeLoginAnswer = { [weak inbox] bridge in
            guard bridge.network == .whatsapp else { return nil }
            let erste = await MainActor.run { () -> Bool in
                zaehler.anfragen += 1
                return zaehler.anfragen == 1
            }
            if erste {
                // Sign-out and the next session's start land while the old account's answer is still out.
                await inbox?.clearAccountData()
                await inbox?.refreshBridgeStatusIfNeeded()
                return .success([])
            }
            return .success([login])
        }
        await inbox.refreshBridgeStatusIfNeeded()

        #expect(zaehler.anfragen == 2)
        #expect(inbox.loggedInBridges == ["whatsapp"], "Die Antwort des alten Kontos überschreibt nichts")
    }

    /// A joined chat the client has no server room for is kept and reported once, not on every refresh.
    @Test func einRaumOhneServerraumWirdEinmalGemeldet() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)
        inbox.labSeed(rooms: [RoomSummary(id: "!wa", name: "Raum wa", network: .whatsapp, preview: "Hallo")])

        await inbox.refreshSummaries()
        await inbox.refreshSummaries()

        #expect(inbox.ohneServerraumGemeldet == ["!wa"])
        #expect(inbox.rooms.contains { $0.id == "!wa" }, "Ohne Bestätigung des Servers bleibt der Chat")
        inbox.clearAccountData()
        #expect(inbox.ohneServerraumGemeldet.isEmpty)
    }

    /// The detector's own removal is retried on every refresh while the client has no server room. Each room is news
    /// once: build 1824 logged "chat removal deferred without a server room" six times in ten minutes.
    @Test func einZurueckgestelltesEntfernenWirdEinmalGemeldet() async throws {
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let inbox = try inbox(defaults)

        #expect(inbox.meldeVerzugOhneServerraum("!weg"))
        #expect(!inbox.meldeVerzugOhneServerraum("!weg"), "Der zweite Versuch ist keine neue Nachricht")
        #expect(inbox.meldeVerzugOhneServerraum("!zwei"))
        #expect(inbox.ohneServerraumGemeldet == ["!weg", "!zwei"])
    }
}
