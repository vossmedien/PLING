import XCTest
import Observation

/// Photosensitivity rules: no effect sequence above 3 Hz, the 900 ms lock across all events, no full-surface flash.
nonisolated final class GlitchEffektTests: XCTestCase {
    /// Largest number of state changes of one track in any window of one second.
    @MainActor private func hoechsteRate(_ spur: GlitchSpur) -> Int {
        var wechsel: [Double] = []
        var t = 0.0
        while t < spur.periode * 8 {
            guard let sprung = spur.naechsterSprung(nach: t) else { break }
            wechsel.append(sprung)
            t = sprung
        }
        return wechsel.map { start in wechsel.filter { $0 >= start && $0 < start + 1 }.count }.max() ?? 0
    }

    @MainActor func testKeineSpurUeberschreitetDreiHertz() {
        for spur in GlitchVorgaben.alleSpuren {
            XCTAssertLessThanOrEqual(hoechsteRate(spur), 3, spur.name)
        }
    }

    @MainActor func testSpurenHaltenDieVorgabenEin() {
        XCTAssertEqual(GlitchVorgaben.drift1.periode, 3.2)
        XCTAssertEqual(GlitchVorgaben.drift2.periode, 4.4)
        XCTAssertLessThanOrEqual(GlitchVorgaben.drift1.spruengeProSekunde, 1.25)
        XCTAssertLessThanOrEqual(GlitchVorgaben.drift2.spruengeProSekunde, 1.25)
        XCTAssertEqual(1 / GlitchVorgaben.blenden.periode, 0.36, accuracy: 0.005)
        XCTAssertEqual(GlitchVorgaben.streifen.periode, 3.6)
        XCTAssertEqual(GlitchVorgaben.streifenLang.periode, 5.2)
        XCTAssertLessThanOrEqual(GlitchVorgaben.streifen.spruengeProSekunde, 0.84)
        XCTAssertLessThanOrEqual(GlitchVorgaben.streifenLang.spruengeProSekunde, 0.84)
        XCTAssertEqual(GlitchVorgaben.cursor.periode, 2)
        XCTAssertEqual(GlitchVorgaben.rauschen.periode, 1.6)
        XCTAssertEqual(GlitchVorgaben.lichtbandPeriode, 11)
        XCTAssertEqual(GlitchVorgaben.lichtbandAlpha, 0.035)
    }

    @MainActor func testEreignisfolgeBleibtUnterDreiHertz() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        // Worst case: every event type hammered every 10 ms for 60 seconds, chance always hits.
        for runde in 0 ..< 6000 {
            let ereignis = GlitchSystem.Ereignis.allCases[runde % GlitchSystem.Ereignis.allCases.count]
            system.ausloesen(ereignis)
            uhr.vorspulen(0.01)
        }
        let zeiten = system.verlauf.map(\.zeit)
        XCTAssertGreaterThan(zeiten.count, 50)
        let hoechste = zeiten.map { start in zeiten.filter { $0 >= start && $0 < start + 1 }.count }.max() ?? 0
        XCTAssertLessThanOrEqual(hoechste, 3)
    }

    @MainActor func testSperreGiltUeberAlleEreignisse() {
        let alle = GlitchSystem.Ereignis.allCases
        for erstes in alle {
            for zweites in alle {
                let uhr = TestUhr()
                let (system, _) = testSystem(uhr: uhr)
                XCTAssertTrue(system.ausloesen(erstes))
                uhr.vorspulen(0.899)
                XCTAssertFalse(system.ausloesen(zweites), "\(erstes) sperrt \(zweites)")
                uhr.vorspulen(0.002)
                XCTAssertTrue(system.ausloesen(zweites), "\(zweites) nach Ablauf der Sperre")
            }
        }
    }

    @MainActor func testAbgelehnterZufallSetztKeineSperre() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: TestZufall([0.99, 0]))
        XCTAssertFalse(system.ausloesen(.druck))
        XCTAssertTrue(system.ausloesen(.druck))
    }

    @MainActor func testGewichteEntsprechenDerVorlage() {
        let treffer: (GlitchSystem.Ereignis) -> Int = { ereignis in
            var anzahl = 0
            let uhr = TestUhr()
            let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(42))
            for _ in 0 ..< 20_000 {
                if system.ausloesen(ereignis) { anzahl += 1 }
                uhr.vorspulen(1)
            }
            return anzahl
        }
        XCTAssertEqual(Double(treffer(.chatwechsel)) / 20_000, 0.7, accuracy: 0.02)
        XCTAssertEqual(Double(treffer(.druck)) / 20_000, 0.3, accuracy: 0.02)
        XCTAssertEqual(Double(treffer(.senden)) / 20_000, 0.8, accuracy: 0.02)
        XCTAssertEqual(Double(treffer(.hover)) / 20_000, 0.06, accuracy: 0.01)
    }

    @MainActor func testAnkunftBeiJederNachrichtAusserhalbDerSperre() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: TestZufall([0.9]))
        for _ in 0 ..< 10 {
            XCTAssertTrue(system.gesendet().ankunft)
            uhr.vorspulen(1)
        }
    }

    @MainActor func testAblaeufeHabenDieVorgegebenenDauern() {
        XCTAssertEqual(GlitchVorgaben.jitter.dauer, 0.14)
        XCTAssertEqual(GlitchVorgaben.rissBlock.dauer, 0.22)
        XCTAssertEqual(GlitchVorgaben.rissTitel.dauer, 0.2)
        XCTAssertEqual(GlitchVorgaben.rissBalken.dauer, 0.2)
        XCTAssertEqual(GlitchVorgaben.ankunft.dauer, 0.28)
    }

    private final class Merker: @unchecked Sendable { var wert = false }

    @MainActor func testRissSchritteErreichenNurDieBetroffenenLeser() throws {
        let uhr = TestUhr()
        // Changing numbers: a second rift with the same pattern would rightly notify nobody.
        let (system, _) = testSystem(uhr: uhr, zufall: TestZufall([0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.15]))
        // The director's pick is not the subject here: this test needs a rift with blocks and its two steps.
        system.rissAbspielen(stark: true, variante: .riss)
        let riss = try XCTUnwrap(system.riss)
        let ids = (0 ..< 64).map { "blase.\($0)" }
        let getroffen = try XCTUnwrap(ids.first { riss.trifft($0, anteil: 0.25) })
        let verschont = try XCTUnwrap(ids.first { !riss.trifft($0, anteil: 0.25) })

        func beobachten(_ lesen: @escaping () -> Void) -> () -> Bool {
            let geaendert = Merker()
            withObservationTracking(lesen) { geaendert.wert = true }
            return { geaendert.wert }
        }
        let blockGetroffen = beobachten { _ = system.rissVersatz(fuer: getroffen, anteil: 0.25, still: false) }
        let blockVerschont = beobachten { _ = system.rissVersatz(fuer: verschont, anteil: 0.25, still: false) }
        let titel = beobachten { _ = system.rissTitelVersatz(still: false) }
        let still = beobachten { _ = system.rissVersatz(fuer: getroffen, anteil: 0.25, still: true) }

        uhr.vorspulen(0.115)
        XCTAssertTrue(titel(), "Der Titel folgt seinem Schritt")
        XCTAssertTrue(blockGetroffen(), "Ein getroffener Block folgt dem Rissbild")
        XCTAssertEqual(system.rissVersatz(fuer: getroffen, anteil: 0.25, still: false),
                       try XCTUnwrap(riss.weite(fuer: getroffen, anteil: 0.25)) * -0.5)
        uhr.vorspulen(0.12)
        XCTAssertNil(system.riss)
        XCTAssertEqual(system.rissVersatz(fuer: getroffen, anteil: 0.25, still: false), 0, "Nach dem Riss steht jeder Block")
        XCTAssertFalse(blockVerschont(), "Ein verschonter Block rechnet weder die Schritte noch das Ende mit")
        uhr.vorspulen(GlitchVorgaben.sperre)
        system.rissAbspielen(stark: false, variante: .kopfriss)
        XCTAssertNotNil(system.riss)
        XCTAssertEqual(system.rissVerlauf.last?.variante, .kopfriss)
        XCTAssertFalse(blockVerschont(), "Ein Riss ohne Blöcke bewertet keine Blase neu")
        system.rissAbspielen(stark: false, variante: .kanal)
        XCTAssertTrue(blockVerschont(), "Erst der nächste Riss mit Blöcken fragt ihn wieder")
        XCTAssertFalse(still(), "Eine stille Ansicht bleibt ganz draußen")
    }

    @MainActor func testEinRissLaeuftGenauSoLangWieVorgegeben() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        system.chatGewechselt()
        XCTAssertNotNil(system.rissBalkenVersatz)
        uhr.vorspulen(0.21)
        XCTAssertNil(system.rissBalkenVersatz)
        XCTAssertNotNil(system.riss)
        uhr.vorspulen(0.02)
        XCTAssertNil(system.riss)
        XCTAssertEqual(system.laufendeEffekte, 0)
    }

    @MainActor func testTitelVersatzPasstZurSchriftgroesse() {
        XCTAssertEqual(GlitchVorgaben.titelStaerke(hoehe: 38), GlitchVorgaben.staerke)
        XCTAssertEqual(GlitchVorgaben.titelStaerke(hoehe: 31), GlitchVorgaben.staerke)
        // A 17 pt title is about 20 pt high and keeps well under half of the strength.
        XCTAssertLessThan(4 * GlitchVorgaben.titelStaerke(hoehe: 20), 2)
        XCTAssertEqual(GlitchVorgaben.titelStaerke(hoehe: 0), 0)
    }

    @MainActor func testKeineVollflaechenBlitze() {
        for grenze in GlitchVorgaben.grenzen {
            let sichtbar = grenze.alpha >= GlitchVorgaben.blitzAlphaGrenze
            XCTAssertTrue(!sichtbar || grenze.flaechenAnteil < GlitchVorgaben.flaechenGrenze, grenze.name)
        }
        // The declared limits must hold for the real geometry of a 1280 × 800 window.
        let fenster = 1280.0 * 800
        XCTAssertLessThanOrEqual(2 * Double(GlitchVorgaben.rissBalkenHoehe) * 1280 / fenster, 0.04)
        XCTAssertLessThanOrEqual(Double(GlitchVorgaben.lichtbandHoehe) / 800, 0.2)
        for masse in [GlitchMasse.leiste, .kopf] {
            let beweglich = masse.gruppen()[1...].joined().reduce(0) { $0 + Double($1.rahmen.width * $1.rahmen.height) }
            XCTAssertLessThanOrEqual(beweglich / fenster, 0.06, "\(masse)")
        }
        let blendend = GlitchMasse.leiste.gruppen()[3].reduce(0) { $0 + Double($1.rahmen.width * $1.rahmen.height) }
        XCTAssertLessThanOrEqual(blendend / fenster, 0.02)
    }

    @MainActor func testKachelmassenEntsprechenDemSamen() {
        // Same seed, same tiles on every run; each mass stays inside its frame horizontally.
        for masse in GlitchMasse.allCases {
            XCTAssertEqual(masse.gruppen(), masse.gruppen())
            XCTAssertFalse(masse.gruppen().joined().isEmpty)
            XCTAssertEqual(masse.gruppen().count, masse.spuren().count)
            let groesse = masse.groesse
            // The fringe is clipped by its frame, as in the design.
            for kachel in masse.gruppen().joined() where masse != .kante {
                XCTAssertGreaterThanOrEqual(kachel.rahmen.minX, 0, "\(masse)")
                XCTAssertLessThanOrEqual(kachel.rahmen.maxX, groesse.width, "\(masse)")
            }
        }
    }

    @MainActor func testSamenZufallEntsprichtDemPrototyp() {
        // Values of the prototype's `rng(3917)`.
        let zufall = GlitchSamenZufall(3917)
        XCTAssertEqual(zufall.naechste(), GlitchTestReferenz.erster, accuracy: 1e-12)
        XCTAssertEqual(zufall.naechste(), GlitchTestReferenz.zweiter, accuracy: 1e-12)
    }
}
