import AVFoundation
import XCTest

/// Voice notes: bar normalization, time labels, the speed stages (including 0.5 and 0.75) and the real
/// output length of the playback graph. No account, no network, invented tones only.
nonisolated final class SprechnachrichtTests: XCTestCase {
    func testTempoStufenSindVollstaendigUndGeordnet() {
        XCTAssertEqual(Sprachtempo.stufen, [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5])
        XCTAssertEqual(Sprachtempo.stufen, Sprachtempo.stufen.sorted())
        XCTAssertTrue(Sprachtempo.stufen.contains(Sprachtempo.standard))
    }

    func testTempoTextNenntDieStufeDeutsch() {
        XCTAssertEqual(Sprachtempo.text(0.5), "0,5×")
        XCTAssertEqual(Sprachtempo.text(0.75), "0,75×")
        XCTAssertEqual(Sprachtempo.text(1), "1×")
        XCTAssertEqual(Sprachtempo.text(1.25), "1,25×")
        XCTAssertEqual(Sprachtempo.text(2.5), "2,5×")
        // Anything between stages snaps to the nearest offered one.
        XCTAssertEqual(Sprachtempo.gueltig(1.6), 1.5)
        XCTAssertEqual(Sprachtempo.gueltig(9), 2.5)
    }

    func testVoiceOverSchaltetDurchAlleStufenMitUmlauf() {
        var tempo = Sprachtempo.standard
        for _ in 0 ..< Sprachtempo.stufen.count { tempo = Sprachtempo.verschoben(tempo, um: 1) }
        XCTAssertEqual(tempo, Sprachtempo.standard)
        XCTAssertEqual(Sprachtempo.verschoben(0.5, um: -1), 2.5)
        XCTAssertEqual(Sprachtempo.verschoben(1, um: -1), 0.75)
    }

    func testGewaehltesTempoBleibtFuerDieNaechsteNachricht() {
        let alt = UserDefaults.standard.object(forKey: Sprachtempo.schluessel)
        defer {
            if let alt { UserDefaults.standard.set(alt, forKey: Sprachtempo.schluessel) }
            else { UserDefaults.standard.removeObject(forKey: Sprachtempo.schluessel) }
        }
        UserDefaults.standard.removeObject(forKey: Sprachtempo.schluessel)
        XCTAssertEqual(Sprachtempo.gespeichert(), 1)
        Sprachtempo.speichern(1.75)
        XCTAssertEqual(Sprachtempo.gespeichert(), 1.75)
        Sprachtempo.speichern(0.75)
        XCTAssertEqual(Sprachtempo.gespeichert(), 0.75)
        Sprachtempo.speichern(40)
        XCTAssertEqual(Sprachtempo.gespeichert(), 2.5)
    }

    func testBalkenHabenImmerDieGleicheLaenge() {
        XCTAssertEqual(Sprachbalken.reihe(aus: []).count, Sprachbalken.anzahl)
        XCTAssertEqual(Sprachbalken.reihe(aus: [1, 2, 3]).count, Sprachbalken.anzahl)
        XCTAssertEqual(Sprachbalken.reihe(aus: Array(repeating: 512, count: 1000)).count, Sprachbalken.anzahl)
        XCTAssertEqual(Sprachbalken.ersatz().count, Sprachbalken.anzahl)
    }

    func testBalkenSindNormalisiertUndNieUnsichtbar() {
        let reihe = Sprachbalken.reihe(aus: [0, 128, 512, 1024, 64, 900])
        XCTAssertEqual(reihe.count, Sprachbalken.anzahl)
        XCTAssertTrue(reihe.allSatisfy { $0 > 0 && $0 <= 1 })
        XCTAssertEqual(reihe.max() ?? 0, 1, accuracy: 0.0001)
        let gleich = Sprachbalken.reihe(aus: Array(repeating: 300, count: 40))
        XCTAssertTrue(gleich.allSatisfy { $0 > 0.9 })
    }

    @MainActor
    func testZuruecksetzenSetztAufEinmalUndMeldetEs() {
        let spieler = Sprachwiedergabe.shared
        let alt = spieler.tempo
        defer { spieler.tempoSetzen(alt) }
        spieler.tempoSetzen(2.5)
        XCTAssertEqual(spieler.tempotext, "2,5×")
        let vorher = spieler.rueckmeldung
        spieler.tempoZuruecksetzen()
        XCTAssertEqual(spieler.tempo, 1)
        XCTAssertEqual(spieler.tempotext, "1×")
        XCTAssertEqual(Sprachtempo.gespeichert(), 1)
        XCTAssertEqual(spieler.rueckmeldung, vorher + 1)
    }

    func testZiehAnteilWirdGeklemmt() {
        XCTAssertEqual(Sprachbalken.anteil(x: -10, breite: 200), 0)
        XCTAssertEqual(Sprachbalken.anteil(x: 50, breite: 200), 0.25)
        XCTAssertEqual(Sprachbalken.anteil(x: 100, breite: 200), 0.5)
        XCTAssertEqual(Sprachbalken.anteil(x: 999, breite: 200), 1)
        XCTAssertEqual(Sprachbalken.anteil(x: 50, breite: 0), 0)
    }

    /// Playback asks for no option, and the session finishes in two named steps with a plain fallback (review point 13).
    func testSprachwiedergabeFordertKeineUnzulaessigeSitzung() {
        XCTAssertEqual(Sprachsitzung.kategorie, .playback)
        XCTAssertEqual(Sprachsitzung.optionen, [])
        XCTAssertFalse(Sprachsitzung.optionen.contains(.allowBluetoothA2DP))
        XCTAssertEqual(Sprachsitzung.optionen(fuer: .playback, gewuenscht: [.allowBluetoothA2DP]), [])
        XCTAssertEqual(Sprachsitzung.optionen(fuer: .playAndRecord, gewuenscht: [.allowBluetoothA2DP]), [.allowBluetoothA2DP])
    }

    func testSitzungFaelltAufDieSchlichteKategorieZurueck() {
        var versuche: [(String?, Int)] = []
        let fehler = Sitzungsaufbau.ausfuehren(
            setze: { _, modus, optionen in
                versuche.append((modus, optionen.count))
                // The first attempt is refused (-50), the plain category is accepted.
                return modus == nil ? 0 : -50
            },
            aktiviere: { 0 })
        XCTAssertNil(fehler)
        XCTAssertEqual(versuche.count, 2)
        XCTAssertEqual(versuche.first?.0, Sprachsitzung.modus)
        XCTAssertEqual(versuche.last?.0, nil, "Rückfall ohne Modus")
        XCTAssertEqual(versuche.last?.1, 0, "Rückfall ohne Optionen")
    }

    func testSitzungNenntDenGescheitertenSchrittUndDenStatus() {
        let kategorie = Sitzungsaufbau.ausfuehren(setze: { _, _, _ in -50 }, aktiviere: { 0 })
        XCTAssertEqual(kategorie, Sitzungsaufbau.Fehler(schritt: .kategorie, status: -50))

        let aktivierung = Sitzungsaufbau.ausfuehren(setze: { _, _, _ in 0 }, aktiviere: { -50 })
        XCTAssertEqual(aktivierung, Sitzungsaufbau.Fehler(schritt: .aktivierung, status: -50))

        let meldung = AudioFehler(.audiositzung, code: -50, detail: Sitzungsaufbau.Schritt.aktivierung.rawValue)
        XCTAssertEqual(meldung.localizedDescription, "Audiositzung fehlgeschlagen: Aktivierung (Code -50)")
    }

    /// A failed activation also gets the plain-category fallback and one more attempt (review 2, point 4).
    func testAktivierungsfehlerFaehrtDenRueckfall() {
        var modi: [String?] = []
        var aktivierungen = 0
        let fehler = Sitzungsaufbau.ausfuehren(
            setze: { _, modus, _ in modi.append(modus); return 0 },
            aktiviere: { aktivierungen += 1; return aktivierungen == 1 ? -50 : 0 })
        XCTAssertNil(fehler)
        XCTAssertEqual(aktivierungen, 2)
        XCTAssertEqual(modi.count, 2)
        XCTAssertEqual(modi.first ?? nil, Sprachsitzung.modus)
        XCTAssertNil(modi.last ?? "x", "vor dem zweiten Aktivieren steht die schlichte Kategorie")
    }

    func testGelungeneSitzungMeldetNichts() {
        var aktiviert = false
        let fehler = Sitzungsaufbau.ausfuehren(setze: { _, _, _ in 0 }, aktiviere: { aktiviert = true; return 0 })
        XCTAssertNil(fehler)
        XCTAssertTrue(aktiviert)
    }

    func testZeitNenntGesamtlaufzeitUndPosition() {
        XCTAssertEqual(Sprachzeit.text(nil), "–:––")
        XCTAssertEqual(Sprachzeit.text(0), "0:00")
        XCTAssertEqual(Sprachzeit.text(42), "0:42")
        XCTAssertEqual(Sprachzeit.text(63.9), "1:03")
        XCTAssertEqual(Sprachzeit.text(3661), "1:01:01")
        XCTAssertEqual(Sprachzeit.text(-3), "0:00")
        XCTAssertEqual(Sprachzeit.gesprochen(65), "1 Minuten 5 Sekunden")
    }

    func testWellenformWirdAusDerDateiBerechnetUndLokalAbgelegt() async throws {
        let datei = try testdatei(sekunden: 2)
        defer { try? FileManager.default.removeItem(at: datei) }
        let roh = try await WellenformBerechnung.ausDatei(datei)
        XCTAssertEqual(roh.count, Sprachbalken.anzahl)
        XCTAssertEqual(roh.max(), 1024)
        let id = "test-\(UUID().uuidString)"
        WellenformAblage.sichern(id: id, werte: roh)
        XCTAssertEqual(WellenformAblage.laden(id: id), roh)
        if let ordner = WellenformAblage.ordner() {
            try? FileManager.default.removeItem(at: ordner.appendingPathComponent("\(WellenformAblage.schluessel(id: id)).json"))
        }
    }

    /// The audible claim: the chosen graph really plays a 3 s note in 3/0.5 … 3/2.5 seconds. It runs the
    /// same AVAudioUnitTimePitch stage as the apps, rendered offline so a headless Mac can prove it.
    func testWiedergabeHaeltJedenFaktorEin() throws {
        let datei = try testdatei(sekunden: 3)
        defer { try? FileManager.default.removeItem(at: datei) }
        for tempo in Sprachtempo.stufen {
            let ergebnis = try Sprachmessung.gemesseneDauer(datei: datei, tempo: tempo)
            let toleranz = max(0.3, ergebnis.erwartet * 0.08)
            XCTAssertEqual(ergebnis.gemessen, ergebnis.erwartet, accuracy: toleranz,
                           "Tempo \(tempo)× lieferte \(ergebnis.gemessen) s statt \(ergebnis.erwartet) s")
        }
    }

    /// The Ogg/Opus files bridges deliver become readable for the player, without leaving a stray file.
    func testOpusWirdFuerDenPlayerLesbar() async throws {
        let opus = try XCTUnwrap(Data(base64Encoded: AudioWiedergabeTests.opusBase64))
        let quelle = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-labor.ogg")
        try opus.write(to: quelle)
        defer { try? FileManager.default.removeItem(at: quelle) }
        let spielbar = try await AudioTranscode.spielbar(quelle)
        defer { if spielbar != quelle { try? FileManager.default.removeItem(at: spielbar) } }
        let datei = try AVAudioFile(forReading: spielbar)
        XCTAssertGreaterThan(datei.length, 0)
    }

    /// A load that finishes late must not overwrite the note the user chose in the meantime.
    @MainActor
    func testSpaeterLaderUeberschreibtDenNeuerenNicht() async throws {
        let dateiA = try testdatei(sekunden: 1)
        let dateiB = try testdatei(sekunden: 2)
        defer {
            try? FileManager.default.removeItem(at: dateiA)
            try? FileManager.default.removeItem(at: dateiB)
        }
        let spieler = Sprachwiedergabe()
        let langsam = Task {
            await spieler.umschalten(id: "A", dauer: 1, wellenform: nil) {
                try? await Task.sleep(for: .milliseconds(300))
                return dateiA
            }
        }
        try? await Task.sleep(for: .milliseconds(60))
        await spieler.umschalten(id: "B", dauer: 2, wellenform: nil) { dateiB }
        await langsam.value
        XCTAssertEqual(spieler.meldungID, "B")
        XCTAssertEqual(spieler.dauer ?? 0, 2, accuracy: 0.15)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dateiA.path), "die überholte Datei bleibt nicht liegen")
        spieler.beenden()
    }

    func testFortsetzAnteilNachDemEnde() {
        XCTAssertEqual(Sprachwiedergabe.fortsetzAnteil(position: 6, dauer: 6), 0)
        XCTAssertEqual(Sprachwiedergabe.fortsetzAnteil(position: 3, dauer: 6), 0.5)
        XCTAssertEqual(Sprachwiedergabe.fortsetzAnteil(position: 0, dauer: 6), 0)
        XCTAssertEqual(Sprachwiedergabe.fortsetzAnteil(position: 3, dauer: nil), 0)
    }

    /// Invented 220 Hz tone with a moving envelope, written as linear PCM so nothing is downloaded.
    private func testdatei(sekunden: Double) throws -> URL {
        let rate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mn-sprachtest-\(UUID().uuidString).caf")
        let datei = try AVAudioFile(forWriting: url, settings: format.settings)
        let rahmen = AVAudioFrameCount(sekunden * rate)
        let puffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: rahmen))
        puffer.frameLength = rahmen
        let kanaele = try XCTUnwrap(puffer.floatChannelData)
        for index in 0 ..< Int(rahmen) {
            let t = Double(index) / rate
            let huelle = 0.2 + 0.8 * abs(sin(2 * Double.pi * 0.75 * t))
            kanaele[0][index] = Float(0.3 * huelle * sin(2 * Double.pi * 220 * t))
        }
        try datei.write(from: puffer)
        return url
    }
}
