import Foundation
import Testing
import MNTestSupport
import MNCore
@testable import MNMatrix

/// User report 5.11.2026: Instagram and Nextcloud Talk twice in the sidebar, a chat tile and a web tile of the same
/// account. The pairing rule only pairs an unnamed web account with a login when the service's login list is known;
/// that was true only after the bridge answered in the current run, so a slow or failing bridge left every service
/// split. Invented services, logins and web accounts only; private defaults per test.
@Suite(.timeLimit(.minutes(1))) @MainActor struct DoppelteDiensteTests {
    private let scratch = DoppelteScratch()

    private func web(_ serviceID: String, _ name: String) -> Account {
        Account(serviceID: serviceID, displayName: name)
    }

    private func raeume(_ network: Network, login: String?, anzahl: Int) -> [RoomSummary] {
        (1...anzahl).map { nummer in
            var raum = RoomSummary(id: "!\(network.rawValue)-\(login ?? "ohne")-\(nummer):hs.invalid", name: "Demo \(nummer)",
                                   network: network, preview: "", timestamp: Date(timeIntervalSince1970: Double(nummer)))
            raum.loginID = login
            return raum
        }
    }

    private func antworten(_ inbox: InboxModel, instagram: [String], nextcloud: [String]) async {
        inbox.bridgeLoginAnswer = { bridge in
            switch bridge.network {
            case .instagram: .success(instagram.map { BridgeLogin(network: .instagram, loginID: $0, remoteName: "demo_\($0)") })
            case .nextcloudtalk: .success(nextcloud.map { BridgeLogin(network: .nextcloudtalk, loginID: $0, remoteName: "demo_\($0)") })
            default: nil
            }
        }
        await inbox.refreshBridgeAvailability()
    }

    /// The tiles the rail would build for the inbox's current state, as the app builds them.
    private func kacheln(_ inbox: InboxModel, konten: [Account]) -> [DienstEintrag] {
        DienstKacheln.bauen(eintraege: inbox.filterableServiceEntries, konten: konten,
                            nativName: { $0.loginID == nil ? nil : inbox.displayName(for: $0) },
                            eindeutig: { inbox.loginListeEindeutig($0) })
    }

    private func seed(_ inbox: InboxModel) {
        inbox.labSeed(rooms: raeume(.instagram, login: "ig-1", anzahl: 2) + raeume(.nextcloudtalk, login: "nc-1", anzahl: 2))
    }

    @Test func aRestartWithASilentBridgeStillShowsOneTilePerAccount() async {
        let konten = [web("instagram", "Instagram Web"), web("nextcloud", "Nextcloud")]
        // Run 1: both bridges answer with one login each.
        let erster = scratch.inbox()
        seed(erster)
        await antworten(erster, instagram: ["ig-1"], nextcloud: ["nc-1"])
        #expect(kacheln(erster, konten: konten).count == 2)

        // Run 2 on the same stored state: no bridge answers yet (slow, down). Before: four tiles.
        let zweiter = scratch.inbox()
        seed(zweiter)
        let ohneAntwort = kacheln(zweiter, konten: konten)
        #expect(ohneAntwort.count == 2, "Instagram und Nextcloud Talk je einmal: \(ohneAntwort.map(\.id))")
        #expect(ohneAntwort.allSatisfy { $0.hatNativ && $0.hatWeb })
    }

    @Test func withoutAnyEarlierAnswerNothingIsGuessed() {
        let inbox = scratch.inbox()
        seed(inbox)
        let konten = [web("instagram", "Instagram Web")]
        #expect(!inbox.loginListeEindeutig("instagram"))
        #expect(kacheln(inbox, konten: konten).filter { $0.network == .instagram }.count == 2)
    }

    @Test func aSecondLoginSplitsTheTileAgainAndStaysSplitAfterARestart() async {
        let konten = [web("instagram", "Instagram Web")]
        let erster = scratch.inbox()
        seed(erster)
        await antworten(erster, instagram: ["ig-1"], nextcloud: [])
        #expect(erster.loginListeEindeutig("instagram"))
        await antworten(erster, instagram: ["ig-1", "ig-2"], nextcloud: [])
        #expect(!erster.loginListeEindeutig("instagram"))

        let zweiter = scratch.inbox()
        seed(zweiter)
        #expect(!zweiter.loginListeEindeutig("instagram"), "Zwei Logins zuletzt bestätigt: nie raten")
        #expect(kacheln(zweiter, konten: konten).filter { $0.network == .instagram && $0.hatWeb && !$0.hatNativ }.count == 1)
    }

    /// Review G1 F1: a sign-out while the bridges answer must not write the old account's login counts back; after
    /// the next sign-in nothing would be „one login“ before the first answer.
    @Test func aSignOutDuringTheRefreshWritesNothingBack() async {
        let inbox = scratch.inbox()
        seed(inbox)
        inbox.bridgeLoginAnswer = { [weak inbox] bridge in
            guard bridge.network == .instagram else { return nil }
            await inbox?.clearAccountData() // the sign-out lands between the answers and the write-back
            return .success([BridgeLogin(network: .instagram, loginID: "ig-1", remoteName: "demo_ig-1")])
        }
        await inbox.refreshBridgeAvailability()
        #expect(!inbox.loginListeEindeutig("instagram"))
        #expect(inbox.loggedInBridges.isEmpty)

        let naechste = scratch.inbox()
        seed(naechste)
        #expect(!naechste.loginListeEindeutig("instagram"), "Die Zahl des alten Kontos wurde nicht gespeichert")
    }
}

private final class DoppelteScratch {
    let name = Testsuite.name("doppelte-dienste")
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-doppelt-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
