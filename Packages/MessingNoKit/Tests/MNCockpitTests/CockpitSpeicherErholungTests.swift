import Foundation
import MNAccess
@testable import MNCockpit
import MNCockpitLab
import Testing

/// #69: one failed read or write of the service's store held `store_failed` until a restart. A passing keychain or
/// file hiccup now heals at the next tick, a failed read never writes an empty state over the file, and the key is
/// never replaced while a file sealed with it exists.
@Suite("Cockpit #69: Dienst-Speicher erholt sich")
struct CockpitSpeicherErholungTests {
    /// A keychain that can be made to refuse reads or writes for a while, as a locked or busy one does.
    final class Schluesselbund: SecretStorage, @unchecked Sendable {
        struct Gesperrt: Error {}
        private let lock = NSLock()
        private let inner = MNCockpitLab.MemorySecretStorage()
        private var lesenGesperrt = false
        private var schreibenGesperrt = false
        private var schreibvorgaenge = 0

        func sperren(lesen: Bool, schreiben: Bool = false) {
            lock.withLock { lesenGesperrt = lesen; schreibenGesperrt = schreiben }
        }

        var geschrieben: Int { lock.withLock { schreibvorgaenge } }

        func read(_ account: String) -> Data? {
            lock.withLock { lesenGesperrt } ? nil : inner.read(account)
        }

        func write(_ data: Data, account: String) throws {
            if lock.withLock({ schreibenGesperrt }) { throw Gesperrt() }
            lock.withLock { schreibvorgaenge += 1 }
            try inner.write(data, account: account)
        }

        func delete(_ account: String) { inner.delete(account) }
    }

    private static func ordner() -> CockpitPaths {
        CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-speicher-\(UUID().uuidString)"))
    }

    private static func gefuellt(_ paths: CockpitPaths, _ secrets: Schluesselbund) async {
        let store = CockpitStore(paths: paths, secrets: secrets)
        await store.mutate { $0.pins = [CockpitDevicePin(deviceID: "LABOR", curve25519Key: "k")] }
    }

    @Test("Vorübergehend unlesbarer Schlüssel: kein leerer Zustand über der Datei, Erholung beim nächsten Takt")
    func lesefehlerErholtSich() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        await Self.gefuellt(paths, secrets)
        let vorher = try Data(contentsOf: paths.stateFile)

        secrets.sperren(lesen: true)
        let store = CockpitStore(paths: paths, secrets: secrets)
        #expect(await store.health() == .unreadable)
        #expect(await store.fehler == .schluesselFehlt)
        // A change while unreadable never reaches the file (B7), and no new key replaces the old one.
        await store.mutate { $0.pins = [] }
        #expect(try Data(contentsOf: paths.stateFile) == vorher)
        #expect(secrets.geschrieben == 1)

        secrets.sperren(lesen: false)
        #expect(await store.health() == .ok)
        #expect(await store.fehler == nil)
        #expect(await store.load().pins.map(\.deviceID) == ["LABOR"])
        await store.mutate { $0.seenEventIDs = ["nach-erholung"] }
        let neu = CockpitStore(paths: paths, secrets: secrets)
        #expect(await neu.load().seenEventIDs == ["nach-erholung"])
        #expect(await neu.load().pins.map(\.deviceID) == ["LABOR"])
    }

    @Test("Vorübergehender Schreibfehler: der Takt schreibt den gehaltenen Zustand nach, ohne Neustart")
    func schreibfehlerErholtSich() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        await Self.gefuellt(paths, secrets)
        let store = CockpitStore(paths: paths, secrets: secrets)
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        _ = await engine.tick()
        #expect(await engine.currentStatus().service == .running)

        // The folder refuses the atomic write, as a full or busy volume would.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: paths.directory.path)
        await store.mutate { $0.seenEventIDs = ["waehrend-fehler"] }
        #expect(await store.health() == .unwritable)
        guard case .dateiSchreiben = try #require(await store.fehler) else {
            Issue.record("Grund fehlt: \(String(describing: await store.fehler))")
            return
        }
        _ = await engine.tick()
        #expect(await engine.currentStatus().service == .storeFailed)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.directory.path)
        _ = await engine.tick()
        #expect(await engine.currentStatus().service == .running)
        #expect(await store.fehler == nil)
        let neu = CockpitStore(paths: paths, secrets: secrets)
        #expect(await neu.load().seenEventIDs == ["waehrend-fehler"])
    }

    @Test("Schlüsselbund kurz nicht lesbar beim Schreiben: der bekannte Schlüssel versiegelt, kein neuer entsteht")
    func bekannterSchluesselBleibt() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        await Self.gefuellt(paths, secrets)
        let store = CockpitStore(paths: paths, secrets: secrets)
        #expect(await store.health() == .ok)

        secrets.sperren(lesen: true, schreiben: true)
        await store.mutate { $0.seenEventIDs = ["gesperrt"] }
        #expect(await store.health() == .ok)
        #expect(secrets.geschrieben == 1)

        secrets.sperren(lesen: false)
        let neu = CockpitStore(paths: paths, secrets: secrets)
        #expect(await neu.load().seenEventIDs == ["gesperrt"])
    }

    @Test("Ohne lesbaren Schlüssel über einer vorhandenen Datei wird nie ein neuer angelegt")
    func keinNeuerSchluesselUeberDatei() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        await Self.gefuellt(paths, secrets)
        let vorher = try Data(contentsOf: paths.stateFile)
        secrets.sperren(lesen: true)
        let store = CockpitStore(paths: paths, secrets: secrets)
        for _ in 0..<3 { _ = await store.health() }
        #expect(await store.health() == .unreadable)
        #expect(secrets.geschrieben == 1)
        #expect(try Data(contentsOf: paths.stateFile) == vorher)
    }

    @Test("Abmelden löscht Datei und Schlüssel am Store vorbei: der nächste Schreibvorgang versiegelt passend neu")
    func abmeldenVonAussen() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        let store = CockpitStore(paths: paths, secrets: secrets)
        await store.mutate { $0.seenEventIDs = ["vorher"] }
        // As `SignOutCleanup` does: folder and key go, the store instance stays.
        secrets.delete(CockpitStore.keyAccount)
        try FileManager.default.removeItem(at: paths.stateFile)
        await store.mutate { $0.seenEventIDs = ["nachher"] }
        #expect(await store.health() == .ok)
        #expect(secrets.geschrieben == 2)
        let neu = CockpitStore(paths: paths, secrets: secrets)
        #expect(await neu.health() == .ok)
        #expect(await neu.load().seenEventIDs == ["nachher"])
    }

    @Test("Ordner antwortet nicht: unbekannt ist nicht leer, kein leerer Zustand und kein neuer Schlüssel")
    func unbekannterOrdnerIstNichtLeer() async throws {
        let paths = Self.ordner(), secrets = Schluesselbund()
        await Self.gefuellt(paths, secrets)
        let vorher = try Data(contentsOf: paths.stateFile)
        let store = CockpitStore(paths: paths, secrets: secrets)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: paths.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.directory.path) }
        secrets.sperren(lesen: true)
        #expect(await store.health() == .unreadable)
        #expect(await store.fehler == .dateiLesen(Int(EACCES)))
        await store.mutate { $0.pins = [] }
        _ = await store.health()

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.directory.path)
        #expect(try Data(contentsOf: paths.stateFile) == vorher)
        #expect(secrets.geschrieben == 1)
        secrets.sperren(lesen: false)
        #expect(await store.health() == .ok)
        #expect(await store.load().pins.map(\.deviceID) == ["LABOR"])
    }

    @Test("Cockpit-Zeile: bei fehlerhaftem Dienst-Speicher keine veraltete Rückfrage und keine Marke")
    @MainActor
    func zeileOhneVeralteteFrage() async {
        let now = Date(timeIntervalSince1970: 1_794_480_000)
        let store = CockpitStore(paths: Self.ordner(), secrets: MNCockpitLab.MemorySecretStorage(), now: { now })
        let session = "00000069-0000-4000-8000-0000000000a1"
        await store.mutate { state in
            state.ensureConversation(.session(session), title: "Laborprojekt", subtitle: "Laborsession")
            let info = CockpitQuestionInfo(eventID: "labor-frage-alt", eventRevision: 1, title: "Alt")
            state.questions[info.eventID] = CockpitQuestionState(info: info, sessionID: session,
                                                                 text: "Veraltete Laborfrage?")
            state.append(CockpitMessage(date: now, role: .cockpit, text: "Veraltete Laborfrage?", kind: .question,
                                        question: info), to: .session(session))
            state.status = CockpitStatusEvent(service: .running, cockpit: .connected, since: now, at: now)
            state.lastHeartbeat = now
        }
        let model = CockpitModel(store: store, isConfigured: true, now: { now })
        await model.refresh()
        #expect(model.listenZeile == "Laborprojekt: Veraltete Laborfrage?")
        #expect(model.offenAnzahl == 1)

        await store.mutate { $0.status?.service = .storeFailed }
        await model.refresh()
        #expect(model.statusLine == CockpitRejection.storeFailed.text)
        #expect(model.listenZeile == CockpitModel.speicherFehlerZeile)
        #expect(!model.listenZeile.contains("Laborfrage"))
        #expect(model.offenAnzahl == 0)
        #expect(!model.zusammenfassung.contains("Rückfrage"))
        #expect(model.conversations.first?.displayTime == nil)
    }
}
