import Foundation
import Testing
@testable import MNAccess

/// The service log: one line per event, never a secret, bounded on disk, and it survives its folder being removed.
@Suite struct DienstProtokollTests {
    private func datei() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("dienstprotokoll-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("dienst.log")
    }

    private func zeilen(_ datei: URL) throws -> [String] {
        try String(contentsOf: datei, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @Test func eineZeileJeEreignisMitZeit() throws {
        let ziel = datei()
        defer { try? FileManager.default.removeItem(at: ziel.deletingLastPathComponent()) }
        let protokoll = DienstProtokoll(datei: ziel, jetzt: { Date(timeIntervalSince1970: 1_795_000_000) })
        protokoll.schreibe("start build=1905")
        protokoll.schreibe("sync zustand=laeuft")
        let geschrieben = try zeilen(ziel)
        #expect(geschrieben.count == 2)
        #expect(geschrieben[0].hasSuffix(" start build=1905"))
        #expect(geschrieben[0].hasPrefix("2026-11-"))
        #expect(geschrieben[1].hasSuffix(" sync zustand=laeuft"))
    }

    @Test func dateiNurFuerDenNutzerLesbar() throws {
        let ziel = datei()
        defer { try? FileManager.default.removeItem(at: ziel.deletingLastPathComponent()) }
        DienstProtokoll(datei: ziel).schreibe("start")
        let rechte = try #require(FileManager.default.attributesOfItem(atPath: ziel.path)[.posixPermissions] as? Int)
        #expect(rechte == 0o600)
    }

    @Test func geheimnisfoermigesWirdGekuerzt() {
        // Invented values in the shapes the service handles: access token, base64 key, room ID, recovery key.
        // Joined from parts: a literal in that shape would trip the repository's own secret scan.
        let marke = ["syt", "cGxpbmctY29ja3BpdA", "AbCdEfGhIjKlMnOpQrSt", "0aBcDe"].joined(separator: "_")
        let schluessel = "Nz5ngPASgIzn9eJRp5bZZVTl+/Pd6ZV4Qx1yT0uWv2s="
        let raum = "!sxpYb7amo8AbkF0IVYT3MDTlVe8Ipx328B2qbAkHGHI"
        let wiederherstellung = "EsTc 1234 abCD 5678 efGH 9012 ijKL 3456 mnOP 7890 qrST 12"
        let zeile = DienstProtokoll.bereinigt(
            "fehler token=\(marke) schluessel=\(schluessel) raum=\(raum) wiederherstellung=\(wiederherstellung) ende")
        for geheim in [marke, schluessel, String(raum.dropFirst()), wiederherstellung, "abCD 5678"] {
            #expect(!zeile.contains(geheim))
        }
        #expect(zeile.hasPrefix("fehler token=‹gekürzt›"))
        #expect(zeile.hasSuffix(" ende"))
    }

    @Test func gewoehnlicherTextBleibt() {
        let zeile = "sync zustand=fehler seit=42s grund=Der Server ist nicht erreichbar. versuch=3 naechster=300s"
        #expect(DienstProtokoll.bereinigt(zeile) == zeile)
    }

    @Test func zeilenumbruchUndLaengeBegrenzt() {
        let zeile = DienstProtokoll.bereinigt("fehler a\nb\rc\u{0}d " + String(repeating: "worte ", count: 200))
        #expect(!zeile.contains("\n") && !zeile.contains("\r") && !zeile.contains("\u{0}"))
        #expect(zeile.hasPrefix("fehler a b c d "))
        #expect(zeile.count == DienstProtokoll.zeilenlaenge + 1)
    }

    @Test func volleDateiWirdGedrehtUndBleibtBegrenzt() throws {
        let ziel = datei()
        defer { try? FileManager.default.removeItem(at: ziel.deletingLastPathComponent()) }
        let protokoll = DienstProtokoll(datei: ziel, hoechstgroesse: 2_048)
        for nummer in 0..<200 { protokoll.schreibe("herzschlag nummer=\(nummer)") }
        let alt = ziel.appendingPathExtension("1")
        let groesse = { (url: URL) in try #require(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) }
        #expect(try groesse(ziel) <= 2_048)
        #expect(try groesse(alt) <= 2_048)
        // The newest line is in the current file; nothing between the two files is lost at the turn.
        let aktuell = try zeilen(ziel), davor = try zeilen(alt)
        #expect(aktuell.last?.hasSuffix("nummer=199") == true)
        let erste = try #require(aktuell.first?.split(separator: "=").last.flatMap { Int($0) })
        #expect(davor.last?.hasSuffix("nummer=\(erste - 1)") == true)
    }

    /// Product 16.11.: a clean-up removed the service's folders under the running process.
    @Test func geloeschterOrdnerWirdNeuAngelegt() throws {
        let ziel = datei()
        defer { try? FileManager.default.removeItem(at: ziel.deletingLastPathComponent()) }
        let protokoll = DienstProtokoll(datei: ziel)
        protokoll.schreibe("start")
        try FileManager.default.removeItem(at: ziel.deletingLastPathComponent())
        protokoll.schreibe("sync zustand=laeuft")
        #expect(try zeilen(ziel).count == 1)
    }
}
