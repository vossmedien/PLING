import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// A chat opened from a notification while the iPhone app was in the background: the client is paused (stores
/// released, `Hintergrundpause`) and the open path may run before `Client.resume()` is through. Invented lab homeserver,
/// real SDK with a file store (the in-memory store hides the pause), real `ConversationModel`.
///
/// ```
/// python3 Scripts/perf/fake_homeserver.py --port 18571 --rooms 4 --long-room 40 &
/// MN_FAKE_HOMESERVER=http://127.0.0.1:18571 swift test --filter MitteilungOeffnenLabTests
/// ```
@MainActor @Suite(.serialized) struct MitteilungOeffnenLabTests {
    private nonisolated static var server: URL? {
        ProcessInfo.processInfo.environment["MN_FAKE_HOMESERVER"].flatMap(URL.init(string:))
    }

    private static let raum = "!raum0:fake.local"
    private static let ich = "@ich:fake.local"

    @Test(.enabled(if: MitteilungOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func laufendeAppOeffnetOhneFehler() async throws {
        let l = try await anmelden()
        defer { l.aufraeumen() }
        let modell = ConversationModel(room: l.zimmer, client: l.client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$e0-30", fromNotification: true)
        await modell.open()
        #expect(modell.errorMessage == nil, "laufende App: \(modell.errorMessage ?? "")")
        modell.abbrechen()
    }

    @Test(.enabled(if: MitteilungOeffnenLabTests.server != nil), .timeLimit(.minutes(3)))
    func hintergrundMitPausiertemClientOeffnetNachDemFortsetzen() async throws {
        let l = try await anmelden()
        defer { l.aufraeumen() }
        await l.sync.stop()
        try await l.client.pause()
        // The tap arrives, the open path starts at once; `Client.resume()` comes a moment later (`appImVordergrund`).
        let fortsetzen = Task {
            try? await Task.sleep(for: .milliseconds(400)) // warte-ok: Fortsetzen des Vordergrundwechsels, Verzögerung simuliert
            try await l.client.resume()
            await l.sync.start()
        }
        let modell = ConversationModel(room: l.zimmer, client: l.client, ownUserID: Self.ich, summary: nil,
                                       focusEventID: "$e0-30", fromNotification: true)
        await modell.open()
        print("labor.mitteilung.pausiert fehler=\(modell.errorMessage ?? "keiner")")
        #expect(modell.errorMessage == nil, "pausierter Client: \(modell.errorMessage ?? "")")
        try await fortsetzen.value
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

    private func anmelden() async throws -> Labor {
        let base = try #require(Self.server)
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("mn-mitteilung-\(UUID().uuidString)")
        let daten = ordner.appendingPathComponent("data"), cache = ordner.appendingPathComponent("cache")
        for u in [daten, cache] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let client = try await ClientBuilder().homeserverUrl(url: base.absoluteString)
            .sqliteStore(config: SqliteStoreBuilder(dataPath: daten.path, cachePath: cache.path))
            .slidingSyncVersionBuilder(versionBuilder: .native).build()
        try await client.login(username: "ich", password: "erfunden", initialDeviceName: "Labor", deviceId: nil)
        let sync = try await client.syncService().finish()
        await sync.start()
        guard let zimmer = await Warten.wert(takt: .milliseconds(100), { try? client.getRoom(roomId: Self.raum) }) else {
            throw LaborFehler("Raum 0 erreichte den Client nicht")
        }
        return Labor(client: client, sync: sync, zimmer: zimmer, ordner: ordner)
    }
}

private struct LaborFehler: Error, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}
