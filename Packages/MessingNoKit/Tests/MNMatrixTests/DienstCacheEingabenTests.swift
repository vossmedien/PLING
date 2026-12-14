import Foundation
import Observation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Inputs of the cached service entries (review of 3d9482ba after the merge with master). Invented rooms and logins
/// only; private defaults per test.
@Suite(.timeLimit(.minutes(1))) @MainActor struct DienstCacheEingabenTests {
    private let scratch = DienstCacheScratch()

    /// Review F1-1: a disruption (`stoerung`) makes a service with chats reachable. It is an input of the entries:
    /// the cached list must show the service at once and tell a view that read it, not only after the next refresh.
    @Test func eineStoerungIstEineEingabe() throws {
        let inbox = scratch.inbox()
        var raum = RoomSummary(id: "!wa:hs.invalid", name: "Demo", network: .whatsapp, preview: "")
        raum.loginID = nil
        inbox.labSeed(rooms: [raum])
        // The bridge answered without a login: chats alone do not make the service active.
        inbox.markBridgeLoggedOut(.whatsapp)
        try #require(!inbox.filterableServiceEntries.contains { $0.network == .whatsapp })
        let gemeldet = Meldung()
        withObservationTracking { _ = inbox.filterableServiceEntries } onChange: { gemeldet.setzen() }
        var stoerung = BridgeStoerung()
        stoerung.dienste = ["whatsapp"]
        inbox.labSetzeStoerung(stoerung)
        #expect(inbox.filterableServiceEntries.contains { $0.network == .whatsapp }, "Der Cache zeigte die Störung nicht")
        #expect(gemeldet.wert, "Die Leiste erfuhr von der Störung nichts")
    }

    /// Review F1-2: the login mapping writes the room list once. Each row written on its own ran the presence pass
    /// over every room again (quadratic: 0.53 s at 3000 rooms) and reported every row to Observation.
    @Test func dieLoginZuordnungSchreibtDieListeEinmal() {
        let inbox = scratch.inbox()
        inbox.labSeedLogins(["whatsapp": [BridgeLogin(network: .whatsapp, loginID: "wa-1", remoteName: "Labor")]])
        inbox.labSeed(rooms: (1...3000).map {
            RoomSummary(id: "!wa\($0):hs.invalid", name: "Demo \($0)", network: .whatsapp, preview: "")
        })
        #expect(inbox.rooms.allSatisfy { $0.loginID == nil })
        let vorher = inbox.dienstEingabenStand
        inbox.applyLoginMapping()
        #expect(inbox.rooms.allSatisfy { $0.loginID == "wa-1" })
        // One write is one presence change; row by row the presence changed at the first and at the last row.
        #expect(inbox.dienstEingabenStand == vorher + 1, "Die Zuordnung schrieb die Liste mehrfach")
        // Nothing to change: no write, so nothing redraws.
        let gemeldet = Meldung()
        withObservationTracking { _ = inbox.rooms } onChange: { gemeldet.setzen() }
        inbox.applyLoginMapping()
        #expect(!gemeldet.wert, "Eine Zuordnung ohne Änderung meldete eine Änderung")
    }

    /// Review F1-3: before the first bridge state, a view that asked whether a service is connected learns of its
    /// first chats.
    @Test func eineVerbindungsfrageMerktDieErstenChats() {
        let inbox = scratch.inbox()
        #expect(!inbox.isBridgeConnected(.whatsapp))
        let gemeldet = Meldung()
        withObservationTracking { _ = inbox.isBridgeConnected(.whatsapp) } onChange: { gemeldet.setzen() }
        inbox.labSeed(rooms: [RoomSummary(id: "!wa:hs.invalid", name: "Demo", network: .whatsapp, preview: "")])
        #expect(inbox.isBridgeConnected(.whatsapp))
        #expect(gemeldet.wert, "Die erste Raumliste erreichte die Frage nicht")
    }

    /// The rail no longer watches `rooms`: the service inputs outside the presence (connected bridges, login names,
    /// fresh logins) must tell a view on their own, and an unchanged connect must not.
    @Test func dienstEingabenOhneRaumlisteMeldenSich() {
        let inbox = scratch.inbox()
        _ = inbox.filterableServiceEntries
        let verbunden = Meldung()
        withObservationTracking { _ = inbox.filterableServiceEntries } onChange: { verbunden.setzen() }
        inbox.markBridgeConnected(.telegram)
        #expect(verbunden.wert, "Eine verbundene Bridge erreichte die Leiste nicht")
        let nochmal = Meldung()
        withObservationTracking { _ = inbox.filterableServiceEntries } onChange: { nochmal.setzen() }
        inbox.markBridgeConnected(.telegram)
        #expect(!nochmal.wert, "Eine unveränderte Verbindung meldete eine Änderung")
        let namen = Meldung()
        withObservationTracking { _ = inbox.serviceEntries } onChange: { namen.setzen() }
        inbox.labSeedLoginNames(["telegram/tg-1": "Labor"])
        #expect(namen.wert, "Ein Login-Name erreichte die Leiste nicht")
    }
}

private final class Meldung: @unchecked Sendable {
    private let lock = NSLock()
    private var gesetzt = false
    func setzen() { lock.withLock { gesetzt = true } }
    var wert: Bool { lock.withLock { gesetzt } }
}

private final class DienstCacheScratch {
    let name = Testsuite.name("dienstcache")
    let keychain = MemoryExtensionKeychain()
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-dienstcache-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: keychain),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
