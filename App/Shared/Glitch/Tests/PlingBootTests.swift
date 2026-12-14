import XCTest

/// The boot animation's timeline is a pure value: duration, flight, landing burst, the snap-in wave, the calm end
/// and the honours for reduced motion. The lab's frame series reads the same numbers.
nonisolated final class PlingBootTests: XCTestCase {
    func testGesamtdauerHaeltDieGrenzeDesBoards() {
        XCTAssertLessThanOrEqual(PlingBootAblauf.dauer, 1.6, "Das Board erlaubt höchstens 1,6 s")
        XCTAssertGreaterThan(PlingBootAblauf.dauer, 1.0, "Der Lauf braucht genug Zeit für Flug und Einrasten")
        XCTAssertEqual(PlingBootAblauf.dauer, PlingBootAblauf.bewegungsEnde + PlingBootAblauf.uebergang)
    }

    func testFlugKommtVonAussenUndLandetAufDemRaster() {
        let beginn = PlingBootAblauf.bild(zeit: 0)
        XCTAssertEqual(beginn.phase, .flug)
        let (x0, y0) = PlingBootAblauf.flugVersatz(0)
        XCTAssertEqual(x0, -9)
        XCTAssertEqual(y0, -7)
        XCTAssertTrue(beginn.zellen.contains { $0.x == -9 && $0.y == -7 }, "Der Umschlag startet außerhalb seiner Zelle")

        // Shortly before landing the mark stands exactly on its final cell.
        let kurzDavor = PlingBootAblauf.bild(zeit: PlingBootAblauf.flugBis - 0.001)
        XCTAssertEqual(kurzDavor.phase, .flug)
        XCTAssertTrue(kurzDavor.zellen.contains { $0.x == 0 && $0.y == 0 && $0.farbe == .weiss })
        XCTAssertEqual(PlingBootAblauf.flugVersatz(1).x, 0)
        XCTAssertEqual(PlingBootAblauf.flugVersatz(1).y, 0)
    }

    func testSpurLiegtHinterDemFlugUndTraegtBeideMarkenfarben() {
        let bild = PlingBootAblauf.bild(zeit: 0.30)
        let cyan = bild.zellen.filter { $0.farbe == .cyan }
        let magenta = bild.zellen.filter { $0.farbe == .magenta }
        XCTAssertFalse(cyan.isEmpty, "Cyan gehört zur Pixelspur")
        XCTAssertFalse(magenta.isEmpty, "Magenta gehört zur Pixelspur")
        // The afterimages sit further along the start of the arc than the mark itself.
        let (dx, dy) = PlingBootAblauf.flugVersatz(0.30 / PlingBootAblauf.flugBis)
        XCTAssertTrue(bild.zellen.contains { $0.x < dx && $0.y < dy && $0.farbe == .cyan })
        XCTAssertTrue(bild.zellen.allSatisfy { $0.deckung > 0 && $0.deckung <= 1 })
    }

    func testZeichenVerschwindetNachDemAufprallNie() {
        // Every frame from the landing to the calm end shows the envelope's body: at most the scattered border cells
        // are out of place, never the whole shape.
        let koerper = PlingBild.koerper.count
        var zeit = PlingBootAblauf.flugBis
        while zeit < PlingBootAblauf.bewegungsEnde {
            let bild = PlingBootAblauf.bild(zeit: zeit)
            let weiss = bild.zellen.filter { $0.farbe == .weiss && $0.deckung == 1 }.count
            let ausserhalb = PlingBootAblauf.rastReihenfolge.count
            XCTAssertGreaterThanOrEqual(weiss, koerper - ausserhalb + PlingBild.klappeZu.count,
                                        "Bei \(zeit) s fehlt der Körper")
            zeit += 0.01
        }
    }

    func testAufprallStauchtEinmalUndWirftRandzellenAus() {
        let aufschlag = PlingBootAblauf.bild(zeit: PlingBootAblauf.flugBis + 0.002)
        XCTAssertEqual(aufschlag.phase, .aufprall)
        XCTAssertTrue(aufschlag.zellen.contains { $0.x == 0 && $0.y == 1 && $0.farbe == .weiss },
                      "Der Aufschlag staucht das Zeichen um eine Zelle")

        let danach = PlingBootAblauf.bild(zeit: PlingBootAblauf.flugBis + 0.08)
        XCTAssertTrue(danach.zellen.contains { $0.farbe == .cyan }, "Randzellen springen heraus")
        XCTAssertTrue(danach.zellen.contains { $0.farbe == .magenta })
        XCTAssertEqual(danach.zellen.filter { $0.deckung < 1 }.count, 4 + 4, "Acht Funken blenden ab")
    }

    func testRastenFuehrtDenRandInEinerWelleEin() {
        let anfang = PlingBootAblauf.bild(zeit: PlingBootAblauf.aufprallBis)
        let mitte = PlingBootAblauf.bild(zeit: PlingBootAblauf.aufprallBis
            + (PlingBootAblauf.rastenBis - PlingBootAblauf.aufprallBis) / 2)
        func draussen(_ bild: PlingBootBild) -> Int {
            bild.zellen.filter { $0.farbe != .weiss && $0.deckung == 1 && $0.x >= -1 && $0.x <= 9 }.count
        }
        XCTAssertEqual(anfang.phase, .rasten)
        XCTAssertGreaterThan(draussen(anfang), draussen(mitte), "Die Zellen rasten nach und nach ein")
        XCTAssertGreaterThan(draussen(mitte), 0)

        let fertig = PlingBootAblauf.bild(zeit: PlingBootAblauf.rastenBis)
        XCTAssertEqual(Set(fertig.zellen.map { "\($0.x),\($0.y),\($0.farbe)" }),
                       Set(PlingBootAblauf.endzellen.map { "\($0.x),\($0.y),\($0.farbe)" }))
    }

    func testRastReihenfolgeIstEinStreutesRandmuster() {
        let reihenfolge = PlingBootAblauf.rastReihenfolge
        XCTAssertGreaterThanOrEqual(reihenfolge.count, 6)
        XCTAssertLessThan(reihenfolge.count, PlingBild.koerper.count / 2, "Nur einzelne Randpixel springen")
        let koerper = Set(PlingBild.koerper.map { "\($0.0),\($0.1)" })
        XCTAssertTrue(reihenfolge.allSatisfy { koerper.contains("\($0.x),\($0.y)") })
        XCTAssertEqual(Set(reihenfolge.map { "\($0.x),\($0.y)" }).count, reihenfolge.count)
    }

    func testRuheUndWortmarkeAmEnde() {
        let spaet = PlingBootAblauf.bild(zeit: PlingBootAblauf.rastenBis)
        XCTAssertEqual(spaet.phase, .ruhe)
        XCTAssertEqual(spaet.wort, 1)
        XCTAssertEqual(spaet.geist, 0)

        let wortKommt = PlingBootAblauf.bild(zeit: PlingBootAblauf.wortAb + 0.05)
        XCTAssertGreaterThan(wortKommt.wort, 0)
        XCTAssertLessThan(wortKommt.wort, 1)

        let ende = PlingBootAblauf.bild(zeit: PlingBootAblauf.bewegungsEnde)
        XCTAssertEqual(ende, PlingBootAblauf.still)
        XCTAssertEqual(ende.phase, .still)
        XCTAssertEqual(ende.zellen.count, 42)
        XCTAssertEqual(ende.wort, 1)
    }

    func testRuhigeBewegungZeigtSofortDasStilleZeichen() {
        for zeit in [0.0, 0.2, 0.58, 0.9, 1.2, 5.0] {
            XCTAssertEqual(PlingBootAblauf.bild(zeit: zeit, ruhig: true), PlingBootAblauf.still,
                           "Bei Bewegung reduzieren läuft nichts, auch nicht bei \(zeit) s")
        }
    }

    func testUeberspringenLandetAufDemEndbild() {
        // The skip path draws the still frame, never an intermediate frame.
        XCTAssertEqual(PlingBootAblauf.bild(zeit: PlingBootAblauf.bewegungsEnde), PlingBootAblauf.still)
        XCTAssertEqual(PlingBootAblauf.bild(zeit: PlingBootAblauf.dauer + 2), PlingBootAblauf.still)
    }

    func testAlleZellenBleibenAufDerBuehne() {
        let breite = PlingBootRaster.buehneBreite
        let hoehe = PlingBootRaster.buehneHoehe
        for schritt in 0...150 {
            let zeit = PlingBootAblauf.bewegungsEnde * Double(schritt) / 150
            for zelle in PlingBootAblauf.bild(zeit: zeit).zellen {
                let x = zelle.x + PlingBootRaster.ursprung.x
                let y = zelle.y + PlingBootRaster.ursprung.y
                XCTAssertTrue((0 ..< breite).contains(x), "x \(x) bei \(zeit) s")
                XCTAssertTrue((0 ..< hoehe).contains(y), "y \(y) bei \(zeit) s")
            }
        }
    }

    func testRampenBleibenZwischenNullUndEins() {
        for zeit in stride(from: -0.5, through: 1.6, by: 0.05) {
            let wort = PlingBootAblauf.wortDeckung(zeit)
            let geist = PlingBootAblauf.geistDeckung(zeit)
            XCTAssertTrue((0 ... 1).contains(wort))
            XCTAssertTrue((0 ... 1).contains(geist))
            XCTAssertEqual(PlingBootAblauf.ramp(zeit, von: 1, bis: 0.5), zeit >= 0.5 ? 1 : 0,
                           "Eine verdrehte Rampe bleibt eine harte Kante")
        }
    }

    @MainActor func testMerkerLaeuftEinmalProKaltstart() {
        PlingBootMerker.zuruecksetzen()
        XCTAssertTrue(PlingBootMerker.offen)
        PlingBootMerker.verbrauchen()
        XCTAssertFalse(PlingBootMerker.offen)
        XCTAssertTrue(PlingBootMerker.verbraucht)
        PlingBootMerker.zuruecksetzen()
        XCTAssertTrue(PlingBootMerker.offen, "Nur ein neuer Prozess beginnt wieder kalt")
    }

    func testFrueheBereitschaftKuerztNurDasEnde() {
        // Ready on the first frame: flight and landing still play up to the minimum, then the cross-fade starts.
        let frueh = PlingBootStart.endzeit(ruhig: false, bereitSeit: 0)
        XCTAssertEqual(frueh, PlingBootStart.mindestlauf)
        XCTAssertGreaterThan(frueh, PlingBootAblauf.aufprallBis, "Einflug und Landung laufen immer")
        XCTAssertLessThan(frueh, PlingBootAblauf.bewegungsEnde, "Das Ende wird gekürzt")
        XCTAssertLessThanOrEqual(frueh + PlingBootAblauf.uebergang, 1.6)
        // Ready in the middle of the run: the cross-fade starts at once.
        XCTAssertEqual(PlingBootStart.endzeit(ruhig: false, bereitSeit: 1.0), 1.0)
    }

    func testSpaeteBereitschaftLaesstDenLaufAusspielen() {
        XCTAssertEqual(PlingBootStart.endzeit(ruhig: false, bereitSeit: nil), PlingBootAblauf.bewegungsEnde,
                       "Nie bereit: der Lauf endet von selbst")
        XCTAssertEqual(PlingBootStart.endzeit(ruhig: false, bereitSeit: 5), PlingBootAblauf.bewegungsEnde,
                       "Spät bereit: nach dem Lauf, nie später")
        XCTAssertLessThanOrEqual(PlingBootAblauf.dauer, 1.6)
    }

    func testBewegungReduzierenWartetHoechstensBisZurGrenze() {
        for bereit in [nil, 0, 0.5, 1.0, 3.0, 100.0] as [TimeInterval?] {
            let ende = PlingBootStart.endzeit(ruhig: true, bereitSeit: bereit)
            XCTAssertLessThanOrEqual(ende + PlingBootAblauf.uebergang, 1.6 + 1e-9,
                                     "Hartes Limit 1,6 s auch bei bereit \(String(describing: bereit))")
        }
        XCTAssertEqual(PlingBootStart.endzeit(ruhig: true, bereitSeit: 0.2), 0.2, "Bereit: sofort weg")
        XCTAssertEqual(PlingBootStart.endzeit(ruhig: true, bereitSeit: nil), PlingBootStart.ruhigGrenze)
    }

    func testBereitschaftBrauchtDenAbgeschlossenenRestore() {
        // Before `restore()` the inbox is still `.signedOut`: that is not ready, whatever the state says.
        XCTAssertFalse(PlingBootStart.bereit(restoreFertig: false, verbindet: false, hatRaeume: false))
        XCTAssertFalse(PlingBootStart.bereit(restoreFertig: false, verbindet: false, hatRaeume: true))
        // After it: connected, really signed out, or failed.
        XCTAssertTrue(PlingBootStart.bereit(restoreFertig: true, verbindet: false, hatRaeume: false))
        XCTAssertTrue(PlingBootStart.bereit(restoreFertig: true, verbindet: true, hatRaeume: true))
        // Still on the connecting spinner without rooms: not yet.
        XCTAssertFalse(PlingBootStart.bereit(restoreFertig: true, verbindet: true, hatRaeume: false))
    }

    func testUhrSpringtNachEinemHaengerNichtUeberDenFlugHinweg() {
        // A 1.2 s stall between two frames advances the run by one step only: the flight is not skipped.
        let danach = PlingBootStart.fortschritt(von: 0.02, vergangen: 1.2)
        XCTAssertEqual(danach, 0.02 + PlingBootStart.groessterSchritt, accuracy: 1e-9)
        XCTAssertLessThan(danach, PlingBootAblauf.flugBis)
        XCTAssertEqual(PlingBootStart.fortschritt(von: 0.5, vergangen: 0.016), 0.516, accuracy: 1e-9)
        XCTAssertEqual(PlingBootStart.fortschritt(von: 0.5, vergangen: -1), 0.5, "Die Uhr läuft nie rückwärts")
    }

    // MARK: Menübefehle und Startbild

    /// Repository root, from this file: App/Shared/Glitch/Tests/PlingBootTests.swift.
    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @MainActor func testBefehleRuhenSolangeDieAnimationDasFensterDeckt() {
        PlingBootMerker.zuruecksetzen()
        let status = PlingBootStatus.shared
        status.zuruecksetzen()
        XCTAssertTrue(status.sichtbar, "Vom Kaltstart an gilt die Sperre, auch vor dem ersten Frame")
        XCTAssertFalse(status.befehleErlaubt)
        status.beginnt()
        XCTAssertFalse(status.befehleErlaubt)
        status.endet()
        XCTAssertTrue(status.befehleErlaubt, "Nach der Animation wirken die Befehle wieder")
        PlingBootMerker.verbrauchen()
        status.zuruecksetzen()
        XCTAssertFalse(status.sichtbar, "Ein wiedergeöffnetes Fenster spielt nichts: keine Sperre")
        PlingBootMerker.zuruecksetzen()
        status.zuruecksetzen()
    }

    func testJederMenuebefehlDerMacAppIstDurchDieSperreGeschuetzt() throws {
        let quelle = try String(contentsOf: repo.appendingPathComponent("App/Sources/MessingNoApp.swift"),
                                encoding: .utf8)
        let bloecke = quelle.components(separatedBy: "CommandMenu(").count - 1
            + quelle.components(separatedBy: "CommandGroup(").count - 1
        let gesperrt = quelle.components(separatedBy: ".disabled(!befehle)").count - 1
        // The update check under the app menu acts on no chat and is deliberately not held back; it is the only one.
        let frei = quelle.components(separatedBy: "CommandGroup(after: .appInfo)").count - 1
        XCTAssertGreaterThan(bloecke, 0)
        XCTAssertEqual(frei, 1, "Nur die Update-Suche unter dem App-Menü bleibt ohne Sperre")
        XCTAssertEqual(gesperrt, bloecke - frei, "Jedes Menü und jede Befehlsgruppe braucht die Sperre der Animation")
        XCTAssertTrue(quelle.contains("PlingBootStatus.shared.befehleErlaubt"))
    }

    /// The view wiring is not reachable from a unit test, so the source must still carry the calls that keep the
    /// menu lock and the time limits alive: dropping one of them fails here.
    func testViewVerdrahtungRuftSperreUndGrenzenAuf() throws {
        let quelle = try String(contentsOf: repo.appendingPathComponent("App/Shared/Glitch/PlingBoot.swift"),
                                encoding: .utf8)
        for aufruf in [".onDisappear { steuerung.verschwindet() }", ".onAppear { steuerung.erscheint() }",
                       "uhr.ersterFrameFehlt(", "uhr.wandzeitUeberschritten(", "uhr.tick(context.date)"] {
            XCTAssertTrue(quelle.contains(aufruf), "PlingBoot.swift ruft \(aufruf) nicht mehr auf")
        }
    }

    /// The block of one target in `project.yml`, from its header line to the next target.
    private func zielblock(_ name: String, in projekt: String) throws -> String {
        let zeilen = projekt.components(separatedBy: "\n")
        let start = try XCTUnwrap(zeilen.firstIndex { $0 == "  \(name):" }, "Target \(name) fehlt in project.yml")
        let rest = zeilen[(start + 1)...]
        let ende = rest.firstIndex { $0.hasPrefix("  ") && !$0.hasPrefix("   ") && $0.hasSuffix(":") } ?? zeilen.endIndex
        return zeilen[start ..< ende].joined(separator: "\n")
    }

    func testStartbildHatDenGrundDerAnimation() throws {
        let farbe = try String(contentsOf: repo.appendingPathComponent(
            "iOS/LaunchGrund.xcassets/LaunchGrund.colorset/Contents.json"), encoding: .utf8)
        let hex = PlingBootAblauf.grundHex
        for (name, wert) in [("red", (hex >> 16) & 0xFF), ("green", (hex >> 8) & 0xFF), ("blue", hex & 0xFF)] {
            XCTAssertTrue(farbe.contains("\"\(name)\" : \"0x\(String(format: "%02X", wert))\""),
                          "LaunchGrund.\(name) muss \(String(format: "%02X", wert)) sein")
        }
        XCTAssertFalse(farbe.contains("appearances"), "Der Grund ist in hell und dunkel derselbe")
        // Every iOS app target (the app and the lab) carries the launch colour and the asset catalog itself.
        let projekt = try String(contentsOf: repo.appendingPathComponent("project.yml"), encoding: .utf8)
        for ziel in ["MessingNoiOS", "MessingNoGlitchLabiOS"] {
            let block = try zielblock(ziel, in: projekt)
            XCTAssertTrue(block.contains("UIColorName: LaunchGrund"), "\(ziel): UILaunchScreen braucht UIColorName")
            XCTAssertTrue(block.contains("path: iOS/LaunchGrund.xcassets"), "\(ziel): Katalog fehlt in den Sources")
        }
        // The app's Info.plist ties the key to the colour: UILaunchScreen > UIColorName > LaunchGrund.
        let plist = try String(contentsOf: repo.appendingPathComponent("iOS/Info.plist"), encoding: .utf8)
        let muster = try NSRegularExpression(pattern: "<key>UILaunchScreen</key>\\s*<dict>\\s*<key>UIColorName</key>"
            + "\\s*<string>LaunchGrund</string>", options: [])
        XCTAssertNotNil(muster.firstMatch(in: plist, range: NSRange(plist.startIndex..., in: plist)))
    }

    // MARK: Uhr und Gate

    func testUhrStartetErstMitDemErstenGezeichnetenFrame() {
        let uhr = PlingBootUhr()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        uhr.erscheint(t0)
        XCTAssertNil(uhr.start, "Erscheinen allein startet den Lauf nicht")
        XCTAssertNil(uhr.laufzeit(ruhig: false, jetzt: t0.addingTimeInterval(5)))
        uhr.tick(t0.addingTimeInterval(1.5)) // the first frame, long after the view appeared
        XCTAssertEqual(uhr.start, t0.addingTimeInterval(1.5))
        XCTAssertEqual(uhr.zeit, 0, "Der erste Frame ist Sekunde 0: der Flug beginnt dort, nicht früher")
    }

    func testUhrTickUeberspringtNachEinemHaengerDenFlugNicht() {
        let uhr = PlingBootUhr()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        uhr.tick(t0)
        uhr.tick(t0.addingTimeInterval(0.016))
        uhr.tick(t0.addingTimeInterval(1.216)) // 1.2 s stall
        XCTAssertEqual(uhr.zeit, 0.016 + PlingBootStart.groessterSchritt, accuracy: 1e-9)
        XCTAssertLessThan(uhr.zeit, PlingBootAblauf.flugBis)
    }

    func testOhneErstenFrameEndetDasGateNachDerGrenze() {
        let uhr = PlingBootUhr()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertFalse(uhr.ersterFrameFehlt(jetzt: t0), "Ohne erschienen gibt es nichts zu überschreiten")
        uhr.erscheint(t0)
        XCTAssertFalse(uhr.ersterFrameFehlt(jetzt: t0.addingTimeInterval(PlingBootStart.ersterFrameGrenze - 0.1)))
        XCTAssertTrue(uhr.ersterFrameFehlt(jetzt: t0.addingTimeInterval(PlingBootStart.ersterFrameGrenze + 0.1)))
        uhr.tick(t0.addingTimeInterval(1.9))
        XCTAssertFalse(uhr.ersterFrameFehlt(jetzt: t0.addingTimeInterval(10)), "Mit einem Frame gilt nur die Wandzeit")
    }

    func testWandzeitGrenzeBegrenztJedenLauf() {
        let uhr = PlingBootUhr()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        uhr.tick(t0)
        XCTAssertFalse(uhr.wandzeitUeberschritten(jetzt: t0.addingTimeInterval(PlingBootStart.wandzeitGrenze - 0.1)))
        XCTAssertTrue(uhr.wandzeitUeberschritten(jetzt: t0.addingTimeInterval(PlingBootStart.wandzeitGrenze + 0.1)))
        XCTAssertGreaterThan(PlingBootStart.wandzeitGrenze, PlingBootAblauf.dauer, "Die Grenze greift nur im Ausnahmefall")
    }

    @MainActor func testGateSperreHaengtNie() {
        let status = PlingBootStatus.shared
        // Cold start: the animation appears and locks, then ends by itself.
        PlingBootMerker.zuruecksetzen()
        status.zuruecksetzen()
        var gate = PlingBootGateSteuerung(status: status, offen: true)
        gate.erscheint()
        XCTAssertTrue(status.sichtbar)
        gate.beendet()
        XCTAssertFalse(status.sichtbar)
        XCTAssertFalse(gate.zeigen)

        // The window is closed in the middle of the run: the gate disappears, the lock must go.
        PlingBootMerker.zuruecksetzen()
        status.zuruecksetzen()
        gate = PlingBootGateSteuerung(status: status, offen: true)
        gate.erscheint()
        XCTAssertTrue(status.sichtbar)
        gate.verschwindet()
        XCTAssertFalse(status.sichtbar, "Fenster zu während der Animation darf die Menüs nicht sperren")

        // Re-opened window: the merker is spent, the gate is not due, and the lock the cold start left is lifted.
        status.zuruecksetzen()
        XCTAssertTrue(status.sichtbar == PlingBootMerker.offen)
        PlingBootMerker.verbrauchen()
        status.beginnt() // a lock still standing from before
        let wieder = PlingBootGateSteuerung(status: status, offen: PlingBootMerker.offen)
        XCTAssertFalse(wieder.zeigen)
        wieder.erscheint()
        XCTAssertFalse(status.sichtbar, "Auch ohne Animation bleibt keine Sperre zurück")
        PlingBootMerker.zuruecksetzen()
        status.zuruecksetzen()
    }
}
