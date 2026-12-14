import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// #81 (20.11.2026): opened from a notification, the chat loaded 16 s and then showed "Chat konnte nicht geladen
/// werden". `Client.pause()` and `resume()` (matrix-sdk-ffi 26.10.27) keep no count and do not order each other: a
/// pause still on its way when the front resumed closed the stores again, and every timeline failed with
/// `EventCacheError(LockingStorage(TryLock(Backend(StoreClosed))))` until the next background. The pause and resume
/// of the app go through one line now (`Hintergrundpause.nacheinander`), and a pause the front overtook is dropped.
///
/// The rule runs without a server. The two journeys run the real SDK with a file store and the app's cross-process
/// lock against the invented lab homeserver:
///
/// ```
/// python3 Scripts/perf/fake_homeserver.py --port 18573 --rooms 4 --long-room 40 &
/// MN_FAKE_HOMESERVER=http://127.0.0.1:18573 swift test --filter OeffnenAusPushTests
/// ```
@MainActor @Suite(.serialized) struct OeffnenAusPushTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    private static let raum = "!raum0:fake.local"
    private static let ich = "@ich:fake.local"
    /// The notification's message, older than the newest one: the first unread the open must land on.
    private static let ziel = "$e0-30"

    // MARK: - The rule

    @Test func einFortsetzenWartetAufDiePauseDieNochUnterwegsIst() async throws {
        let reihe = Sendereihe()
        let tor = Tor()
        var ablauf: [String] = []
        let pause = Task {
            try await Hintergrundpause.nacheinander(reihe) {
                ablauf.append("pause beginnt")
                await tor.warte()
                ablauf.append("pause fertig")
            }
        }
        #expect(await Warten.bis { ablauf == ["pause beginnt"] })
        let fortsetzen = Task {
            try await Hintergrundpause.nacheinander(reihe) { ablauf.append("fortsetzen") }
        }
        // The resume is in line; it must not run beside the pause.
        #expect(await Warten.bis { reihe.hatWartende })
        #expect(ablauf == ["pause beginnt"])
        tor.oeffne()
        try await pause.value
        try await fortsetzen.value
        #expect(ablauf == ["pause beginnt", "pause fertig", "fortsetzen"])
    }

    @Test func einePauseDieDerVordergrundUeberholtFaelltWeg() async throws {
        let reihe = Sendereihe()
        let tor = Tor()
        var ablauf: [String] = []
        var pausiert = true
        let fortsetzen = Task {
            try await Hintergrundpause.nacheinander(reihe) {
                ablauf.append("fortsetzen beginnt")
                await tor.warte()
            }
        }
        #expect(await Warten.bis { ablauf == ["fortsetzen beginnt"] })
        // A borrow ends and asks for its pause while the front's resume runs; the front cleared the mark meanwhile.
        let pause = Task {
            try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert }) { ablauf.append("pause") }
        }
        #expect(await Warten.bis { reihe.hatWartende })
        pausiert = false
        tor.oeffne()
        try await fortsetzen.value
        try await pause.value
        #expect(ablauf == ["fortsetzen beginnt"])
    }

    @Test func einFehlerDerPauseErreichtDenAufrufer() async {
        struct Kaputt: Error {}
        await #expect(throws: Kaputt.self) {
            try await Hintergrundpause.nacheinander(Sendereihe()) { throw Kaputt() }
        }
    }

    // MARK: - The journeys (lab homeserver, real SDK)

    /// Warm start: the app was in front, went to the background (the pause is still on its way, a borrow's pause
    /// queued behind it) and the user opens it from the notification.
    @Test(.enabled(if: OeffnenAusPushTests.server != nil), .timeLimit(.minutes(3)))
    func warmstartOeffnetAusDerPushAnDerErstenUngelesenen() async throws {
        let l = try await anmelden()
        defer { l.aufraeumen() }
        let reihe = Sendereihe()
        var pausiert: Client? = l.client
        var pauseLaeuft = false
        let tor = Tor()
        await l.sync.stop()
        // The background's pause is on its way (held at the gate, so the front surely meets it there).
        let hintergrund = Task { try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) {
            pauseLaeuft = true
            await tor.warte()
            try await l.client.pause()
        } }
        #expect(await Warten.bis { pauseLaeuft })
        let leiheEndet = Task { try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) {
            try await l.client.pause()
        } }
        #expect(await Warten.bis { reihe.hatWartende })
        // `appImVordergrund` meets it: the mark goes first, then the resume in line, then the sync.
        pausiert = nil
        let vordergrund = Task {
            try await Hintergrundpause.nacheinander(reihe) { try await l.client.resume() }
            await l.sync.start()
        }
        tor.oeffne()
        try await hintergrund.value
        try await leiheEndet.value
        try await vordergrund.value
        try await oeffneUndPruefe(l, "Warmstart")
    }

    /// Cold start: launched in the background by the push, the client paused at the end of the start; the tap brings
    /// the app to the front and the open path starts at once, beside the resume.
    @Test(.enabled(if: OeffnenAusPushTests.server != nil), .timeLimit(.minutes(3)))
    func kaltstartOeffnetAusDerPushAnDerErstenUngelesenen() async throws {
        let l = try await anmelden()
        defer { l.aufraeumen() }
        let reihe = Sendereihe()
        var pausiert: Client? = l.client
        await l.sync.stop()
        try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) { try await l.client.pause() }
        // A background borrow (a Siri read for the notification) resumes and pauses again around its work.
        try await Hintergrundpause.nacheinander(reihe) { try await l.client.resume() }
        var pauseLaeuft = false
        let leiheEndet = Task { try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) {
            pauseLaeuft = true
            try await l.client.pause()
        } }
        #expect(await Warten.bis { pauseLaeuft })
        pausiert = nil
        let vordergrund = Task {
            try await Hintergrundpause.nacheinander(reihe) { try await l.client.resume() }
            await l.sync.start()
        }
        try await oeffneUndPruefe(l, "Kaltstart")
        try await leiheEndet.value
        try await vordergrund.value
    }

    /// The app's own path: `InboxModel` goes to the background and is back in front while its pause is still on its way
    /// (the sync stop comes first), then the chat opens from the notification through `selectRoom`.
    @Test(.enabled(if: OeffnenAusPushTests.server != nil), .timeLimit(.minutes(3)))
    func inboxZurueckInDenVordergrundWaehrendDiePauseLaeuft() async throws {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-push-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        let inbox = InboxModel(store: MemorySessionStore(nil), dataDirectory: ordner,
                               defaults: Testsuite.defaults("oeffnen-aus-push"),
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}),
                               repairTokens: MemoryRepairTokenStore())
        await inbox.login(homeserver: base.absoluteString, username: "ich", password: "erfunden")
        #expect(await Warten.bis(takt: .milliseconds(100)) { inbox.rooms.contains { $0.id == Self.raum } })
        // Into the background; the main actor runs it up to the sync stop, and the front comes before its pause.
        let hintergrund = Task { await inbox.appImHintergrund() }
        await Task.yield()
        await inbox.appImVordergrund()
        await hintergrund.value
        let beginn = ContinuousClock.now
        inbox.selectRoom(id: Self.raum, focusEventID: Self.ziel, fromNotification: true)
        let modell = try #require(inbox.conversation)
        let geladen = await Warten.bis(takt: .milliseconds(100)) {
            modell.errorMessage != nil
                || modell.rows.contains { if case .message(let m) = $0 { m.eventID == Self.ziel } else { false } }
        }
        print("labor.push Inbox: nach \(ContinuousClock.now - beginn), fehler=\(modell.errorMessage ?? "keiner")")
        #expect(geladen && modell.errorMessage == nil, "Inbox: \(modell.errorMessage ?? "Nachricht nicht geladen")")
        // Loaded at once, not after the build deadline's retries.
        #expect(ContinuousClock.now - beginn < Aufbaufrist.frist, "Inbox: Laden dauerte \(ContinuousClock.now - beginn)")
        inbox.selectRoom(id: nil)
    }

    /// The open from the notification: no error, and the notification's message is loaded (the first unread).
    private func oeffneUndPruefe(_ l: Labor, _ marke: String) async throws {
        let beginn = ContinuousClock.now
        let modell = ConversationModel(room: l.zimmer, client: l.client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: Self.ziel, fromNotification: true)
        await modell.open()
        print("labor.push \(marke): open nach \(ContinuousClock.now - beginn), fehler=\(modell.errorMessage ?? "keiner")")
        #expect(modell.errorMessage == nil, "\(marke): \(modell.errorMessage ?? "")")
        #expect(!modell.oeffnenGescheitert, "\(marke): Fehleransicht")
        // `rows` is published bundled, a moment after `open()` found the message.
        let geladen = await Warten.bis(takt: .milliseconds(100)) {
            modell.rows.contains { if case .message(let m) = $0 { m.eventID == Self.ziel } else { false } }
        }
        #expect(geladen, "\(marke): die Nachricht aus der Mitteilung fehlt im Verlauf")
        modell.abbrechen()
    }

    // MARK: - Lab plumbing

    private struct Labor {
        let client: Client
        let sync: SyncService
        let zimmer: Room
        let ordner: URL
        func aufraeumen() { try? FileManager.default.removeItem(at: ordner) }
    }

    /// Like the iPhone app: file store and the cross-process lock the notification extension shares.
    private func anmelden() async throws -> Labor {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-push-\(UUID().uuidString)")
        let daten = ordner.appendingPathComponent("data"), cache = ordner.appendingPathComponent("cache")
        for u in [daten, cache] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let halter = Sitzungshalter()
        let client = try await ClientBuilder().homeserverUrl(url: base.absoluteString)
            .sessionPaths(dataPath: daten.path, cachePath: cache.path)
            .slidingSyncVersionBuilder(versionBuilder: .native)
            .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "main"))
            .setSessionDelegate(sessionDelegate: halter)
            .build()
        try await client.login(username: "ich", password: "erfunden", initialDeviceName: "Labor", deviceId: nil)
        halter.session = try client.session()
        let sync = try await client.syncService().finish()
        await sync.start()
        guard let zimmer = await Warten.wert(takt: .milliseconds(100), { try? client.getRoom(roomId: Self.raum) }) else {
            throw LaborFehler("Raum 0 erreichte den Client nicht")
        }
        return Labor(client: client, sync: sync, zimmer: zimmer, ordner: ordner)
    }
}

/// The multi-process lock needs a session delegate (the app's is the keychain); the lab keeps the session in memory.
private final class Sitzungshalter: ClientSessionDelegate, @unchecked Sendable {
    var session: Session?
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let session else { throw LaborFehler("keine Sitzung") }
        return session
    }
    func saveSessionInKeychain(session: Session) { self.session = session }
}

/// A step that holds until the test lets it go.
@MainActor private final class Tor {
    private var offen = false
    private var wartende: [CheckedContinuation<Void, Never>] = []
    func warte() async {
        guard !offen else { return }
        await withCheckedContinuation { wartende.append($0) }
    }
    func oeffne() {
        offen = true
        wartende.forEach { $0.resume() }
        wartende = []
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}
