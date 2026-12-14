import CoreGraphics
import XCTest

/// The strength setting, the wild bursts between calm phases, the scroll pause and the new starting points
/// (focus, incoming message). Every check runs with its own clock, seed and defaults suite.
nonisolated final class GlitchStaerkeTests: XCTestCase {
    @MainActor func testStandardIstWildUndBleibtGespeichert() {
        let speicher = testSpeicher()
        let erste = GlitchStaerkeStand(speicher: speicher)
        XCTAssertEqual(erste.stufe, .wild)
        XCTAssertNil(speicher.string(forKey: GlitchStaerkeStand.schluessel), "Ein frischer Stand schreibt nichts")
        erste.setzen(.extrem)
        XCTAssertEqual(speicher.string(forKey: GlitchStaerkeStand.schluessel), "extrem")
        let zweite = GlitchStaerkeStand(speicher: speicher)
        XCTAssertEqual(zweite.stufe, .extrem)
        XCTAssertEqual(zweite.staerke, GlitchVorgaben.staerke * GlitchStaerkeStand.Stufe.extrem.faktor, accuracy: 0.0001)
    }

    @MainActor func testUnbekannterWertFaelltAufWildZurueck() {
        let speicher = testSpeicher()
        speicher.set("monstro", forKey: GlitchStaerkeStand.schluessel)
        XCTAssertEqual(GlitchStaerkeStand(speicher: speicher).stufe, .wild)
    }

    func testStufenSteigenDeutlich() {
        let ruhig = GlitchStaerkeStand.Stufe.ruhig.faktor
        let wild = GlitchStaerkeStand.Stufe.wild.faktor
        let extrem = GlitchStaerkeStand.Stufe.extrem.faktor
        XCTAssertGreaterThanOrEqual(wild, ruhig * 1.4, "Wild ist deutlich über dem alten Bild")
        XCTAssertGreaterThanOrEqual(extrem, wild * 1.4, "Extrem ist deutlich über Wild")
    }

    @MainActor func testRissSkaliertMitDerStufe() throws {
        func bild(_ stufe: GlitchStaerkeStand.Stufe) throws -> GlitchRissBild {
            let uhr = TestUhr()
            let stand = GlitchStaerkeStand(speicher: testSpeicher())
            stand.setzen(stufe)
            let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(4), staerke: stand)
            system.rissAbspielen(stark: true, variante: .scheiben)
            return try XCTUnwrap(system.riss)
        }
        let ruhig = try bild(.ruhig)
        let wild = try bild(.wild)
        let extrem = try bild(.extrem)
        XCTAssertGreaterThan(wild.staerke, ruhig.staerke)
        XCTAssertGreaterThan(extrem.staerke, wild.staerke)
        // The offset of one block follows the same rung.
        let ruhigWeite = abs(try XCTUnwrap(ruhig.weite(fuer: "x", anteil: 1)))
        let extremWeite = abs(try XCTUnwrap(extrem.weite(fuer: "x", anteil: 1)))
        XCTAssertGreaterThan(extremWeite, ruhigWeite * 1.8)
    }

    @MainActor func testAusbruchHatStoesseUndRuhe() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(7), selbstRiss: true)
        let empfaenger = TestEmpfaenger([])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        uhr.vorspulen(600)
        let zeiten = system.verlauf.filter { $0.ereignis == .selbst }.map(\.zeit)
        XCTAssertGreaterThan(zeiten.count, 50)
        let abstaende = zip(zeiten, zeiten.dropFirst()).map { $1 - $0 }
        for abstand in abstaende {
            XCTAssertGreaterThanOrEqual(abstand, GlitchVorgaben.selbstRissMinimum - 0.001)
            XCTAssertLessThanOrEqual(abstand, GlitchVorgaben.selbstRissMaximum + 0.001)
        }
        XCTAssertTrue(abstaende.contains { $0 <= GlitchVorgaben.ausbruchAbstand.upperBound }, "Ein Ausbruch")
        XCTAssertTrue(abstaende.contains { $0 >= 6.5 }, "Eine ruhige Phase")
    }

    @MainActor func testLangerZugBlockiertBisZurPhase() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(7), selbstRiss: true)
        let empfaenger = TestEmpfaenger([])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        // One long drag: the phase is reported once, then the finger stays down for 20 s.
        system.scrollt(true)
        uhr.vorspulen(20)
        XCTAssertTrue(system.verlauf.isEmpty, "Eine laufende Scrollphase blockiert länger als die kurze Ruhe")
        XCTAssertFalse(system.selbstRissGeplant, "Der Plan ruht, solange die Phase läuft")
        // A liveness change in the middle of the drag (host window changes) must not plan a rift.
        system.lebendigkeitGeaendert()
        XCTAssertFalse(system.selbstRissGeplant, "Auch die Lebendigkeit plant während des Zugs nichts")
        uhr.vorspulen(20)
        XCTAssertTrue(system.verlauf.isEmpty)
        system.scrollt(false)
        uhr.vorspulen(GlitchVorgaben.scrollRuhe + GlitchVorgaben.selbstRissMaximum + 0.1)
        XCTAssertFalse(system.verlauf.isEmpty, "Nach der Ruhe läuft der Plan weiter")
    }

    @MainActor func testAlleAusloeserRespektierenDenZug() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        system.scrollt(true)
        system.eingabeFokus(true, feld: "a")
        system.nachrichtEingegangen(fensterLebendig: true)
        uhr.vorspulen(10)
        XCTAssertTrue(system.verlauf.isEmpty)
        XCTAssertNil(system.riss)
        system.scrollt(false)
        uhr.vorspulen(GlitchVorgaben.scrollRuhe + 0.1)
        system.nachrichtEingegangen(fensterLebendig: true)
        XCTAssertEqual(system.verlauf.last?.ereignis, .eingang)
    }

    @MainActor func testStoerhostLegtImAufbauKeineEbenenAn() {
        let host = GlitchStoerHost(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        XCTAssertEqual(host.angelegteSchichten, 0, "Chat-Öffnen baut keine Störebenen auf")
        host.orte = [.flaeche]
        host.stoerung(GlitchStoerPlaner.stuecke(.scheiben, staerke: 1.5, samen: 3), schritt: 0)
        XCTAssertGreaterThan(host.angelegteSchichten, 0, "Erst der Riss legt die Ebenen an")
    }

    @MainActor func testFokusUndEingangLoesenEinenRissAus() {
        let uhr = TestUhr()
        // Chance always hits: this test is about the event, not about the die.
        let (system, _) = testSystem(uhr: uhr)
        system.eingabeFokus(true, feld: "a")
        XCTAssertEqual(system.verlauf.map(\.ereignis), [.fokus])
        XCTAssertNotNil(system.riss)
        system.eingabeFokus(true, feld: "a")
        XCTAssertEqual(system.verlauf.count, 1, "Derselbe Fokus ist kein neues Ereignis")
        uhr.vorspulen(1)
        system.nachrichtEingegangen(fensterLebendig: true)
        XCTAssertEqual(system.verlauf.last?.ereignis, .eingang)
        XCTAssertNotNil(system.riss)
    }

    @MainActor func testInaktivesFensterBekommtKeinenEingang() {
        let (system, _) = testSystem()
        system.nachrichtEingegangen(fensterLebendig: false)
        XCTAssertNil(system.riss)
        XCTAssertTrue(system.verlauf.isEmpty)
    }

    @MainActor func testRuhigeDarstellungSchaltetAuchDieNeuenEreignisseAb() {
        let (system, ruhig) = testSystem()
        ruhig.schalter = true
        system.eingabeFokus(true, feld: "a")
        system.nachrichtEingegangen(fensterLebendig: true)
        system.scrollt(false)
        XCTAssertTrue(system.verlauf.isEmpty)
        XCTAssertNil(system.riss)
    }
}
