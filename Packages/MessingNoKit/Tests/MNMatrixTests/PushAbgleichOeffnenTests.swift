import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// #80: a message push wakes the app in the background (content-available). `PushDelegate` resumes the client and
/// starts the sync (`appImVordergrund`), waits for the message and then stops and pauses again (`appImHintergrund`).
/// The user often opens the app from that very banner while the wake's pause is on its way. This journey runs exactly
/// those steps through the client's line (#81, `Hintergrundpause.nacheinander`) with the real SDK, a file store and
/// the app's cross-process lock against the invented lab homeserver: the open must find its stores, never
/// `StoreClosed`.
///
/// ```
/// python3 Scripts/perf/fake_homeserver.py --port 18573 --rooms 4 --long-room 40 &
/// MN_FAKE_HOMESERVER=http://127.0.0.1:18573 swift test --filter PushAbgleichOeffnenTests
/// ```
@MainActor @Suite(.serialized) struct PushAbgleichOeffnenTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    private static let raum = "!raum0:fake.local"
    private static let ich = "@ich:fake.local"
    private static let ziel = "$e0-30"

    @Test(.enabled(if: PushAbgleichOeffnenTests.server != nil), .timeLimit(.minutes(3)))
    func derWeckabgleichTrifftAufDasOeffnenAusDerPush() async throws {
        let l = try await anmelden()
        defer { try? FileManager.default.removeItem(at: l.ordner) }
        let reihe = Sendereihe()
        // In the background: sync stopped, client paused (`appImHintergrund`).
        var pausiert: Client? = l.client
        await l.sync.stop()
        try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) { try await l.client.pause() }
        // The push wakes the app: `appImVordergrund` clears the mark, resumes in line and starts the sync.
        pausiert = nil
        try await Hintergrundpause.nacheinander(reihe) { try await l.client.resume() }
        await l.sync.start()
        // The wake ends: `appImHintergrund` stops the sync, sets the mark and pauses in line ...
        await l.sync.stop()
        pausiert = l.client
        var pauseLaeuft = false
        let weckEnde = Task { try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) {
            pauseLaeuft = true
            try await l.client.pause()
        } }
        #expect(await Warten.bis { pauseLaeuft })
        // ... while the user taps the banner: the front clears the mark and resumes behind the pause.
        pausiert = nil
        try await Hintergrundpause.nacheinander(reihe) { try await l.client.resume() }
        await l.sync.start()
        try await weckEnde.value
        // A second push's wake ending after the tap finds no mark and pauses nothing.
        let spaet = Task { try await Hintergrundpause.nacheinander(reihe, nurWenn: { pausiert === l.client }) {
            try await l.client.pause()
        } }
        try await spaet.value

        let modell = ConversationModel(room: l.zimmer, client: l.client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: Self.ziel, fromNotification: true)
        await modell.open()
        #expect(modell.errorMessage == nil, "\(modell.errorMessage ?? "")")
        #expect(!modell.oeffnenGescheitert)
        let geladen = await Warten.bis(takt: .milliseconds(100)) {
            modell.rows.contains { if case .message(let m) = $0 { m.eventID == Self.ziel } else { false } }
        }
        #expect(geladen, "die Nachricht aus der Mitteilung fehlt im Verlauf")
        modell.abbrechen()
    }

    private struct Labor {
        let client: Client
        let sync: SyncService
        let zimmer: Room
        let ordner: URL
    }

    /// Like the iPhone app: file store and the cross-process lock the notification extension shares.
    private func anmelden() async throws -> Labor {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-weck-\(UUID().uuidString)")
        let daten = ordner.appendingPathComponent("data"), cache = ordner.appendingPathComponent("cache")
        for u in [daten, cache] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let halter = Weckhalter()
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
        let zimmer = try #require(await Warten.wert(takt: .milliseconds(100), { try? client.getRoom(roomId: Self.raum) }))
        return Labor(client: client, sync: sync, zimmer: zimmer, ordner: ordner)
    }
}

/// The multi-process lock needs a session delegate (the app's is the keychain); the lab keeps the session in memory.
private final class Weckhalter: ClientSessionDelegate, @unchecked Sendable {
    var session: Session?
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let session else { throw CocoaError(.userCancelled) }
        return session
    }
    func saveSessionInKeychain(session: Session) { self.session = session }
}
