import Foundation
import Testing
@testable import MNMatrix
import MNTestSupport

/// Lab: the real `InboxModel` and the real SDK against the invented homeserver (`Scripts/perf/fake_homeserver.py
/// --login-raum`). Its provisioning answers `whoami` with `logins: []` while the invented WhatsApp login's personal
/// filtering space stays joined: the load failure `bridgev2` reports that way. The chats must stay visible and the
/// service marked, also after a restart. Slack has no login spaces and answers no login either: the start cleanup of
/// the service (`cleanUpOrphanedRooms`) finds no proof and keeps its chats, marked. The leave of the space (a real logout) runs against Tuwunel in
/// `Scripts/abmelden-labor.sh`, step 7. Invented ids only.
///
/// `Scripts/bridge-ladefehler-labor.sh` starts the server and runs this suite in its own process.
@MainActor @Suite(.serialized) struct BridgeLadefehlerLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER_LOGINRAUM"].flatMap(URL.init(string:))
    }

    /// WhatsApp rooms of the lab server (every fifth room starting at 1) and the invented login's space.
    private static let chat = "!raum1:fake.local"
    private static let login = "erfunden-whatsapp"
    /// Slack rooms of the lab server (every fifth room starting at 4), team "slack".
    private static let slackChats = ["!raum4:fake.local", "!raum9:fake.local"]

    private func slackSichtbar(_ inbox: InboxModel) -> Bool {
        Self.slackChats.allSatisfy { id in inbox.rooms.contains { $0.id == id } }
    }

    @Test(.enabled(if: BridgeLadefehlerLabTests.server != nil), .timeLimit(.minutes(4)))
    func ladefehlerBehaeltDieChatsUeberDenNeustart() async throws {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-ladefehler-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        let suite = Testsuite.name("ladefehler")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let store = MemorySessionStore(nil)

        let erste = try await angemeldet(base, store: store, defaults: defaults, ordner: ordner)
        // The app's own index fetch reads the space and attributes the chat to the invented login.
        _ = try await warte(bis: 40) { erste.loginForRoom(Self.chat) == Self.login ? true : nil }
        await erste.refreshBridgeAvailability()
        await erste.labRunStartupCleanup()
        let sichtbar = erste.rooms.contains { $0.id == Self.chat }
        print("labor.ladefehler lauf=1 sichtbar=\(sichtbar) gestoert=\(erste.verbindungGestoert(.whatsapp)) logins=\(erste.logins(for: .whatsapp).map(\.loginID))")
        #expect(sichtbar, "Ladefehler blendete den Chat aus")
        #expect(erste.verbindungGestoert(.whatsapp))
        print("labor.ladefehler lauf=1 slack=\(slackSichtbar(erste)) slackGestoert=\(erste.verbindungGestoert(.slack))")
        #expect(slackSichtbar(erste), "Die Startbereinigung blendete Slack ohne Beleg aus")
        #expect(erste.verbindungGestoert(.slack))

        // Restart: a new model on the same account state, the bridge still answers without the login.
        let zweite = try await angemeldet(base, store: store, defaults: defaults, ordner: ordner)
        await zweite.refreshBridgeAvailability()
        await zweite.labRunStartupCleanup()
        _ = try? await warte(bis: 5) { zweite.rooms.contains { $0.id == Self.chat } ? true : nil }
        let nachNeustart = zweite.rooms.contains { $0.id == Self.chat }
        print("labor.ladefehler lauf=2 sichtbar=\(nachNeustart) gestoert=\(zweite.verbindungGestoert(.whatsapp))")
        #expect(nachNeustart, "Nach dem Neustart fehlte der Chat")
        #expect(zweite.verbindungGestoert(.whatsapp))
        #expect(zweite.connectedServices.contains(.whatsapp))
        print("labor.ladefehler lauf=2 slack=\(slackSichtbar(zweite)) slackGestoert=\(zweite.verbindungGestoert(.slack))")
        #expect(slackSichtbar(zweite), "Nach dem Neustart fehlten die Slack-Chats")
        #expect(zweite.verbindungGestoert(.slack))
    }

    // MARK: - Lab plumbing

    private func angemeldet(_ base: URL, store: MemorySessionStore, defaults: UserDefaults,
                            ordner: URL) async throws -> InboxModel {
        let inbox = InboxModel(store: store, dataDirectory: ordner.appendingPathComponent(UUID().uuidString),
                               defaults: defaults,
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}),
                               repairTokens: MemoryRepairTokenStore())
        await inbox.login(homeserver: base.absoluteString, username: "ich", password: "erfunden")
        _ = try await warte(bis: 40) { inbox.rooms.contains { $0.id == Self.chat } ? true : nil }
        return inbox
    }

    /// Waits for a lab state through `Warten`; `sekunden` is the hang boundary, never an expected duration.
    private func warte<T>(bis sekunden: Int, _ pruefung: () async throws -> T?) async throws -> T {
        guard let wert = try await Warten.wert(grenze: .seconds(sekunden), takt: .milliseconds(250), pruefung) else {
            throw LaborFehler("Zustand trat bis zur Hängegrenze nicht ein")
        }
        return wert
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}
