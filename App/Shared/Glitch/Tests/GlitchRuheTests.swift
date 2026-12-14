import XCTest

/// „Ruhige Darstellung“, cancellation, typing pause and the central clock.
nonisolated final class GlitchRuheTests: XCTestCase {
    @MainActor func testEinstellungIstPersistent() {
        let speicher = testSpeicher()
        let erste = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        XCTAssertFalse(erste.istAktiv)
        erste.schalter = true
        let zweite = RuhigeDarstellung(speicher: speicher, system: TestSystemBewegung())
        XCTAssertTrue(zweite.istAktiv)
        XCTAssertTrue(speicher.bool(forKey: RuhigeDarstellung.schluessel))
    }

    @MainActor func testBewegungReduzierenAktiviertUndSperrt() {
        let bewegung = TestSystemBewegung()
        let speicher = testSpeicher()
        let ruhig = RuhigeDarstellung(speicher: speicher, system: bewegung)
        XCTAssertFalse(ruhig.istGesperrt)
        bewegung.umschalten(true)
        XCTAssertTrue(ruhig.istAktiv)
        XCTAssertTrue(ruhig.istGesperrt)
        ruhig.schalter = false
        XCTAssertTrue(ruhig.istAktiv, "Der gesperrte Schalter ändert nichts")
        XCTAssertFalse(ruhig.nutzerWunsch, "Der Wunsch des Nutzers bleibt gespeichert")
        bewegung.umschalten(false)
        XCTAssertFalse(ruhig.istAktiv)
        XCTAssertFalse(ruhig.istGesperrt)
    }

    @MainActor func testStartMitReduzierterBewegung() {
        let bewegung = TestSystemBewegung()
        bewegung.istReduziert = true
        let ruhig = RuhigeDarstellung(speicher: testSpeicher(), system: bewegung)
        XCTAssertTrue(ruhig.istAktiv)
        XCTAssertTrue(ruhig.istGesperrt)
    }

    @MainActor func testRuheStopptLaufendeEffekteSofort() {
        let uhr = TestUhr()
        let (system, ruhig) = testSystem(uhr: uhr)
        system.chatGewechselt()
        var jitter = CGSize.zero
        var jitterWerte = 0
        system.abspielen(GlitchVorgaben.jitter) { jitter = $0; jitterWerte += 1 }
        var anzeige: String? = "▓▒░"
        system.abspielen(GlitchScramble.ablauf("Demo") { 0.1 }) { anzeige = $0 }
        XCTAssertGreaterThan(system.laufendeEffekte, 0)
        XCTAssertNotNil(system.riss)

        ruhig.schalter = true

        // Synchronously, without a single clock step.
        XCTAssertEqual(system.laufendeEffekte, 0)
        XCTAssertNil(system.riss)
        XCTAssertNil(system.rissMuster)
        XCTAssertEqual(jitter, .zero)
        XCTAssertNil(anzeige)
        XCTAssertFalse(uhr.hatWeckung, "Nichts mehr geplant")
        let danach = jitterWerte
        uhr.vorspulen(5)
        XCTAssertEqual(jitterWerte, danach, "Kein Bild kommt nach dem Abbruch")
    }

    @MainActor func testBewegungReduzierenStopptLaufendeEffekteSofort() {
        let uhr = TestUhr()
        let bewegung = TestSystemBewegung()
        let (system, _) = testSystem(uhr: uhr, bewegung: bewegung)
        system.chatGewechselt()
        bewegung.umschalten(true)
        XCTAssertEqual(system.laufendeEffekte, 0)
        XCTAssertNil(system.riss)
    }

    @MainActor func testRuheLaesstKeinEreignisZu() {
        let (system, ruhig) = testSystem()
        ruhig.schalter = true
        for ereignis in GlitchSystem.Ereignis.allCases {
            XCTAssertFalse(system.ausloesen(ereignis), "\(ereignis)")
        }
        XCTAssertFalse(system.gesendet().ankunft)
    }

    @MainActor func testRuheStopptDenTakt() {
        let uhr = TestUhr()
        let (system, ruhig) = testSystem(uhr: uhr)
        let empfaenger = TestEmpfaenger([GlitchVorgaben.drift1])
        system.takt.anmelden(empfaenger)
        XCTAssertTrue(uhr.hatWeckung)
        ruhig.schalter = true
        XCTAssertFalse(uhr.hatWeckung)
        uhr.vorspulen(30)
        XCTAssertTrue(empfaenger.takte.isEmpty)
    }

    @MainActor func testVerborgenesFensterErzeugtKeineWeckung() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, selbstRiss: true)
        let empfaenger = TestEmpfaenger([GlitchVorgaben.drift1, GlitchVorgaben.blenden])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        XCTAssertTrue(system.selbstRissGeplant)
        uhr.vorspulen(3)
        XCTAssertFalse(empfaenger.takte.isEmpty)
        uhr.vorspulen(1) // lets a rift that started in those 3 s run out
        let bisher = empfaenger.takte.count
        let ereignisse = system.verlauf.count

        empfaenger.istLebendig = false
        system.lebendigkeitGeaendert()

        XCTAssertFalse(uhr.hatWeckung, "Kein Timer, solange das Fenster verborgen ist")
        XCTAssertFalse(system.selbstRissGeplant)
        uhr.vorspulen(60)
        XCTAssertEqual(empfaenger.takte.count, bisher)
        XCTAssertEqual(system.verlauf.count, ereignisse)
    }

    /// The empty state's font runs wait the same way: a hidden window holds neither a run nor a timer for one.
    @MainActor func testVerborgenesFensterWartetOhneWeckungAufDieSchrift() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        let empfaenger = TestEmpfaenger([])
        empfaenger.istLebendig = false
        system.takt.anmelden(empfaenger)
        var laeufe = 0
        system.sobaldLebendig { laeufe += 1 }
        XCTAssertEqual(laeufe, 0)
        XCTAssertEqual(system.wartetAufBelebung, 1)
        XCTAssertFalse(uhr.hatWeckung, "Kein Timer, solange kein Fenster lebt")
        uhr.vorspulen(60)
        XCTAssertEqual(laeufe, 0)

        empfaenger.istLebendig = true
        system.lebendigkeitGeaendert()
        XCTAssertEqual(laeufe, 1, "Das sichtbare Fenster nimmt den wartenden Lauf genau einmal auf")
        XCTAssertEqual(system.wartetAufBelebung, 0)
        system.lebendigkeitGeaendert()
        XCTAssertEqual(laeufe, 1)
        system.sobaldLebendig { laeufe += 1 }
        XCTAssertEqual(laeufe, 2, "Lebt ein Fenster, läuft es sofort")
    }

    /// The empty state goes away while its run waits for a living window (a chat chosen from a notification): once the
    /// window is visible again nothing runs and nothing plans for the view that is gone.
    @MainActor func testVerschwundeneSchriftLaeuftNachBelebungNichtWeiter() {
        for verschwindet in [true, false] {
            let uhr = TestUhr()
            let (system, _) = testSystem(uhr: uhr)
            let empfaenger = TestEmpfaenger([])
            empfaenger.istLebendig = false
            system.takt.anmelden(empfaenger)
            let ablauf = GlitchSchriftTakt(system: system)
            ablauf.setzen(bereit: true, text: GlitchSchriftTitel.text)
            uhr.vorspulen(120) // past the longest pause: the run is due and waits
            XCTAssertEqual(system.wartetAufBelebung, 1)
            XCTAssertFalse(uhr.hatWeckung)

            if verschwindet { ablauf.beenden() }
            empfaenger.istLebendig = true
            system.lebendigkeitGeaendert()
            uhr.vorspulen(120)

            if verschwindet {
                XCTAssertEqual(system.wartetAufBelebung, 0)
                XCTAssertFalse(ablauf.istAktiv, "Kein neuer Plan für die verschwundene Ansicht")
                XCTAssertFalse(uhr.hatWeckung)
                XCTAssertTrue(system.verlauf.isEmpty, "Kein Schriftlauf nach der Belebung")
            } else {
                // Control: the same steps without disappearing do resume, so the case above checks something.
                XCTAssertTrue(ablauf.istAktiv)
                XCTAssertFalse(system.verlauf.isEmpty)
            }
        }
    }

    @MainActor func testTaktWecktNurBeiEchtenSpruengen() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        let empfaenger = TestEmpfaenger([GlitchVorgaben.drift1])
        system.takt.anmelden(empfaenger)
        uhr.vorspulen(32)
        XCTAssertEqual(empfaenger.takte.count, uhr.aufrufe)
        // Three visible changes per 3.2 s period; the step back to an equal state does not wake the clock.
        XCTAssertLessThanOrEqual(uhr.aufrufe, 31)
        XCTAssertGreaterThanOrEqual(uhr.aufrufe, 29)
    }

    @MainActor func testAlleSpurenTeilenEinenTimer() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        let empfaenger = [TestEmpfaenger(GlitchVorgaben.alleSpuren), TestEmpfaenger(GlitchVorgaben.alleSpuren)]
        empfaenger.forEach(system.takt.anmelden)
        uhr.vorspulen(60)
        let spruenge = GlitchVorgaben.alleSpuren.reduce(0) { $0 + $1.spruengeProSekunde }
        XCTAssertGreaterThan(uhr.aufrufe, 60)
        XCTAssertLessThanOrEqual(Double(uhr.aufrufe) / 60, spruenge + 0.1)
        XCTAssertEqual(empfaenger[0].takte, empfaenger[1].takte, "Beide hängen am selben Takt")
    }

    @MainActor func testSelbstRissAbstaendeBleibenImRahmen() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(7), selbstRiss: true)
        let empfaenger = TestEmpfaenger([])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        uhr.vorspulen(600)
        XCTAssertTrue(empfaenger.istLebendig)
        let zeiten = system.verlauf.filter { $0.ereignis == .selbst }.map(\.zeit)
        XCTAssertGreaterThan(zeiten.count, 50)
        for (eins, zwei) in zip(zeiten, zeiten.dropFirst()) {
            XCTAssertGreaterThanOrEqual(zwei - eins, GlitchVorgaben.selbstRissMinimum - 0.001)
            XCTAssertLessThanOrEqual(zwei - eins, GlitchVorgaben.selbstRissMaximum + 0.001)
        }
    }

    @MainActor func testSelbstRissPausiertWaehrendDesTippens() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(7), selbstRiss: true)
        let empfaenger = TestEmpfaenger([])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        system.eingabeFokus(true)
        for _ in 0 ..< 600 {
            system.tippenNotiert()
            uhr.vorspulen(0.1)
        }
        XCTAssertTrue(system.verlauf.isEmpty, "Kein selbstausgelöster Riss in 60 s Tippen")
        uhr.vorspulen(GlitchVorgaben.tippenRuhe + GlitchVorgaben.selbstRissMaximum + 0.1)
        XCTAssertFalse(system.verlauf.isEmpty, "Nach dem Tippen läuft er weiter")
        XCTAssertTrue(empfaenger.istLebendig)
    }

    @MainActor func testZweiFelderTeilenSichDenFokusNicht() {
        let (system, _) = testSystem()
        system.eingabeFokus(true, feld: "a")
        system.eingabeFokus(true, feld: "b")
        system.eingabeFokus(false, feld: "a")
        system.tippenNotiert()
        XCTAssertTrue(system.tipptGerade, "Feld b hat weiter den Fokus")
        system.eingabeFokus(false, feld: "b")
        XCTAssertFalse(system.tipptGerade)
    }

    @MainActor func testInaktivesFensterLoestKeinEreignisAus() {
        let (system, _) = testSystem()
        for ereignis in GlitchSystem.Ereignis.allCases {
            XCTAssertFalse(system.ausloesen(ereignis, fensterLebendig: false), "\(ereignis)")
        }
        XCTAssertFalse(system.gesendet(fensterLebendig: false).ankunft)
        system.chatGewechselt(fensterLebendig: false)
        XCTAssertNil(system.riss)
        XCTAssertTrue(system.verlauf.isEmpty)
        XCTAssertEqual(system.laufendeEffekte, 0)
        XCTAssertTrue(system.ausloesen(.logo, fensterLebendig: true), "Abgelehnte Ereignisse setzen keine Sperre")
    }

    /// Codex finding on cb7b646: settings open and inactive, main window active, hover on the rail logo.
    @MainActor func testInaktiveEinstellungenBremsenDasAktiveHauptfensterNicht() {
        let (system, _) = testSystem()
        let einstellungen = TestEmpfaenger([GlitchVorgaben.drift1])
        einstellungen.istLebendig = false
        system.takt.anmelden(einstellungen)
        XCTAssertFalse(system.takt.hatLebendige, "Die einzigen Ebenen liegen im inaktiven Fenster")
        XCTAssertTrue(system.ausloesen(.logo, fensterLebendig: true), "Das Hauptfenster hat keine Ebenen, ist aber aktiv")
        for ereignis in GlitchSystem.Ereignis.allCases where ereignis != .selbst {
            let (zweites, _) = testSystem()
            zweites.takt.anmelden(einstellungen)
            XCTAssertTrue(zweites.ausloesen(ereignis, fensterLebendig: true), "\(ereignis)")
        }
    }

    @MainActor func testAnkunftSpieltJeNachrichtEinmal() {
        let (system, _) = testSystem()
        XCTAssertTrue(system.ankunftBeanspruchen("a"))
        XCTAssertFalse(system.ankunftBeanspruchen("a"), "Die Zeile kehrt aus dem Scrollbereich zurück")
        XCTAssertTrue(system.ankunftBeanspruchen("b"))
    }

    @MainActor func testStillerBlickSiehtKeinenRiss() {
        let (system, _) = testSystem()
        system.chatGewechselt()
        XCTAssertNotNil(system.riss(still: false))
        XCTAssertNil(system.riss(still: true))
        XCTAssertFalse(system.rissStark(still: true))
    }

    @MainActor func testVerlaufBleibtBegrenzt() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        for _ in 0 ..< GlitchSystem.verlaufGrenze * 2 {
            system.ausloesen(.selbst)
            uhr.vorspulen(1)
        }
        XCTAssertEqual(system.verlauf.count, GlitchSystem.verlaufGrenze)
    }

    @MainActor func testFokusOhneTippenPausiertNicht() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        system.eingabeFokus(true)
        XCTAssertFalse(system.tipptGerade)
        system.tippenNotiert()
        XCTAssertTrue(system.tipptGerade)
        uhr.vorspulen(GlitchVorgaben.tippenRuhe + 0.01)
        XCTAssertFalse(system.tipptGerade)
    }

    @MainActor func testEingangPausiertWaehrendDesTippens() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr)
        system.eingabeFokus(true)
        // Let the focus rift and shared lock finish so only typing can block `.eingang`.
        uhr.vorspulen(GlitchVorgaben.sperre + 0.5)
        XCTAssertNil(system.riss)
        let vorher = system.verlauf.count

        system.tippenNotiert()
        system.nachrichtEingegangen(fensterLebendig: true)
        XCTAssertEqual(system.verlauf.count, vorher, "Eingehende Nachricht darf während des Tippens keinen Riss auslösen")
        XCTAssertNil(system.riss)

        uhr.vorspulen(GlitchVorgaben.tippenRuhe + 0.01)
        system.nachrichtEingegangen(fensterLebendig: true)
        XCTAssertEqual(system.verlauf.last?.ereignis, .eingang, "Nach der Tipp-Ruhe läuft der Eingangs-Riss wieder")
        XCTAssertNotNil(system.riss)
    }
}
