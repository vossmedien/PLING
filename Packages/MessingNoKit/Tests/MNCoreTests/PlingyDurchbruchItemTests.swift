import Foundation
import Testing
@testable import MNCore

/// B2: die fünf Items des Durchbruchs aus Konzept C.3, die Kombo-Punkte aus D.1 und das Balltempo aus B.2.
@Suite struct PlingyDurchbruchItemTests {
    typealias Durchbruch = PlingySpiel.Durchbruch

    static func leeresSpiel(stufe: Int = 1) -> PlingySpiel {
        var spiel = PlingyDurchbruchArtenTests.spiel(stufe: stufe)
        // Nur die Ziegel, die ein Test selbst setzt: die gesäte Wand würde mittreffen.
        spiel.durchbruch.ziegel = []
        spiel.durchbruch.bereit = false
        spiel.durchbruch.aufschlag = 0
        return spiel
    }

    // MARK: Laser — 6 s, 2 Schüsse je Tipp, Takt 0,35 s, je 1 Treffer

    @Test func laserSchiesstZweiSchuesseUndJederTrifftEinmal() {
        var spiel = Self.leeresSpiel()
        // Zwei Ziegel über dem Schläger in seiner Spalte: der erste Schuss bricht den unteren, der zweite den oberen.
        spiel.durchbruch.ziegel = [
            PlingyDurchbruchArtenTests.ziegel(1, x: 80, y: 60),
            PlingyDurchbruchArtenTests.ziegel(2, x: 80, y: 52),
        ]
        spiel.durchbruch.x = 85
        spiel.durchbruch.ballX = 10
        spiel.durchbruch.ballY = 120
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -40
        spiel.durchbruch.laserRest = Durchbruch.laserDauer
        #expect(PlingySpiel.PowerUpArt.laser.name.count > 0)
        #expect(PlingySpiel.Durchbruch.itemVerfuegbar(.laser, stufe: 1))

        // Der Tipp löst zwei Schüsse aus; der erste trifft sofort, der zweite nach 0,35 s.
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        #expect(!spiel.durchbruch.ziegel.contains { $0.id == 1 }, "Der erste Schuss bricht den unteren Ziegel")
        #expect(spiel.durchbruch.ziegel.contains { $0.id == 2 }, "Der obere steht noch")
        for _ in 0 ..< 30 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.ziegel.isEmpty, "Der zweite Schuss folgt im Takt 0,35 s")
        #expect(spiel.durchbruch.laserRest > 5 && spiel.durchbruch.laserRest <= Durchbruch.laserDauer)
    }

    /// Bricht ein Schuss die Wand auf vier Ziegel herunter, kommt der Kernziegel wie nach einem Treffer des Balls.
    /// Ohne das blieb er aus, und der Modus endete mit der leeren Wand.
    @Test func laserSchussAufVierZiegelRuftDenKernziegel() {
        var spiel = Self.leeresSpiel()
        spiel.durchbruch.ziegel = (0 ..< 4).map { PlingyDurchbruchArtenTests.ziegel($0, x: 8 + Double($0) * 12, y: 40) }
            + [PlingyDurchbruchArtenTests.ziegel(4, x: 80, y: 60)]
        #expect(spiel.durchbruch.kernFolgt)
        spiel.durchbruch.x = 85
        spiel.durchbruch.ballX = 10
        spiel.durchbruch.ballY = 120
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -40
        spiel.durchbruch.laserRest = Durchbruch.laserDauer
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        #expect(spiel.durchbruch.stehend == Durchbruch.kernAb, "Der Schuss bricht den fünften Ziegel")
        #expect(spiel.durchbruch.kern != nil, "Der Kernziegel erscheint")
    }

    // MARK: Fangnetz — wirft den Ball einmal vom Boden zurück

    @Test func fangnetzWirftDenBallEinmalZurueckUndIstDannWeg() {
        var spiel = Self.leeresSpiel()
        spiel.durchbruch.fangnetz = true
        spiel.durchbruch.x = 50
        spiel.durchbruch.ballX = 50
        // Knapp über dem Boden: ein Schritt mit 140 reicht über die Feldkante (180).
        spiel.durchbruch.ballY = 178.5
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 140
        let leben = spiel.leben
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.durchbruch.fangnetz == false, "Das Netz löst genau einmal aus")
        #expect(spiel.durchbruch.ballVY < 0, "Der Ball kommt vom Boden zurück")
        #expect(spiel.leben == leben, "Das Netz kostet kein Leben")
        #expect(!PlingySpiel.Durchbruch.itemVerfuegbar(.magnet, stufe: 1))

        // Ohne Netz ist derselbe Ball verloren.
        spiel.durchbruch.aufschlag = 0
        spiel.durchbruch.ballY = 178.5
        spiel.durchbruch.ballVY = 140
        spiel.schritt(dt: 1.0 / 60)
        #expect(spiel.leben == leben - 1, "Ohne Netz kostet der Ball ein Leben")
    }

    // MARK: Magnetschläger — 8 s, der Ball bleibt haften und startet auf Tipp

    @Test func magnetschlaegerHaeltDenBallBisZumTipp() {
        var spiel = Self.leeresSpiel(stufe: 3)
        spiel.durchbruch.ziegel = [PlingyDurchbruchArtenTests.ziegel(1, x: 6, y: 30)]
        spiel.durchbruch.magnetRest = Durchbruch.magnetDauer
        #expect(PlingySpiel.Durchbruch.itemVerfuegbar(.magnet, stufe: 3))
        #expect(Durchbruch.magnetDauer == 8)
        spiel.durchbruch.x = 50
        spiel.durchbruch.ballX = 50
        spiel.durchbruch.ballY = 150
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = 120
        for _ in 0 ..< 10 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.magnetHaelt, "Der Ball bleibt am Schläger haften")
        let ruheY = spiel.durchbruch.ballY
        for _ in 0 ..< 10 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.ballY == ruheY, "Er wartet auf den Tipp")
        spiel.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: true))
        for _ in 0 ..< 4 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.ballY < ruheY, "Der Tipp schlägt ihn ab")
    }

    // MARK: Glutball — 5 s, 2 Schaden je Treffer

    @Test func glutballZaehltJedenTrefferDoppelt() {
        var spiel = Self.leeresSpiel(stufe: 3)
        spiel.durchbruch.ziegel = [PlingyDurchbruchArtenTests.ziegel(1, x: 40, y: 46, art: .hart, treffer: 3)]
        spiel.durchbruch.glutRest = Durchbruch.glutDauer
        #expect(Durchbruch.glutSchaden == 2)
        #expect(Durchbruch.glutDauer == 5)
        #expect(PlingySpiel.Durchbruch.itemVerfuegbar(.glutball, stufe: 3))
        spiel.durchbruch.ballX = 45
        spiel.durchbruch.ballY = 56
        spiel.durchbruch.ballVX = 0
        spiel.durchbruch.ballVY = -60
        for _ in 0 ..< 12 where spiel.durchbruch.ballVY < 0 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.ziegel.first?.treffer == 1, "Drei Treffer minus zwei Schaden")
    }

    // MARK: Zeitlupe — 5 s, Tempo × 0,7

    @Test func zeitlupeBremstDenBallAufSiebzigProzent() {
        var spiel = Self.leeresSpiel(stufe: 4)
        #expect(PlingySpiel.Durchbruch.itemVerfuegbar(.zeitlupe, stufe: 4))
        #expect(!PlingySpiel.Durchbruch.itemVerfuegbar(.zeitlupe, stufe: 3))
        spiel.durchbruch.schlaegerKontakte = 0
        let offen = spiel.durchbruch.tempoFaktor
        spiel.durchbruch.bremseRest = Durchbruch.bremseDauer
        #expect(Durchbruch.bremseDauer == 5)
        let gebremst = spiel.durchbruch.tempoFaktor
        #expect(abs(gebremst - offen * Durchbruch.bremseFaktor) < 1e-9, "Tempo × 0,7")
        // Nach Ablauf der fünf Sekunden läuft der Ball wieder im eigenen Tempo.
        for _ in 0 ..< 400 { spiel.schritt(dt: 1.0 / 60) }
        #expect(spiel.durchbruch.bremseRest == 0)
        #expect(abs(spiel.durchbruch.tempoFaktor - offen) < 1e-9)
    }

    // MARK: Kombo-Punkte (D.1)

    @Test func komboHebtDenWertJeZiegelBisAufVier() {
        #expect(Durchbruch.ziegelPunkte(0) == 1)
        #expect(Durchbruch.ziegelPunkte(2) == 1)
        #expect(Durchbruch.ziegelPunkte(3) == 2)
        #expect(Durchbruch.ziegelPunkte(6) == 3)
        #expect(Durchbruch.ziegelPunkte(9) == 4)
        #expect(Durchbruch.ziegelPunkte(30) == 4)

        // Eine Sprengkette ohne Schlägerkontakt bringt nachweisbar mehr als ein Ziegel je Punkt.
        var spiel = PlingyDurchbruchArtenTests.spiel(stufe: 1)
        spiel.durchbruch.ziegel = [
            PlingyDurchbruchArtenTests.ziegel(1, x: 28, y: 46.6),
            PlingyDurchbruchArtenTests.ziegel(2, x: 40, y: 46.6, art: .spreng),
            PlingyDurchbruchArtenTests.ziegel(3, x: 52, y: 46.6),
            PlingyDurchbruchArtenTests.ziegel(4, x: 40, y: 40),
            PlingyDurchbruchArtenTests.ziegel(5, x: 28, y: 40),
            PlingyDurchbruchArtenTests.ziegel(6, x: 52, y: 40),
        ]
        let vorher = spiel.punkte
        PlingyDurchbruchArtenTests.schiessen(&spiel, auf: spiel.durchbruch.ziegel[1])
        #expect(spiel.durchbruch.ziegel.isEmpty, "Die Kette bricht alle sechs Ziegel")
        #expect(spiel.punkte - vorher > 6, "Die Kombo zahlt mehr als einen Punkt je Ziegel")
    }

    // MARK: Balltempo (D.1/B.2)

    @Test func ballWirdJeKontaktDreimalProzentSchneller() {
        var spiel = Self.leeresSpiel()
        spiel.durchbruch.schlaegerKontakte = 0
        let start = spiel.durchbruch.tempoFaktor
        spiel.durchbruch.schlaegerKontakte = 1
        #expect(abs(spiel.durchbruch.tempoFaktor - start * 1.03) < 1e-9, "+3 % je Kontakt")
        spiel.durchbruch.schlaegerKontakte = 100
        #expect(abs(spiel.durchbruch.tempoFaktor - start * 1.4) < 1e-9, "Deckel +40 %")
        PlingyDurchbruchRegeln.nachLebensverlust(&spiel)
        #expect(spiel.durchbruch.schlaegerKontakte == 0, "Ein Lebensverlust setzt das Tempo zurück")
        #expect(abs(spiel.durchbruch.tempoFaktor - start) < 1e-9)
    }

    // MARK: HUD (U5)

    @Test func wirkzeitenUndFangnetzStehenImHud() {
        var spiel = Self.leeresSpiel(stufe: 4)
        spiel.durchbruch.laserRest = Durchbruch.laserDauer
        spiel.durchbruch.bremseRest = Durchbruch.bremseDauer
        spiel.durchbruch.fangnetz = true
        let inhalt = PlingyDurchbruchRegeln.hudInhalt(spiel)
        #expect(inhalt.wirkzeiten.contains { $0.kurz == "LS" })
        #expect(inhalt.wirkzeiten.contains { $0.kurz == "ZL" })
        #expect(inhalt.gaben.contains { $0.kurz == "FN" }, "Das gehaltene Fangnetz steht in der Gabenleiste")
    }
}
