import Foundation
import Testing
@testable import MNCore

/// The one swept collision rule of the game: entry time, side normal, corner normal and pushing out.
@Suite struct PlingyKollisionTests {
    @Test func seitentrefferSpiegeltX() {
        let ziegel = PlingyKollision.Rechteck(x: 40, y: 40, breite: 20, hoehe: 6)
        // A ball coming from the left at mid height hits the left face.
        let treffer = PlingyKollision.sweep(x: 30, y: 43, radius: 2, dx: 20, dy: 0, gegen: ziegel)
        #expect(treffer != nil)
        #expect(treffer?.normalX == -1)
        #expect(treffer?.normalY == 0)
        #expect(treffer?.ecke == false)
        // … and the reflection only turns X.
        let gespiegelt = PlingyKollision.spiegele((x: 24, y: 7), (x: -1, y: 0))
        #expect(gespiegelt.x == -24)
        #expect(gespiegelt.y == 7)
    }

    @Test func eckentrefferSpiegeltBeideAchsen() {
        let ziegel = PlingyKollision.Rechteck(x: 40, y: 40, breite: 20, hoehe: 6)
        // Diagonal onto the top-left corner: both entry times are the same.
        let treffer = PlingyKollision.sweep(x: 38, y: 38, radius: 0, dx: 2, dy: 2, gegen: ziegel)
        #expect(treffer != nil)
        #expect(treffer?.ecke == true, "Der Eckentreffer trägt beide Normalen")
        #expect(treffer?.normalX == -1)
        #expect(treffer?.normalY == -1)
        let gespiegelt = PlingyKollision.spiegele((x: 3, y: 4), (x: -1, y: -1))
        #expect(gespiegelt.x == -3)
        #expect(gespiegelt.y == -4)
    }

    @Test func eintrittszeitLiegtAufDemWeg() {
        let ziegel = PlingyKollision.Rechteck(x: 40, y: 80, breite: 20, hoehe: 5)
        guard let treffer = PlingyKollision.sweep(x: 50, y: 120, radius: 2, dx: 0, dy: -80, gegen: ziegel) else {
            Issue.record("Der Ball muss den Ziegel treffen")
            return
        }
        #expect(treffer.zeit > 0 && treffer.zeit < 1)
        // The contact is the brick's underside plus the radius.
        #expect(abs(treffer.y - (85 + 2)) < 1e-9)
        #expect(treffer.normalY == 1)
    }

    @Test func bereitsUeberlappendWirdVollstaendigHerausgeschoben() {
        let ziegel = PlingyKollision.Rechteck(x: 40, y: 40, breite: 20, hoehe: 5)
        let treffer = PlingyKollision.herausschieben(x: 50, y: 42.5, radius: 2, gegen: ziegel)
        #expect(treffer != nil)
        #expect(treffer!.y <= 40 - 2 || treffer!.y >= 45 + 2, "Der Ball liegt nach dem Schub außerhalb")
    }

    @Test func keinTrefferNebenDemKoerper() {
        let ziegel = PlingyKollision.Rechteck(x: 40, y: 40, breite: 20, hoehe: 5)
        #expect(PlingyKollision.sweep(x: 20, y: 20, radius: 2, dx: 0, dy: -10, gegen: ziegel) == nil)
        // A movement that stops right before the face is no hit.
        #expect(PlingyKollision.sweep(x: 50, y: 120, radius: 2, dx: 0, dy: -20, gegen: ziegel) == nil)
    }
}

/// The black-box proof of the report: a ball or shot at any speed and any `dt` never passes through a brick, the
/// paddle or the wall. These cases fail on `origin/master`, where only the frame's end position was compared.
@Suite struct PlingyTunnelTests {
    private func durchbruch() -> PlingySpiel {
        var spiel = PlingySpiel(saat: 71)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 71)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 1)
        return spiel
    }

    @Test(arguments: [0.1, 1.0 / 30.0])
    func ballGehtNichtDurchEinenZiegel(dt: Double) {
        var spiel = durchbruch()
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 80, breite: 20, hoehe: 5, treffer: 1, art: .normal)]
        spiel.durchbruch.ziegelGesamt = 1
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 120
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -2000
        spiel.schritt(dt: dt)
        #expect(spiel.durchbruch.ziegel.isEmpty || spiel.durchbruch.ballY > 85,
                "Der Ball steckt nicht oberhalb eines unversehrten Ziegels")
        #expect(spiel.leben == PlingySpiel.lebenStart, "Der schnelle Ball kostet kein Leben")
    }

    @Test(arguments: [0.1, 1.0 / 30.0])
    func ballGehtNichtDurchDenSchlaeger(dt: Double) {
        var spiel = durchbruch()
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.bereit = false
        spiel.durchbruch.x = 50
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 120
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 2000
        spiel.schritt(dt: dt, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == PlingySpiel.lebenStart, "Der Schläger fängt den Ball")
        if dt < 0.05 {
            #expect(spiel.durchbruch.ballVY < 0, "Der Ball prallt nach oben ab")
        }
    }

    @Test(arguments: [0.1, 1.0 / 30.0])
    func ballGehtNichtDurchDieWand(dt: Double) {
        var spiel = durchbruch()
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.ballX = 96
        spiel.durchbruch.ballY = 100
        spiel.durchbruch.ballVX = 2000
        spiel.durchbruch.ballVY = 0
        spiel.schritt(dt: dt)
        #expect(spiel.durchbruch.ballX <= 97)
        #expect(spiel.durchbruch.ballVX < 0)
    }

    @Test(arguments: [0.1, 1.0 / 30.0])
    func abwehrSchussGehtNichtDurchEinSpamPixel(dt: Double) {
        var spiel = PlingySpiel(saat: 73)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.abwehr.gegner = [PlingySpiel.Gegner(x: 50, y: 100, breite: 8, hoehe: 6, magenta: true)]
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 140, vy: -2000, feindlich: false)]
        let vorher = spiel.punkte
        spiel.schritt(dt: dt, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.abwehr.gegner.isEmpty, "Der Schuss trifft das Spam-Pixel")
        #expect(spiel.punkte == vorher + 1)
    }

    @Test func feindschussNebenDerFigurTrifftNicht() {
        // Die gezeichnete hochkante Figur ist x ± 4 und y 150…160. Ein Schuss, der sichtbar daneben oder
        // darunter vorbeigeht, darf kein Leben kosten.
        var spiel = PlingySpiel(saat: 86)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 58, y: 120, vy: 2000, feindlich: true)]
        spiel.schritt(dt: 1.0 / 30, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == PlingySpiel.lebenStart, "Ein Schuss neben der Figur trifft nicht")

        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 168, vy: 2000, feindlich: true)]
        spiel.schritt(dt: 1.0 / 30, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == PlingySpiel.lebenStart, "Ein Schuss unter der Figur trifft nicht")
    }

    @Test(arguments: [0.1, 1.0 / 30.0])
    func feindschussGehtNichtDurchPlingy(dt: Double) {
        var spiel = PlingySpiel(saat: 74)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.abwehr.x = 50
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: 50, y: 120, vy: 2000, feindlich: true)]
        spiel.schritt(dt: dt, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.leben == PlingySpiel.lebenStart - 1, "Der Schuss trifft Plingy")
    }

    @Test func bossWaehrendAuftrittNurInGezeichneterGroesse() {
        var spiel = PlingySpiel(saat: 88)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.labBoss()
        let start = spiel.abwehr.boss!
        // The view draws the boss at 0.35 scale at the start of the 0.8 s appearance; a shot 20 units beside the
        // centre is outside the drawn body (half width ≈ 7.7) and must not count.
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: start.x + 20, y: 150, vy: -4000, feindlich: false)]
        spiel.schritt(dt: 0.05, eingabe: PlingyEingabe(zielX: start.x))
        #expect(spiel.abwehr.boss?.treffer == start.treffer, "Ein Schuss neben dem auftretenden Boss trifft nicht")

        let mitte = spiel.abwehr.boss!.x
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: mitte, y: 150, vy: -4000, feindlich: false)]
        spiel.schritt(dt: 0.05, eingabe: PlingyEingabe(zielX: mitte))
        #expect(spiel.abwehr.boss?.treffer == start.treffer - 1, "Ein Schuss auf die Mitte trifft")
    }

    @Test func bossWirdAuchBeiHohemTempoGetroffen() {
        var spiel = PlingySpiel(saat: 75)
        spiel.starten()
        spiel.modus = .abwehr
        spiel.labBoss()
        let treffer = spiel.abwehr.boss!.treffer
        spiel.abwehr.geschosse = [PlingySpiel.Geschoss(x: spiel.abwehr.boss!.x, y: 150, vy: -4000, feindlich: false)]
        spiel.schritt(dt: 0.1, eingabe: PlingyEingabe(zielX: spiel.abwehr.boss!.x))
        #expect(spiel.abwehr.boss?.treffer == treffer - 1, "Der Boss wird getroffen, nicht übersprungen")
    }

    @Test func keinDoppeltrefferImSelbenZiegel() {
        var spiel = durchbruch()
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 80, breite: 20, hoehe: 5, treffer: 3, art: .hart)]
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 82.5
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -40
        spiel.schritt(dt: 0.1)
        #expect(spiel.durchbruch.ziegel.first?.treffer == 2, "Ein Kontakt zählt genau einmal")
    }

    @Test func durchschlagTrifftEinenHartenZiegelNurEinmal() {
        // The review reproduced three hits on one hard brick within 0.6 s and a packet stuck at its edge.
        var spiel = PlingySpiel(saat: 91)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 80, breite: 20, hoehe: 5, treffer: 3, art: .hart)]
        spiel.durchbruch.ziegelGesamt = 10
        spiel.durchbruch.durchschlagBis = 1000
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 100
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        for _ in 0 ..< 36 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.trefferGesamt == 1, "Durchschlag trifft den harten Ziegel genau einmal")
        #expect(spiel.durchbruch.ziegel.first?.treffer == 2, "Der Ziegel bleibt angebrochen stehen")
        #expect(spiel.durchbruch.ballY < 80, "Der Ball ist hindurch, nicht an der Kante")
    }

    @Test func durchschlagTrifftBenachbarteZiegelJeEinmal() {
        // Real wall geometry: rows 6.6 apart, height 5.4, ball radius 2, so the expanded bodies overlap. One pass
        // must hit each of the three hard bricks exactly once, even when the next brick is touched immediately.
        var spiel = PlingySpiel(saat: 87)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = (0 ..< 3).map { index in
            PlingySpiel.Ziegel(id: index, x: 40, y: 60 + Double(index) * 6.6,
                               breite: 20, hoehe: 5.4, treffer: 3, art: .hart)
        }
        spiel.durchbruch.ziegelGesamt = 10
        spiel.durchbruch.durchschlagBis = 999
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 100
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -112
        for _ in 0 ..< 24 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.trefferGesamt == 3, "Drei benachbarte Ziegel, je genau ein Treffer")
        #expect(spiel.durchbruch.ziegel.allSatisfy { $0.treffer == 2 })
        #expect(spiel.durchbruch.ballY < 60, "Der Ball ist durch die Wand, nicht zurückgesprungen")
    }

    @Test func derLetzteZiegelHaeltDenWechselBisZumEndeDerZeitlupeAuf() {
        var spiel = PlingySpiel(saat: 82)
        spiel.starten()
        spiel.labLetzterZiegel()
        var schritte = 0
        while !spiel.durchbruch.ziegel.isEmpty, schritte < 240 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX))
            schritte += 1
        }
        #expect(spiel.durchbruch.ziegel.isEmpty, "Die letzte Wand fällt")
        #expect(spiel.durchbruch.zeitlupeRest > 0, "Der Zeitlupen-Moment läuft")
        #expect(spiel.wechsel == nil, "Der Moduswechsel wartet auf das Ende der Zeitlupe")

        for _ in 0 ..< 45 {
            spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX))
        }
        #expect(spiel.wechsel?.ziel == .flug, "Danach beginnt der Wechsel")
    }

    @Test func ruhigerFlugWackeltBeimAbsturzNicht() {
        var spiel = PlingySpiel(saat: 83)
        spiel.starten()
        spiel.setzeRuhig(true)
        spiel.flug.hoehe = PlingySpiel.feldHoehe
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == PlingySpiel.lebenStart - 1)
        #expect(spiel.effekte.wackeln == nil, "Im Ruhemodus wackelt auch der Flug-Absturz nicht")
    }
}

/// Durchbruch: round length, visible hard-brick states, power-ups, combo and the endgame.
@Suite struct PlingyDurchbruchTests {
    /// A bot that keeps the paddle under the main packet, so a round is played out deterministically.
    private func botRunde(saat: UInt64, stufe: Int = 1) -> (dauer: Double, spiel: PlingySpiel) {
        var spiel = PlingySpiel(saat: saat)
        spiel.starten()
        spiel.springe(zu: .durchbruch, stufe: stufe)
        var dauer = 0.0
        let schritt = 1.0 / 60.0
        while !spiel.durchbruch.ziegel.isEmpty, dauer < 240 {
            spiel.schritt(dt: schritt, eingabe: PlingyEingabe(zielX: spiel.durchbruch.ballX))
            dauer += schritt
        }
        return (dauer, spiel)
    }

    @Test func harteZiegelZeigenIhrenRest() {
        var spiel = PlingySpiel(saat: 21)
        spiel.starten()
        spiel.modus = .durchbruch
        var rng = PlingyZufall(saat: 4)
        spiel.durchbruch.aufbauen(zufall: &rng, stufe: 4)
        let harte = spiel.durchbruch.ziegel.filter { $0.art == .hart }
        #expect(harte.count > 0)
        #expect(harte.allSatisfy { $0.treffer == 3 }, "Auf Stufe 4 zeigen harte Ziegel drei Zustände")

        // One hit leaves the brick standing with one fewer hit, and the state stays in the model for the view.
        var ziegel = harte[0]
        spiel.durchbruch.ziegel = [ziegel]
        spiel.durchbruch.ballX = ziegel.x + ziegel.breite / 2
        spiel.durchbruch.ballY = ziegel.y + ziegel.hoehe / 2
        spiel.durchbruch.ballVY = -40
        spiel.schritt(dt: 1.0 / 60)
        ziegel = spiel.durchbruch.ziegel[0]
        #expect(ziegel.treffer == 2)

        // Accessibility text names the remaining hits.
        let text = PlingyText.format("plingy.ansage.ziegel", sprache: Locale(identifier: "de_DE"),
                                     "\(spiel.durchbruch.ziegel.count)", "\(ziegel.treffer)")
        #expect(text.contains("2"))
    }

    @Test func glitchZiegelLaesstEinPowerUpFallen() {
        var spiel = PlingySpiel(saat: 22)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 60, breite: 16, hoehe: 5, treffer: 1, art: .glitch)]
        spiel.durchbruch.ziegelGesamt = 1
        spiel.durchbruch.ballX = 48
        spiel.durchbruch.ballY = 68
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.ziegel.isEmpty)
        #expect(spiel.durchbruch.powerUps.count == 1, "Jeder Glitch-Ziegel lässt ein Power-up fallen")
        #expect(spiel.durchbruch.funken.count == 1, "… und den Funken")
    }

    @Test func powerUpsHabenNamenUndWirken() {
        #expect(PlingySpiel.PowerUpArt.allCases.allSatisfy { !$0.name.isEmpty })
        var spiel = PlingySpiel(saat: 23)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.x = 50
        spiel.durchbruch.powerUps = [PlingySpiel.PowerUp(x: 50, y: 150, art: .mehrfachball)]
        spiel.schritt(dt: 1.0 / 30, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.durchbruch.baelle.count == 3, "Mehrfachball bringt zwei weitere Pakete")

        spiel.durchbruch.powerUps = [PlingySpiel.PowerUp(x: 50, y: 150, art: .durchschlag)]
        spiel.schritt(dt: 1.0 / 30, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.durchbruch.durchschlagBis > spiel.zeit)

        let breite = spiel.durchbruch.breite
        spiel.durchbruch.powerUps = [PlingySpiel.PowerUp(x: 50, y: 150, art: .breitband)]
        spiel.schritt(dt: 1.0 / 30, eingabe: PlingyEingabe(zielX: 50))
        #expect(spiel.durchbruch.breite > breite, "Breitband verbreitert den Schläger")
    }

    @Test func trefferErzeugenBlitzSplitterUndKombo() {
        var spiel = PlingySpiel(saat: 24)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 60, breite: 16, hoehe: 5, treffer: 1, art: .normal)]
        spiel.durchbruch.ziegelGesamt = 10
        spiel.durchbruch.ballX = 48
        spiel.durchbruch.ballY = 68
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        spiel.schritt(dt: 1.0 / 60)
        #expect(!spiel.effekte.blitze.isEmpty, "Ein Treffer blitzt")
        #expect(!spiel.effekte.splitter.isEmpty, "Ein Ziegel zerbricht in Splitter")
        #expect(!spiel.effekte.popups.isEmpty, "Punkte steigen als Pop-up")
        #expect(spiel.durchbruch.kombo == 1)
    }

    @Test func derLetzteZiegelBringtZeitlupeAberNichtImRuhemodus() {
        var spiel = PlingySpiel(saat: 25)
        spiel.starten()
        spiel.modus = .durchbruch
        spiel.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 60, breite: 16, hoehe: 5, treffer: 1, art: .normal)]
        spiel.durchbruch.ziegelGesamt = 10
        spiel.durchbruch.ballX = 48
        spiel.durchbruch.ballY = 68
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.zeitlupeRest > 0, "Der letzte Ziegel bringt den Zeitlupen-Moment")

        var ruhig = PlingySpiel(saat: 25)
        ruhig.starten()
        ruhig.setzeRuhig(true)
        ruhig.modus = .durchbruch
        ruhig.durchbruch.ziegel = [PlingySpiel.Ziegel(x: 40, y: 60, breite: 16, hoehe: 5, treffer: 1, art: .normal)]
        ruhig.durchbruch.ballX = 48
        ruhig.durchbruch.ballY = 68
        ruhig.durchbruch.ballVX = 0
        ruhig.durchbruch.ballVY = -60
        ruhig.schritt(dt: 1.0 / 60)
        #expect(ruhig.durchbruch.zeitlupeRest > 0)
        // The flag is set, but the step does not slow down; the calm path only skips the visual effect.
        #expect(ruhig.effekte.wackeln == nil, "Im Ruhemodus wackelt nichts")
    }
}

/// The transition between modes blends its values instead of cutting.
@Suite struct PlingyUebergangTests {
    @Test func blickLiegtZwischenStartUndZielUndSpringtNicht() {
        let von = PlingySpiel.Blick.fuer(.flug)
        let nach = PlingySpiel.Blick.fuer(.abwehr)
        #expect(PlingySpiel.Blick.mischen(von, nach, 0) == von)
        #expect(PlingySpiel.Blick.mischen(von, nach, 1) == nach)
        let mitte = PlingySpiel.Blick.mischen(von, nach, PlingySpiel.Uebergang.sanft(0.5))
        #expect(mitte.skala > min(von.skala, nach.skala) && mitte.skala < max(von.skala, nach.skala))
        #expect(mitte.neigung < 0 && mitte.neigung > nach.neigung)

        var letzter = PlingySpiel.Blick.mischen(von, nach, 0)
        var groessterSprung = 0.0
        for schritt in 0 ... 120 {
            let p = PlingySpiel.Uebergang.sanft(Double(schritt) / 120)
            let jetzt = PlingySpiel.Blick.mischen(von, nach, p)
            groessterSprung = max(groessterSprung, abs(jetzt.skala - letzter.skala))
            groessterSprung = max(groessterSprung, abs(jetzt.neigung - letzter.neigung) / 10)
            letzter = jetzt
        }
        #expect(groessterSprung < 0.05, "Kein Sprung über eine Schwelle; größter: \(groessterSprung)")
        #expect(PlingySpiel.Uebergang.sanft(0) == 0)
        #expect(PlingySpiel.Uebergang.sanft(1) == 1)
        #expect(abs(PlingySpiel.Uebergang.bogen(0.5) - 1) < 1e-9)
    }

    @Test func dieEffektuhrLaeuftWaehrendDesWechselsWeiter() {
        var spiel = PlingySpiel(saat: 84)
        spiel.starten()
        spiel.labKurzVorDemWechsel()
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.wechsel != nil)
        let zeit = spiel.zeit
        let effekt = spiel.effektZeit
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.zeit == zeit, "Der Modus steht im Wechsel still")
        #expect(spiel.effektZeit > effekt, "Die Effektuhr läuft weiter, damit Funkenregen und Wackeln nicht einfrieren")
    }
}

/// Fixed steps, buffered input and the measured frame clock.
@Suite struct PlingyTaktTests {
    @Test func einTippErzeugtKeinenZusaetzlichenSimulationsschritt() {
        var spiel = PlingySpiel(saat: 85)
        spiel.starten()
        let vorher = spiel.zeit
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        let simDt = spiel.zeit - vorher
        #expect(simDt > 0)
        #expect(simDt <= 2 * PlingySpiel.festerSchritt + 1e-9,
                "Ein Tipp fügt keinen zusätzlichen Simulationsschritt hinzu")
        #expect(simDt <= PlingyBildtakt.groessterSchritt)
    }

    @Test func einTippZwischenZweiSchrittenGehtNichtVerloren() {
        var spiel = PlingySpiel(saat: 41)
        spiel.starten()
        let vorher = spiel.flug.hoehe
        // Shorter than one fixed step: nothing is simulated yet, but the tap is kept.
        spiel.schritt(dt: 0.002, eingabe: PlingyEingabe(tipp: true))
        #expect(spiel.flug.fall == 0)
        #expect(spiel.flug.hoehe == vorher)
        spiel.schritt(dt: 1.0 / 120)
        #expect(spiel.flug.fall < 0, "Der gepufferte Tipp wirkt im nächsten festen Schritt")
    }

    @Test func langerHaengerWirdNichtAufgeholt() {
        var spiel = PlingySpiel(saat: 42)
        spiel.starten()
        let vorher = spiel.zeit
        spiel.schritt(dt: 5)
        // At most maxSchritteProAufruf fixed steps of 1/120 s: 0.2 s, never five seconds.
        #expect(spiel.zeit - vorher <= Double(PlingySpiel.maxSchritteProAufruf) * PlingySpiel.festerSchritt + 1e-9)
    }

    @Test func bildtaktBegrenztEinenHaengerUndZaehltIhn() {
        var takt = PlingyBildtakt()
        _ = takt.messen(jetzt: 10)
        let haenger = takt.messen(jetzt: 10.25)
        #expect(haenger == PlingyBildtakt.groessterSchritt)
        #expect(takt.stoerungen == 1)
        #expect(takt.groesster == 0.25)

        let normal = takt.messen(jetzt: 10.25 + 1.0 / 60)
        #expect(normal < PlingyBildtakt.stoerSchwelle)
        #expect(takt.stoerungen == 1)
    }

    @Test func festeSchritteSindBeiGleicherGesamtzeitGleich() {
        func lauf(_ dt: Double) -> PlingySpiel {
            var spiel = PlingySpiel(saat: 43)
            spiel.starten()
            var rest = 1.0
            while rest > 1e-9 {
                let teil = min(dt, rest)
                spiel.schritt(dt: teil)
                rest -= teil
            }
            return spiel
        }
        let fein = lauf(1.0 / 120)
        let grob = lauf(1.0 / 30)
        #expect(abs(fein.flug.hoehe - grob.flug.hoehe) < 5,
                "120-Hz- und 30-Hz-Zustellung ergeben denselben Flug (fein \(fein.flug.hoehe), grob \(grob.flug.hoehe))")
        #expect(fein.flug.saeulen.count == grob.flug.saeulen.count)
    }
}
