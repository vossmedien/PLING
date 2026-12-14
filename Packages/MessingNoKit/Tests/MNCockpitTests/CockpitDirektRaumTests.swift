import Foundation
import Testing
@testable import MNCockpit

/// A regression that waits on the never-answering `frisch` must fail, not hang the run (review #49/#51).
@Suite("Cockpit: frisches m.direct vor der Kopplung", .timeLimit(.minutes(1)))
struct CockpitDirektRaumTests {
    @Test("Der Serverabruf liest das globale m.direct des eigenen Kontos, nie den lokalen Speicher")
    func serverRequestTargetsGlobalAccountData() throws {
        let anfrage = try CockpitDirektRaum.serverAnfrage(homeserver: "https://labor.invalid/",
                                                          nutzer: "@pling:labor.invalid", token: "LABORTOKEN")
        #expect(anfrage.url?.absoluteString
                == "https://labor.invalid/_matrix/client/v3/user/@pling:labor.invalid/account_data/m.direct")
        #expect(anfrage.httpMethod == "GET")
        #expect(anfrage.value(forHTTPHeaderField: "Authorization") == "Bearer LABORTOKEN")
        #expect(anfrage.timeoutInterval == 15)
    }

    @Test("Antwort des Servers: Inhalt, leeres Konto, sonst Fehler ohne Schreiben")
    func serverAnswer() throws {
        #expect(try CockpitDirektRaum.serverInhalt(daten: Data(#"{"@a:l.invalid":["!r:l.invalid"]}"#.utf8), status: 200)
                == #"{"@a:l.invalid":["!r:l.invalid"]}"#)
        #expect(try CockpitDirektRaum.serverInhalt(daten: Data(#"{"errcode":"M_NOT_FOUND"}"#.utf8), status: 404) == "{}")
        #expect(throws: CockpitDirektRaum.ServerFehler.status(404)) {
            try CockpitDirektRaum.serverInhalt(daten: Data("<html>".utf8), status: 404)
        }
        for status in [401, 429, 500, 0] {
            #expect(throws: CockpitDirektRaum.ServerFehler.status(status)) {
                try CockpitDirektRaum.serverInhalt(daten: Data(#"{"errcode":"M_UNKNOWN"}"#.utf8), status: status)
            }
        }
    }

    /// The local snapshot lacks the DM created by another device. Only `frisch` delivers that entry.
    private final class Zustand: @unchecked Sendable {
        let lock = NSLock()
        var geschrieben: String?
        var poll = 0
        var gelesen = false
        func lies() -> String {
            lock.withLock {
                gelesen = true
                return #"{"@freund:labor.invalid":["!neu:labor.invalid"]}"#
            }
        }
        func schreibe(_ text: String) { lock.withLock { geschrieben = text } }
        func tick() { lock.withLock { poll += 1 } }
        var gewaehlt: Bool { lock.withLock { geschrieben != nil && poll == 2 } }
    }

    @Test("Ein DM vom zweiten Gerät bleibt erhalten; erst frische Daten lesen, dann schreiben und Echo abwarten")
    func freshDataPreservesAnotherDevicesDM() async throws {
        let zustand = Zustand()
        let schritt = try await CockpitDirektRaum.festlegen(
            dienst: "@dienst:labor.invalid", raum: "!transport:labor.invalid",
            frisch: { zustand.lies() }, schreiben: { zustand.schreibe($0) },
            gewaehlt: { zustand.gewaehlt }, warten: { zustand.tick() })
        #expect(schritt == .raumUmgestellt)
        #expect(zustand.gelesen)
        #expect(zustand.poll == 2)
        let text = try #require(zustand.geschrieben)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: [String]])
        #expect(json == ["@freund:labor.invalid": ["!neu:labor.invalid"], "@dienst:labor.invalid": ["!transport:labor.invalid"]])
    }

    @Test("Unbekanntes m.direct schreibt nichts", arguments: [nil, "kein JSON", "[]"] as [String?])
    func unknownDataWritesNothing(_ roh: String?) async throws {
        let zustand = Zustand()
        let schritt = try await CockpitDirektRaum.festlegen(
            dienst: "@dienst:labor.invalid", raum: "!transport:labor.invalid", frisch: { roh },
            schreiben: { zustand.schreibe($0) }, gewaehlt: { false }, warten: { zustand.tick() })
        #expect(schritt == nil)
        #expect(zustand.geschrieben == nil)
        #expect(zustand.poll == 0)
    }

    @Test("Ohne frischen Sync wird nichts geschrieben; der Fehler erreicht den Aufrufer")
    func failedSyncDoesNotWrite() async {
        let zustand = Zustand()
        await #expect(throws: CancellationError.self) {
            _ = try await CockpitDirektRaum.festlegen(
                dienst: "@dienst:labor.invalid", raum: "!transport:labor.invalid", frisch: { throw CancellationError() },
                schreiben: { zustand.schreibe($0) }, gewaehlt: { false }, warten: { zustand.tick() })
        }
        #expect(zustand.geschrieben == nil)
    }

    @Test("Ein fehlendes Echo wird begrenzt geprüft und endet ohne Erfolg")
    func missingEchoIsBounded() async throws {
        let zustand = Zustand()
        let schritt = try await CockpitDirektRaum.festlegen(
            dienst: "@dienst:labor.invalid", raum: "!transport:labor.invalid", frisch: { zustand.lies() },
            schreiben: { zustand.schreibe($0) }, gewaehlt: { false }, warten: { zustand.tick() })
        #expect(schritt == nil)
        #expect(zustand.poll == 60)
    }

    @Test("Die Frist beendet das Warten auch bei einer nicht abbrechbaren SDK-Anfrage")
    func syncDeadlineDoesNotWaitForUncancellableFuture() async throws {
        let zustand = Zustand()
        let spaet = SpaeteAntwort()
        let schritt = try await CockpitDirektRaum.festlegen(
            dienst: "@dienst:labor.invalid", raum: "!transport:labor.invalid", frisch: { await spaet.lies() },
            schreiben: { zustand.schreibe($0) }, gewaehlt: { false }, frist: .zero)
        #expect(schritt == nil)
        spaet.beenden()
        #expect(zustand.geschrieben == nil)
    }
}

/// Like the installed UniFFI future, this continuation ignores cancellation. The test releases it afterwards.
private final class SpaeteAntwort: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var fertig = false

    func lies() async -> String? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if fertig { continuation.resume(returning: "{}") } else { self.continuation = continuation }
            }
        }
    }

    func beenden() {
        lock.withLock {
            fertig = true
            continuation?.resume(returning: "{}")
            continuation = nil
        }
    }
}
