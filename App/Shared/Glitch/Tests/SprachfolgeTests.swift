import AVFoundation
import MNMatrix
import XCTest

/// The follow rule and the player that carries it: only the immediately following voice note of the same
/// sender continues a run. No account, no network, invented tones only.
nonisolated final class SprachfolgeTests: XCTestCase {
    // MARK: - Die reine Regel

    func testDreiSprachnachrichtenDesselbenAbsendersLaufenNacheinander() {
        let zeilen = [
            Sprachfolgezeile(id: "1", absender: "anna", istSprachnachricht: true),
            Sprachfolgezeile(id: "2", absender: "anna", istSprachnachricht: true),
            Sprachfolgezeile(id: "3", absender: "anna", istSprachnachricht: true),
        ]
        XCTAssertEqual(Sprachfolge.naechste(nach: "1", in: zeilen), "2")
        XCTAssertEqual(Sprachfolge.naechste(nach: "2", in: zeilen), "3")
        XCTAssertNil(Sprachfolge.naechste(nach: "3", in: zeilen), "am Ende der Liste endet die Folge")
    }

    func testEineAndereNachrichtDazwischenBeendetDieFolge() {
        let zeilen = [
            Sprachfolgezeile(id: "1", absender: "anna", istSprachnachricht: true),
            Sprachfolgezeile(id: "text", absender: "anna", istSprachnachricht: false),
            Sprachfolgezeile(id: "3", absender: "anna", istSprachnachricht: true),
        ]
        XCTAssertNil(Sprachfolge.naechste(nach: "1", in: zeilen))
    }

    func testEinAndererAbsenderBeendetDieFolge() {
        let zeilen = [
            Sprachfolgezeile(id: "1", absender: "anna", istSprachnachricht: true),
            Sprachfolgezeile(id: "2", absender: "bernd", istSprachnachricht: true),
        ]
        XCTAssertNil(Sprachfolge.naechste(nach: "1", in: zeilen))
    }

    func testEigeneSprachnachrichtenZaehlenAlsDerselbeAbsender() {
        let zeilen = [
            Sprachfolgezeile(id: "1", absender: "@ich:matrix", istSprachnachricht: true),
            Sprachfolgezeile(id: "2", absender: "@ich:matrix", istSprachnachricht: true),
        ]
        XCTAssertEqual(Sprachfolge.naechste(nach: "1", in: zeilen), "2")
    }

    func testUnbekannteOderFehlendeNachrichtHatKeineFolge() {
        let zeilen = [Sprachfolgezeile(id: "1", absender: "anna", istSprachnachricht: true)]
        XCTAssertNil(Sprachfolge.naechste(nach: "gibt-es-nicht", in: zeilen))
        XCTAssertNil(Sprachfolge.naechste(nach: "1", in: []))
    }

    func testZeilenAusDemVerlaufLassenTagesTrennerUndMarkeWeg() {
        let rows: [TimelineRow] = [
            .day(Date(timeIntervalSince1970: 1_700_000_000)),
            .message(nachricht(id: "1", absender: "anna", art: .audio("a.m4a"))),
            .message(nachricht(id: "text", absender: "anna", art: .text)),
            .readMarker,
            .message(nachricht(id: "2", absender: "anna", art: .audio("b.m4a"))),
        ]
        XCTAssertEqual(Sprachfolge.zeilen(aus: rows), [
            Sprachfolgezeile(id: "1", absender: "anna", istSprachnachricht: true),
            Sprachfolgezeile(id: "text", absender: "anna", istSprachnachricht: false),
            Sprachfolgezeile(id: "2", absender: "anna", istSprachnachricht: true),
        ])
        XCTAssertNil(Sprachfolge.naechste(nach: "1", in: Sprachfolge.zeilen(aus: rows)),
                     "die Textnachricht dazwischen beendet die Folge")
    }

    @MainActor
    func testEintragTraegtDateiDauerUndWellenformDerNaechstenNachricht() async {
        let rows: [TimelineRow] = [
            .message(nachricht(id: "1", absender: "anna", art: .audio("a.m4a"))),
            .message(nachricht(id: "2", absender: "anna", art: .audio("b.m4a"),
                               dauer: 7, wellenform: [10, 20])),
        ]
        var angefragt: [String] = []
        let eintrag = Sprachfolge.eintrag(nach: "1", in: rows) { nachricht, name in
            angefragt.append("\(nachricht.id):\(name)")
            return URL(fileURLWithPath: "/tmp/\(name)")
        }
        XCTAssertEqual(eintrag?.id, "2")
        XCTAssertEqual(eintrag?.dauer, 7)
        XCTAssertEqual(eintrag?.wellenform, [10, 20])
        let url = await eintrag?.datei()
        XCTAssertEqual(url?.lastPathComponent, "b.m4a")
        XCTAssertEqual(angefragt, ["2:b.m4a"])
    }

    @MainActor
    func testEintragFehltWennDieFolgeEndet() {
        let rows: [TimelineRow] = [
            .message(nachricht(id: "1", absender: "anna", art: .audio("a.m4a"))),
            .message(nachricht(id: "text", absender: "anna", art: .text)),
        ]
        XCTAssertNil(Sprachfolge.eintrag(nach: "1", in: rows) { _, _ in URL(fileURLWithPath: "/tmp/x") })
    }

    // MARK: - Der Spieler führt die Folge aus

    @MainActor
    func testEndeDerEinenNachrichtStartetDieNaechsteVonSelbst() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiB = try testdatei(sekunden: 0.4)
        defer {
            try? FileManager.default.removeItem(at: dateiA)
            try? FileManager.default.removeItem(at: dateiB)
        }
        let spieler = Sprachwiedergabe()
        let naechste = Sprachfolgeeintrag(id: "B", dauer: 4, wellenform: nil) { dateiB }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { id in id == "A" ? naechste : nil }, datei: { dateiA })
        XCTAssertEqual(spieler.meldungID, "A")

        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()

        XCTAssertEqual(spieler.meldungID, "B", "die nächste Nachricht derselben Folge läuft automatisch")
        XCTAssertEqual(spieler.zustand, .spielt)
        spieler.beenden()
    }

    @MainActor
    func testFolgeEndetWennDerAufloeserKeineNaechsteNachrichtNennt() async throws {
        let datei = try testdatei(sekunden: 0.4)
        defer { try? FileManager.default.removeItem(at: datei) }
        let spieler = Sprachwiedergabe()
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in nil }, datei: { datei })
        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()

        XCTAssertEqual(spieler.meldungID, "A")
        XCTAssertEqual(spieler.zustand, .fertig)
        spieler.beenden()
    }

    @MainActor
    func testPauseBeendetDieFolge() async throws {
        let datei = try testdatei(sekunden: 0.4)
        defer { try? FileManager.default.removeItem(at: datei) }
        let spieler = Sprachwiedergabe()
        let naechste = Sprachfolgeeintrag(id: "B", dauer: 4, wellenform: nil) { datei }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in naechste }, datei: { datei })
        spieler.pausieren()
        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()

        XCTAssertEqual(spieler.meldungID, "A", "nach einer Pause startet nichts von selbst")
        XCTAssertEqual(spieler.zustand, .fertig)
        spieler.beenden()
    }

    @MainActor
    func testChatwechselBeendetDieFolge() async throws {
        let datei = try testdatei(sekunden: 0.4)
        defer { try? FileManager.default.removeItem(at: datei) }
        let spieler = Sprachwiedergabe()
        let naechste = Sprachfolgeeintrag(id: "B", dauer: 4, wellenform: nil) { datei }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in naechste }, datei: { datei })
        spieler.beenden()
        await spieler.folgeAbwarten()

        XCTAssertNil(spieler.meldungID)
        XCTAssertEqual(spieler.zustand, .leer)
    }

    @MainActor
    func testEineAndereWiedergabeErsetztDieAlteFolge() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiB = try testdatei(sekunden: 0.4)
        defer {
            try? FileManager.default.removeItem(at: dateiA)
            try? FileManager.default.removeItem(at: dateiB)
        }
        let spieler = Sprachwiedergabe()
        let naechste = Sprachfolgeeintrag(id: "C", dauer: 4, wellenform: nil) { dateiA }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in naechste }, datei: { dateiA })
        await spieler.umschalten(id: "B", dauer: 4, wellenform: nil, datei: { dateiB })
        XCTAssertEqual(spieler.meldungID, "B")
        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()

        XCTAssertEqual(spieler.meldungID, "B", "die neue Wiedergabe hat keine Folge")
        XCTAssertEqual(spieler.zustand, .fertig)
        spieler.beenden()
    }

    // MARK: - Audio-Sitzung

    /// Without a successor the session must be handed back, otherwise music and podcasts stay silent.
    @MainActor
    func testSitzungWirdOhneFolgeAmEndeFreigegeben() async throws {
        let datei = try testdatei(sekunden: 0.4)
        defer { try? FileManager.default.removeItem(at: datei) }
        let zaehler = FreigabeZaehler()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil, datei: { datei })
        spieler.wiedergabeBeendet()

        XCTAssertEqual(zaehler.wert, 1, "eine einzelne Note gibt die Sitzung an ihrem Ende frei")
        spieler.beenden()
    }

    /// Between two notes of a run the session stays; only after the last note it is released.
    @MainActor
    func testSitzungBleibtWaehrendDerFolgeUndWirdAmEndeFreigegeben() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiB = try testdatei(sekunden: 0.4)
        defer {
            try? FileManager.default.removeItem(at: dateiA)
            try? FileManager.default.removeItem(at: dateiB)
        }
        let zaehler = FreigabeZaehler()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        let naechste = Sprachfolgeeintrag(id: "B", dauer: 4, wellenform: nil) { dateiB }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { id in id == "A" ? naechste : nil }, datei: { dateiA })

        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()
        XCTAssertEqual(spieler.meldungID, "B")
        XCTAssertEqual(zaehler.wert, 0, "zwischen zwei Noten bleibt die Sitzung für die Folge aktiv")

        spieler.wiedergabeBeendet()
        await spieler.folgeAbwarten()
        XCTAssertEqual(zaehler.wert, 1, "nach der letzten Note der Folge wird die Sitzung frei")
        spieler.beenden()
    }

    /// A note that cannot be loaded leaves nothing playing: the session is released too.
    @MainActor
    func testLadefehlerGibtDieSitzungFrei() async throws {
        let zaehler = FreigabeZaehler()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        await spieler.umschalten(id: "X", dauer: 4, wellenform: nil, datei: { nil })

        XCTAssertEqual(spieler.zustand, .fehler)
        XCTAssertEqual(zaehler.wert, 1)
        spieler.beenden()
    }

    // MARK: - Abbruch während der Auflösung

    /// A note started while the resolver is still suspended takes over; the stale run must not start its note.
    @MainActor
    func testNeueNoteWaehrendDerAufloesungStartetDieAlteFolgeNicht() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiB = try testdatei(sekunden: 0.4)
        let dateiC = try testdatei(sekunden: 0.4)
        defer {
            for datei in [dateiA, dateiB, dateiC] { try? FileManager.default.removeItem(at: datei) }
        }
        let zaehler = FreigabeZaehler()
        let tor = AufloesungsTor()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        let c = Sprachfolgeeintrag(id: "C", dauer: 4, wellenform: nil) { dateiC }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in await tor.warten(); return c }, datei: { dateiA })
        spieler.wiedergabeBeendet()
        let lauf = spieler.folgeLauf
        await tor.eintrittAbwarten()

        await spieler.umschalten(id: "B", dauer: 4, wellenform: nil, datei: { dateiB })
        tor.oeffnen()
        await lauf?.value

        XCTAssertEqual(spieler.meldungID, "B", "die überholte Folge startet ihre Note nicht mehr")
        XCTAssertEqual(zaehler.wert, 0, "die neue Note besitzt die Sitzung")
        spieler.beenden()
    }

    /// A chat switch during the resolution releases the session exactly once; the stale run must not repeat it.
    @MainActor
    func testChatwechselWaehrendDerAufloesungGibtDieSitzungEinmalFrei() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiC = try testdatei(sekunden: 0.4)
        defer {
            for datei in [dateiA, dateiC] { try? FileManager.default.removeItem(at: datei) }
        }
        let zaehler = FreigabeZaehler()
        let tor = AufloesungsTor()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        let c = Sprachfolgeeintrag(id: "C", dauer: 4, wellenform: nil) { dateiC }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in await tor.warten(); return c }, datei: { dateiA })
        spieler.wiedergabeBeendet()
        let lauf = spieler.folgeLauf
        await tor.eintrittAbwarten()

        spieler.beenden()
        tor.oeffnen()
        await lauf?.value

        XCTAssertNil(spieler.meldungID)
        XCTAssertEqual(spieler.zustand, .leer)
        XCTAssertEqual(zaehler.wert, 1, "beenden gibt einmal frei; die überholte Folge nicht noch einmal")
    }

    /// Resolving to nil after another note took over must not release the session that note now owns.
    @MainActor
    func testAufloesungOhneNachfolgerNachNeuerNoteGibtNichtFrei() async throws {
        let dateiA = try testdatei(sekunden: 0.4)
        let dateiB = try testdatei(sekunden: 0.4)
        defer {
            for datei in [dateiA, dateiB] { try? FileManager.default.removeItem(at: datei) }
        }
        let zaehler = FreigabeZaehler()
        let tor = AufloesungsTor()
        let spieler = Sprachwiedergabe()
        spieler.sitzungFreigeben = { zaehler.wert += 1 }
        await spieler.umschalten(id: "A", dauer: 4, wellenform: nil,
                                 folge: { _ in await tor.warten(); return nil }, datei: { dateiA })
        spieler.wiedergabeBeendet()
        let lauf = spieler.folgeLauf
        await tor.eintrittAbwarten()

        await spieler.umschalten(id: "B", dauer: 4, wellenform: nil, datei: { dateiB })
        tor.oeffnen()
        await lauf?.value

        XCTAssertEqual(spieler.meldungID, "B")
        XCTAssertEqual(zaehler.wert, 0, "die neue Note besitzt die Sitzung, die alte Folge gibt sie nicht frei")
        spieler.beenden()
    }

    // MARK: - Hilfen

    /// Counts session releases; the hook itself is not part of the app's behaviour.
    @MainActor
    private final class FreigabeZaehler {
        var wert = 0
    }

    /// Holds a resolver suspended until the test opens it; the entry signal makes the abort deterministic.
    @MainActor
    private final class AufloesungsTor {
        private var eintritt: CheckedContinuation<Void, Never>?
        private var fortsetzen: CheckedContinuation<Void, Never>?
        private var eingetreten = false

        func warten() async {
            eingetreten = true
            eintritt?.resume()
            eintritt = nil
            await withCheckedContinuation { fortsetzen = $0 }
        }

        func eintrittAbwarten() async {
            guard !eingetreten else { return }
            await withCheckedContinuation { eintritt = $0 }
        }

        func oeffnen() {
            fortsetzen?.resume()
            fortsetzen = nil
        }
    }

    private func nachricht(id: String, absender: String, art: MessageKind,
                           dauer: TimeInterval? = nil, wellenform: [UInt16]? = nil) -> ChatMessage {
        ChatMessage(id: id, eventID: id, senderID: absender, senderName: absender,
                    body: "", kind: art, timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                    isOwn: false, voiceNote: dauer == nil && wellenform == nil
                        ? nil : VoiceNote(duration: dauer, waveform: wellenform))
    }

    /// Invented 220 Hz tone, written as linear PCM so nothing is downloaded. The whole suite runs many audio
    /// tests at once; CoreAudio can refuse a file creation under that load, so a fresh name gets one retry.
    /// Assertions stay untouched — only the fixture creation is repeated.
    private func testdatei(sekunden: Double) throws -> URL {
        let rate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let rahmen = AVAudioFrameCount(sekunden * rate)
        let puffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: rahmen))
        puffer.frameLength = rahmen
        let kanaele = try XCTUnwrap(puffer.floatChannelData)
        for index in 0 ..< Int(rahmen) {
            let t = Double(index) / rate
            kanaele[0][index] = Float(0.2 * sin(2 * Double.pi * 220 * t))
        }
        var letzter: Error?
        for _ in 0 ..< 3 {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("mn-sprachfolge-\(UUID().uuidString).caf")
            do {
                let datei = try AVAudioFile(forWriting: url, settings: format.settings)
                try datei.write(from: puffer)
                return url
            } catch {
                letzter = error
                try? FileManager.default.removeItem(at: url)
            }
        }
        throw letzter ?? AudioFehler(.dekodierung)
    }
}
