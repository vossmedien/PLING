import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// A keychain that does not answer is no sign-out (16.11.2026, build 1799): Pling started with a foreign HOME found
/// no keychain (-25307), offered a new sign-in, and that sign-in rebuilt the store. These cases hold the line.
@MainActor @Suite(.serialized) struct SitzungLesenTests {
    /// A store whose reads fail as often as asked, then answer with its session. Records every clear.
    final class StoerrischerSpeicher: SessionStore, @unchecked Sendable {
        private let lock = NSLock()
        private var session: StoredSession?
        private var fehlschlaege: Int
        private let fehler: Error
        private(set) var geleert = 0
        private(set) var gespeichert = 0

        init(_ session: StoredSession?, fehlschlaege: Int, fehler: Error = KeychainError(status: -25307)) {
            self.session = session
            self.fehlschlaege = fehlschlaege
            self.fehler = fehler
        }

        func load() -> StoredSession? { (try? laden()) ?? nil }
        func laden() throws -> StoredSession? {
            try lock.withLock {
                if fehlschlaege > 0 { fehlschlaege -= 1; throw fehler }
                return session
            }
        }
        func save(_ session: StoredSession) throws { lock.withLock { gespeichert += 1; self.session = session } }
        func clear() { lock.withLock { geleert += 1; session = nil } }
    }

    private let suite = Testsuite.name("sitzunglesen")
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sitzunglesen-\(UUID().uuidString)")
    private let session = StoredSession(homeserverURL: "https://hs.invalid", userID: "@ich:hs", deviceID: "GERAET",
                                        accessToken: "erfunden", refreshToken: nil)

    private func inbox(_ store: SessionStore) throws -> InboxModel {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("erfunden".utf8).write(to: directory.appendingPathComponent("chatverlauf"))
        let inbox = InboxModel(store: store, dataDirectory: directory, defaults: Testsuite.defaults(name: suite),
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {})).mitEigenenCaches()
        inbox.sitzungsLesepause = .zero
        return inbox
    }

    private var storeIstDa: Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("chatverlauf").path)
    }

    @Test func einDauerhafterSchluesselbundfehlerMeldetNichtAb() async throws {
        let store = StoerrischerSpeicher(session, fehlschlaege: .max)
        let inbox = try inbox(store)
        await inbox.restore()
        guard case .offline(let text) = inbox.state else { Issue.record("Zustand \(inbox.state)"); return }
        #expect(text.contains("nicht abgemeldet"))
        #expect(text.contains("-25307"))
        #expect(inbox.errorMessage == text)
        #expect(!inbox.needsSignIn)
        #expect(store.geleert == 0)
        #expect(storeIstDa)
    }

    @Test func einFremderBenutzerordnerMeldetNichtAb() async throws {
        let store = StoerrischerSpeicher(session, fehlschlaege: .max, fehler: FremderBenutzerordner(home: "/fremd"))
        let inbox = try inbox(store)
        await inbox.restore()
        guard case .offline(let text) = inbox.state else { Issue.record("Zustand \(inbox.state)"); return }
        #expect(text.contains("fremden Benutzerordner"))
        #expect(!inbox.needsSignIn)
        #expect(store.geleert == 0)
        #expect(storeIstDa)
    }

    /// A short hiccup is read again: the second answer counts, the empty one stays signed out.
    @Test func einVoruebergehenderFehlerWirdErneutGelesen() async throws {
        let store = StoerrischerSpeicher(nil, fehlschlaege: 2)
        let inbox = try inbox(store)
        await inbox.restore()
        #expect(inbox.state == .signedOut)
        #expect(inbox.errorMessage == nil)
        #expect(store.geleert == 0)
    }

    /// Three reads after the first one, then the start gives up loudly; the third may still answer.
    @Test func dieStartleseGrenzeIstDreiVersuche() async throws {
        let gerade = StoerrischerSpeicher(session, fehlschlaege: 3)
        let a = try inbox(gerade)
        await a.restore()
        #expect(a.errorMessage == nil)
        #expect(a.storedHomeserver == session.homeserverURL)
        let zuViel = StoerrischerSpeicher(session, fehlschlaege: 4)
        let b = try inbox(zuViel)
        await b.restore()
        guard case .offline = b.state else { Issue.record("Zustand \(b.state)"); return }
        #expect(!b.needsSignIn)
    }

    /// The sign-in checks the keychain before it deletes anything.
    @Test func dieAnmeldungLoeschtOhneSchluesselbundNichts() async throws {
        let store = StoerrischerSpeicher(nil, fehlschlaege: .max)
        let inbox = try inbox(store)
        await inbox.login(homeserver: "https://hs.invalid", username: "ich", password: "erfunden")
        #expect(inbox.errorMessage?.contains("nicht abgemeldet") == true)
        #expect(storeIstDa)
        #expect(store.gespeichert == 0)
        #expect(inbox.state == .signedOut)
    }

    /// A store a sign-in rebuilt names its device before the keychain save; for another session it is refused.
    @Test func einStoreEinesAnderenGeraetsWirdAbgelehnt() {
        let alt = StoreIdentity(userID: "@ich:hs", deviceID: "ALT")
        let neu = StoreIdentity(userID: "@ich:hs", deviceID: "NEU")
        #expect(StoreIdentity.restoreDecision(for: StoreIdentity.check(stored: neu, expected: alt)) == .refuse)
        // The marker a running sign-in leaves before it knows its device.
        let laufend = StoreIdentity(userID: "", deviceID: "")
        #expect(StoreIdentity.restoreDecision(for: StoreIdentity.check(stored: laufend, expected: alt)) == .refuse)
    }

    @Test func derBenutzerordnerWirdVerglichen() {
        #expect(FremderBenutzerordner.pruefen(home: "/Users/ich", eigener: "/Users/ich") == nil)
        #expect(FremderBenutzerordner.pruefen(home: "/Users/ich/", eigener: "/Users/ich") == nil)
        #expect(FremderBenutzerordner.pruefen(home: nil, eigener: "/Users/ich") == nil)
        let konto = "/Users/ich/Library/Application Support/Terminal Cockpit/Accounts/X"
        #expect(FremderBenutzerordner.pruefen(home: konto, eigener: "/Users/ich")?.home == konto)
    }

    @Test func einSpeicherfehlerNachDerAnmeldungIstBenannt() {
        let text = InboxModel.describe(KeychainError(status: -25307))
        #expect(text.contains("Schlüsselbund"))
        #expect(text.contains("-25307"))
        #expect(text != "Anmeldung fehlgeschlagen.")
    }
}
