import Foundation
import Observation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Build 1086 hung at start on the Mac: the rail rebuilt the whole tile list several times per row and pass, and
/// every repair pass of the rail document redrew the rail even when it changed nothing. Invented services, logins and
/// chats only; private defaults per test.
@Suite(.timeLimit(.minutes(1))) @MainActor struct RailStartTests {
    private let scratch = RailStartScratch()

    /// Eleven services with three logins each (Slack six) and forty chats per login: a heavy rail.
    private func schwereInbox() -> InboxModel {
        let inbox = scratch.inbox()
        var logins: [String: [BridgeLogin]] = [:]
        var raeume: [RoomSummary] = []
        for network in Network.allCases where network != .matrix {
            let liste = (1...(network == .slack ? 6 : 3)).map {
                BridgeLogin(network: network, loginID: "\(network.rawValue)-\($0)", remoteName: "Labor \($0)")
            }
            logins[network.rawValue] = liste
            for login in liste {
                for nummer in 1...40 {
                    var raum = RoomSummary(id: "!\(login.loginID)-\(nummer):hs.invalid", name: "Demo \(nummer)",
                                           network: network, preview: "", timestamp: Date(timeIntervalSince1970: Double(nummer)))
                    raum.loginID = login.loginID
                    raeume.append(raum)
                }
            }
        }
        inbox.labSeedLogins(logins)
        inbox.labSeed(rooms: raeume)
        return inbox
    }

    /// The rail asks for the entries many times per pass; they are built once per change of their inputs. Counted,
    /// not timed: a wall clock made this check flaky under load (review F4), a counted build states the same rule for
    /// any machine. Build 1086 built them on every read, and two hundred reads cost two hundred builds.
    @Test func dieDienstEintraegeEntstehenEinmalJeEingabe() {
        let inbox = schwereInbox()
        // Seeding may already have built them once (the model prunes its filters); the first read adds at most one.
        let vorErstem = inbox.dienstBerechnungen
        let erste = inbox.filterableServiceEntries
        let nachErstem = inbox.dienstBerechnungen
        #expect(nachErstem <= vorErstem + 1, "die erste Abfrage baut die Einträge höchstens einmal")
        var gleich = true
        for _ in 0..<200 where inbox.filterableServiceEntries != erste { gleich = false }
        #expect(gleich)
        #expect(inbox.dienstBerechnungen == nachErstem, "200 Abfragen bauen die Einträge nicht neu")

        // A new login is an input: the next read sees it and builds the entries once.
        var logins = inbox.bridgeLogins
        logins["signal", default: []].append(BridgeLogin(network: .signal, loginID: "signal-neu", remoteName: "Neu"))
        inbox.labSeedLogins(logins)
        #expect(inbox.serviceEntries.contains(ServiceLoginRef(network: .signal, loginID: "signal-neu")))
        #expect(inbox.dienstBerechnungen == nachErstem + 1, "ein neues Login baut die Einträge genau einmal")
        let nachLogin = inbox.dienstBerechnungen

        // A sync delivers chats of known services: the entries stay and are not built again.
        let vorher = inbox.filterableServiceEntries
        for nummer in 1...20 {
            var raum = RoomSummary(id: "!neu\(nummer):hs.invalid", name: "Neu", network: .telegram, preview: "")
            raum.loginID = "telegram-1"
            inbox.labSeed(rooms: inbox.rooms + [raum])
            #expect(inbox.filterableServiceEntries == vorher)
        }
        #expect(inbox.dienstBerechnungen == nachLogin, "neue Chats bekannter Dienste bauen die Einträge nicht neu")
        // A chat no login claims is an input: the login-less entry appears.
        var ohne = RoomSummary(id: "!ohne:hs.invalid", name: "Ohne", network: .telegram, preview: "")
        ohne.loginID = nil
        inbox.labSeed(rooms: inbox.rooms + [ohne])
        #expect(inbox.filterableServiceEntries.contains(ServiceLoginRef(network: .telegram)))
        #expect(inbox.dienstBerechnungen == nachLogin + 1, "ein Chat ohne Login baut die Einträge genau einmal")
    }

    /// A cached answer still tells Observation what it depends on: a view that read the entries redraws when a chat
    /// that changes them arrives (here the first chat no login claims), and not for one more chat of a known login,
    /// which every synced message would otherwise be.
    @Test func einGecachterWertMeldetEineNeueEingabe() {
        let inbox = schwereInbox()
        _ = inbox.filterableServiceEntries
        let bekannt = Meldung()
        withObservationTracking { _ = inbox.filterableServiceEntries } onChange: { bekannt.setzen() }
        var raum = RoomSummary(id: "!neu:hs.invalid", name: "Neu", network: .telegram, preview: "")
        raum.loginID = "telegram-1"
        inbox.labSeed(rooms: inbox.rooms + [raum])
        #expect(!bekannt.wert, "ein weiterer Chat eines bekannten Logins ändert die Einträge nicht")
        let gemeldet = Meldung()
        withObservationTracking { _ = inbox.filterableServiceEntries } onChange: { gemeldet.setzen() }
        var ohne = RoomSummary(id: "!ohne:hs.invalid", name: "Ohne", network: .telegram, preview: "")
        ohne.loginID = nil
        inbox.labSeed(rooms: inbox.rooms + [ohne])
        #expect(gemeldet.wert, "Der Cache verschluckte die Änderung der Räume")
        #expect(inbox.filterableServiceEntries.contains(ServiceLoginRef(network: .telegram)))
    }

    /// A repair pass that finds nothing to repair writes nothing: otherwise each `abgleich` redraws the rail.
    @Test func einAbgleichOhneAenderungMeldetNichts() {
        let defaults = scratch.defaults
        defaults.set("service:whatsapp,service:slack:a,service:slack:b,messages", forKey: RailLayout.orderKey)
        defaults.set(#"[{"id":"22222222-2222-2222-2222-222222222222","name":"Slack","slotIDs":["service:slack:a","service:slack:b"]}]"#,
                     forKey: RailLayout.foldersKey)
        let layout = RailLayout(defaults: defaults)
        layout.normalisiere(displayName: { $0 })
        let gemeldet = Meldung()
        withObservationTracking {
            _ = layout.orderIDs
            _ = layout.folders
            _ = layout.collapsed
        } onChange: { gemeldet.setzen() }
        for _ in 0..<3 { #expect(!layout.normalisiere(displayName: { $0 })) }
        layout.migrateSlots { $0 }
        #expect(!gemeldet.wert, "Ein Abgleich ohne Änderung meldete eine Änderung und zeichnete die Leiste neu")

        // A real change still reaches the rail.
        layout.setOrder(["service:slack:a", "service:whatsapp", "service:slack:b", "messages"])
        #expect(gemeldet.wert)
    }
}

/// Observation reports from whatever thread changed the value; the flag is read after the change returned.
private final class Meldung: @unchecked Sendable {
    private let lock = NSLock()
    private var gesetzt = false
    func setzen() { lock.withLock { gesetzt = true } }
    var wert: Bool { lock.withLock { gesetzt } }
}

/// Private defaults, removed with the suite instance: no test touches the preferences of the user.
private final class RailStartScratch {
    let name = Testsuite.name("railstart")
    let keychain = MemoryExtensionKeychain()
    var defaults: UserDefaults { Testsuite.defaults(name: name) }
    deinit { Testsuite.entferne(name) }

    @MainActor func inbox() -> InboxModel {
        let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs.invalid", deviceID: "GERAET",
                                    accessToken: "erfunden", refreshToken: nil)
        return InboxModel(store: MemorySessionStore(session),
                          dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mn-railstart-\(UUID().uuidString)"),
                          defaults: defaults, extensionSession: SharedExtensionSession(keychain: keychain),
                          signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
    }
}
