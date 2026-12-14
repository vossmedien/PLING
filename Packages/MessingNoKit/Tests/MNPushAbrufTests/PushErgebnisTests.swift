import Foundation
import Testing
@testable import MNPushAbruf

/// The extension's result words: a closed vocabulary in a ring buffer of the shared container. Temporary folders and
/// invented values only. The point of these tests is that nothing of a chat can land in the buffer.
@Suite struct PushErgebnisTests {
    private func ordner() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pushergebnis-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func ringpufferBehaeltNurDieLetzten50UndDieNeuesten() throws {
        let ziel = try ordner()
        for i in 0..<60 {
            PushErgebnisse.halteFest(PushErgebnis(wort: i < 55 ? .entschluesselt : .frist,
                                                  zeit: Date(timeIntervalSince1970: Double(1000 + i)), dienst: "signal"), in: ziel)
        }
        let gelesen = PushErgebnisse.lies(in: ziel)
        #expect(gelesen.count == 50)
        #expect(gelesen.filter { $0.wort == .frist }.count == 5)
    }

    @Test func zusammenfassungNenntNurHaeufigkeiten() {
        let liste = (0..<42).map { _ in PushErgebnis(wort: .entschluesselt, dienst: "signal") }
            + (0..<8).map { _ in PushErgebnis(wort: .frist, dienst: "whatsapp") }
        #expect(PushErgebnisse.zusammenfassung(liste) == "Letzte 50 Mitteilungen: 42 entschlüsselt, 8 Frist")
        #expect(PushErgebnisse.zusammenfassung([]) == nil)
        let zeilen = PushErgebnisse.diagnoseZeilen(liste)
        #expect(zeilen.first == "Letzte 50 Mitteilungen: 42 entschlüsselt, 8 Frist")
        #expect(zeilen.contains("Mitteilungen signal: 42 entschluesselt-mit-text"))
        #expect(zeilen.contains("Mitteilungen whatsapp: 8 frist"))
    }

    /// Whatever string a caller hands in as „service“, only the closed list reaches the buffer: a group name, a person's
    /// name or an id becomes „sonstige“.
    @Test func dienstIstEineKennungAusDerGeschlossenenListe() throws {
        #expect(PushErgebnis.dienstKennung("WhatsApp") == "whatsapp")
        #expect(PushErgebnis.dienstKennung("Matrix") == "matrix")
        #expect(PushErgebnis.dienstKennung(nil) == "unbekannt")
        #expect(PushErgebnis.dienstKennung("") == "unbekannt")
        #expect(PushErgebnis.dienstKennung("Familie Müller") == "sonstige")
        #expect(PushErgebnis.dienstKennung("@anna:lab.local") == "sonstige")
        #expect(PushErgebnis.dienstKennung("!raum:lab.local") == "sonstige")
    }

    /// The file holds exactly the three fields, and its text consists only of the vocabulary, a number and a service id.
    @Test func dateiEnthaeltNurWortZeitUndDienst() throws {
        let ziel = try ordner()
        let geheim = ["Mittag um acht?", "Anna Beispiel", "!raum7:lab.local", "$ereignis7", "@anna:lab.local"]
        // Everything a caller could still try to smuggle in through the only free-form input, the service.
        for wert in geheim {
            PushErgebnisse.halteFest(PushErgebnis(wort: .klartext, dienst: wert), in: ziel)
        }
        for wort in PushErgebnisWort.alle { PushErgebnisse.halteFest(PushErgebnis(wort: wort, dienst: "signal"), in: ziel) }
        let roh = try String(contentsOf: PushErgebnisse.datei(in: ziel), encoding: .utf8)
        for wert in geheim { #expect(!roh.contains(wert)) }
        let objekte = try #require(JSONSerialization.jsonObject(with: Data(roh.utf8)) as? [[String: Any]])
        #expect(objekte.allSatisfy { Set($0.keys) == ["w", "t", "d"] })
        let erlaubteWoerter = Set(PushErgebnisWort.alle.map(\.wort))
        let erlaubteDienste = PushErgebnis.dienste.union(["unbekannt", "sonstige"])
        #expect(objekte.allSatisfy { erlaubteWoerter.contains($0["w"] as? String ?? "") && erlaubteDienste.contains($0["d"] as? String ?? "") })
        #expect(objekte.allSatisfy { $0["t"] is NSNumber })
    }

    /// A file from elsewhere or damaged (an old build, another tool) shows nothing outside the vocabulary: unknown
    /// words are dropped, extra fields are never read, and a foreign service is „sonstige“.
    @Test func fremdeDateiZeigtNichtsAusserhalbDesWortschatzes() throws {
        let ziel = try ordner()
        let roh = #"""
        [{"w":"entschluesselt-mit-text","t":1000,"d":"signal","text":"Mittag um acht?","sender":"@anna:lab.local"},
         {"w":"Mittag um acht?","t":1001,"d":"signal"},
         {"w":"frist","t":1002,"d":"Familie Müller"},
         {"w":"frist"}]
        """#
        try Data(roh.utf8).write(to: PushErgebnisse.datei(in: ziel))
        // A damaged line makes the whole file unreadable rather than half-trusted.
        #expect(PushErgebnisse.lies(in: ziel).isEmpty)
        let heil = #"[{"w":"entschluesselt-mit-text","t":1000,"d":"signal","text":"Mittag um acht?"},{"w":"Mittag um acht?","t":1001,"d":"signal"},{"w":"frist","t":1002,"d":"Familie Müller"}]"#
        try Data(heil.utf8).write(to: PushErgebnisse.datei(in: ziel))
        let gelesen = PushErgebnisse.lies(in: ziel)
        #expect(gelesen.map(\.wort) == [.entschluesselt, .frist])
        #expect(gelesen.map(\.dienst) == ["signal", "sonstige"])
        #expect(PushErgebnisse.zusammenfassung(gelesen)?.contains("Mittag") == false)
    }

    @Test func grundWirdAufEineKategorieAbgebildet() {
        typealias Grund = PushErgebnisWort.Grund
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: nil) == .frist)
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: Grund.speicher) == .fehler(.speicher))
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: Grund.ohneSpeicher) == .fehler(.speicher))
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: Grund.keinEreignis) == .fehler(.schluessel))
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: "\(Grund.sdkPraefix) Fehler: irgendwas") == .fehler(.sdk))
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: "etwas ganz anderes") == .fehler(.sonstig))
    }

    @Test func wortschatzIstEindeutigUndLaesstSichLesen() {
        let woerter = PushErgebnisWort.alle.map(\.wort)
        #expect(Set(woerter).count == woerter.count)
        for wort in PushErgebnisWort.alle { #expect(PushErgebnisWort(wort: wort.wort) == wort) }
        #expect(PushErgebnisWort(wort: "Neue Nachricht") == nil)
        #expect(PushErgebnisWort.alle.contains(.fehler(.sdk)))
    }

    @Test func schreibenOhneContainerStoertNicht() {
        PushErgebnisse.halteFest(PushErgebnis(wort: .frist, dienst: nil), in: nil)
        #expect(PushErgebnisse.lies(in: nil).isEmpty)
    }

    /// The real fetch reports its reason through the same constants the mapping reads: a store of another session ends
    /// as „fehler-speicher“ (invented folder, no SDK call is reached).
    @Test func echterAbrufMeldetEinenGrundDerAufDieKategorieFuehrt() async throws {
        let leer = try ordner()
        let zugang = VerschluesselterAbruf.Zugang(homeserver: "https://lab.invalid", accessToken: "erfunden",
                                                 userID: "@ich:lab", deviceID: "GERAET")
        let gemeldet = Meldung()
        let inhalt = await VerschluesselterAbruf.einzeln(zugang, ablage: leer, cache: leer, roomID: "!r:lab", eventID: "$e",
                                                        melde: { gemeldet.setze($0) })
        #expect(inhalt == nil)
        #expect(PushErgebnisWort.ohneEntschluesselung(grund: gemeldet.wert) == .fehler(.speicher))
    }

    private final class Meldung: @unchecked Sendable {
        private let lock = NSLock()
        private var text: String?
        func setze(_ neu: String) { lock.withLock { text = neu } }
        var wert: String? { lock.withLock { text } }
    }

    /// Review 3: no log of exact arrival times. Only the hour is kept, in memory and in the file.
    @Test func zeitIstAufDieStundeGerundet() throws {
        let ziel = try ordner()
        let genau = Date(timeIntervalSince1970: 1_790_000_000 + 1234) // not on an hour
        PushErgebnisse.halteFest(PushErgebnis(wort: .frist, zeit: genau, dienst: "signal"), in: ziel)
        let t = try #require(PushErgebnisse.lies(in: ziel).first?.zeit.timeIntervalSince1970)
        #expect(t.truncatingRemainder(dividingBy: 3600) == 0)
        #expect(genau.timeIntervalSince1970 - t < 3600 && t <= genau.timeIntervalSince1970)
    }

    /// Review 3: sign-out removes the buffer, so the next account starts with nothing.
    @Test func abmeldenLoeschtDenPuffer() throws {
        let ziel = try ordner()
        PushErgebnisse.halteFest(PushErgebnis(wort: .frist, dienst: "signal"), in: ziel)
        #expect(!PushErgebnisse.lies(in: ziel).isEmpty)
        PushErgebnisse.leeren(in: ziel)
        #expect(PushErgebnisse.lies(in: ziel).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: ziel.path).isEmpty)
        PushErgebnisse.leeren(in: nil)
    }
}
