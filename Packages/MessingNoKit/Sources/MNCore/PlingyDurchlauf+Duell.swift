import Foundation

extension PlingyDurchlauf {
    // MARK: Duell

    /// Bestätigt das Deck des Durchlaufs (oder das empfohlene) und beginnt das Duell.
    @discardableResult
    public mutating func duellStarten() -> Bool {
        guard zustand == .laeuft, var laufend = duell, laufend.phase == .deckwahl else { return false }
        let start = deck.isEmpty ? laufend.empfohlenesDeck : deck
        guard laufend.starten(mit: start, sterne: sterne.verdient) else { return false }
        duell = laufend
        return true
    }

    @discardableResult
    public mutating func duellKarteSpielen(_ kartenIndex: Int) -> Bool {
        guard zustand == .laeuft, let vorher = duell, vorher.regelkarte == false else { return false }
        var laufend = vorher
        // Eine AKTION (Überspannung) bleibt nicht liegen: erst das Ziel tippen, dann trifft sie.
        if laufend.hand(.spieler).indices.contains(kartenIndex),
           laufend.hand(.spieler)[kartenIndex].art.schluesselwort == .aktion {
            let gewaehlt = laufend.aktionWaehlen(kartenIndex)
            duell = laufend
            if gewaehlt { duellRueckmeldung(vorher, laufend) }
            return gewaehlt
        }
        guard laufend.spielen(kartenIndex) else { return false }
        laufend.fuehrungWeiter(nach: .gespielt)
        duell = laufend
        duellRueckmeldung(vorher, laufend)
        if laufend.istVorbei { duellAbschliessen() }
        return true
    }

    /// Führt die gewählte AKTION auf das getippte Ziel aus (C.5).
    @discardableResult
    public mutating func duellAktionZielen(_ ziel: PlingyDuell.Angriffsziel) -> Bool {
        guard zustand == .laeuft, let vorher = duell, vorher.regelkarte == false, vorher.aktion != nil
        else { return false }
        var laufend = vorher
        guard laufend.aktionAusfuehren(ziel) else { return false }
        laufend.fuehrungWeiter(nach: .gespielt)
        if laufend.phase == .belohnung { laufend = belohnungErweitern(laufend) }
        duell = laufend
        duellRueckmeldung(vorher, laufend)
        if laufend.istVorbei { duellAbschliessen() }
        return true
    }

    /// Ein Handangriff einer eigenen Feldkarte auf eine Gegnerkarte oder den Gegnerhelden.
    @discardableResult
    public mutating func duellAngreifen(_ feldIndex: Int, ziel: PlingyDuell.Angriffsziel) -> Bool {
        guard zustand == .laeuft, let vorher = duell, vorher.regelkarte == false else { return false }
        var laufend = vorher
        guard laufend.angreifen(feldIndex, ziel: ziel) else { return false }
        laufend.fuehrungWeiter(nach: ziel == .held ? .angriffAufHeld : .angriffAufKarte)
        if laufend.phase == .belohnung { laufend = belohnungErweitern(laufend) }
        duell = laufend
        duellRueckmeldung(vorher, laufend)
        if laufend.istVorbei { duellAbschliessen() }
        return true
    }

    /// Die Effektschicht des Duells: jede Aktion und jeder Schritt eines Zugendes bekommt Blitz, Zahl, Ton
    /// (`PlingyEffektSchicht.duell`), immer zwischen zwei sichtbaren Ständen.
    private mutating func duellRueckmeldung(_ vorher: PlingyDuell, _ nachher: PlingyDuell) {
        var zufall = PlingyZufall(saat: saat ^ UInt64(effektZeit * 1000) ^ 0xD0E1)
        ereignisse += PlingyEffektSchicht.duell(vorher: vorher.anzeige, nachher: nachher.anzeige, effekte: &effekte,
                                                zufall: &zufall, ruhig: ruhig)
    }

    /// Beendet den Zug des Spielers. Das Ergebnis steht sofort fest; der Tisch zeigt es in Schritten von
    /// `PlingyDuell.schrittDauer` (R3), die `duellAbspielen` weiterschaltet. Gewinn oder Verlust zählen erst, wenn
    /// der letzte Schritt zu sehen war.
    public mutating func duellZugBeenden() {
        guard zustand == .laeuft, let vorher = duell, vorher.phase == .laeuft, vorher.amZug == .spieler,
              !vorher.spieltAb, !vorher.regelkarte else { return }
        var schritte = vorher.zugSchritte()
        guard var laufend = schritte.popLast() else { return }
        if laufend.phase == .belohnung { laufend = belohnungErweitern(laufend) }
        laufend.fuehrung = vorher.fuehrung
        laufend.fuehrungWeiter(nach: .zugBeendet)
        laufend.abspiel = schritte
        laufend.abspielZeit = 0
        duell = laufend
        duellRueckmeldung(vorher, laufend)
        if !laufend.spieltAb, laufend.istVorbei { duellAbschliessen() }
    }

    /// Zeigt den nächsten Schritt eines Zugendes, sobald der laufende `PlingyDuell.schrittDauer` stand; ein Tipp
    /// springt ans Ende. Ein Duell, das im Hintergrund schon entschieden ist, schließt danach ab.
    mutating func duellAbspielen(dt: Double, tipp: Bool) {
        guard var laufend = duell else { return }
        laufend.fuehrungTakt(dt: dt, tipp: tipp && !laufend.spieltAb)
        if laufend.spieltAb {
            let vorher = laufend
            if tipp {
                laufend.abspiel = []
            } else {
                laufend.abspielZeit += dt
                if laufend.abspielZeit >= PlingyDuell.schrittDauer {
                    laufend.abspielZeit = 0
                    laufend.abspiel.removeFirst()
                }
            }
            duell = laufend
            if laufend.abspiel.count != vorher.abspiel.count { duellRueckmeldung(vorher, laufend) }
        } else {
            duell = laufend
        }
        duellHerzAbrechnen()
        if !laufend.spieltAb, laufend.istVorbei { duellAbschliessen() }
    }

    /// Ein Tipp während des Zugendes: der Tisch springt zum Ergebnis.
    public mutating func duellAbspielenUeberspringen() {
        guard zustand == .laeuft, duell?.spieltAb == true else { return }
        duellAbspielen(dt: 0, tipp: true)
    }

    // MARK: Regelkarte und geführter erster Zug

    /// Beim ersten Duell eines Geräts (die Ansicht prüft den Schlüssel `PlingyDuell.gefuehrtSchluessel`): Regelkarte
    /// auf, danach der geführte erste Zug. Nur am Anfang eines Duells; sonst geschieht nichts.
    @discardableResult
    public mutating func duellEinfuehrungStarten() -> Bool {
        guard zustand == .laeuft, var laufend = duell, laufend.kannEingefuehrtWerden else { return false }
        laufend.einfuehrungStarten()
        duell = laufend
        return true
    }

    /// Öffnet oder schließt die Regelkarte („?“ und „LOS“).
    public mutating func duellRegelkarte(_ offen: Bool) {
        guard zustand == .laeuft, var laufend = duell, laufend.phase == .laeuft else { return }
        laufend.regelkarte = offen
        duell = laufend
    }

    /// „ÜBERSPRINGEN“: die Führung endet sofort, auch die Regelkarte schließt.
    public mutating func duellFuehrungBeenden() {
        guard zustand == .laeuft, var laufend = duell else { return }
        laufend.fuehrung = nil
        laufend.regelkarte = false
        duell = laufend
    }

    @discardableResult
    public mutating func duellBelohnungWaehlen(_ kartenIndex: Int) -> Bool {
        guard zustand == .laeuft, var laufend = duell, !laufend.spieltAb, laufend.belohnungWaehlen(kartenIndex)
        else { return false }
        duell = laufend
        if laufend.istVorbei { duellAbschliessen() }
        return true
    }

    /// Die Sternstufe „Karten-Auswahl“ legt eine oder zwei Karten mehr zur Wahl.
    private func belohnungErweitern(_ laufend: PlingyDuell) -> PlingyDuell {
        var erweitert = laufend
        let ziel = min(erweitert.angebot.count, sterne.kartenAuswahl)
        var offen = erweitert.angebot.filter { !erweitert.belohnung.contains($0) }
        while erweitert.belohnung.count < ziel, !offen.isEmpty {
            erweitert.belohnung.append(offen.removeFirst())
        }
        return erweitert
    }

    /// Ein Zug der Duell-KI für den Bot: Deck bestätigen, spielen, Belohnung nehmen, abschließen.
    public mutating func duellBotZug() {
        // While a turn end is shown, the bot waits like a player: nothing is chosen or settled before it is seen.
        guard zustand == .laeuft, let vorher = duell, !vorher.spieltAb else { return }
        var laufend = vorher
        switch laufend.phase {
        case .deckwahl:
            if !laufend.starten(mit: deck.isEmpty ? laufend.empfohlenesDeck : deck, sterne: sterne.verdient) {
                // Kein gültiges Deck: das Duell endet als verloren, statt den Durchlauf anzuhalten.
                laufend = PlingyDuell(saat: saat, stufe: duellStufe, boss: istBossRunde)
                _ = laufend.starten(sterne: sterne.verdient)
            }
        case .laeuft:
            if laufend.amZug == .spieler { PlingyDuellBot.zug(&laufend) }
        case .belohnung:
            laufend = belohnungErweitern(laufend)
            _ = laufend.belohnungWaehlen(0)
        case .vorbei:
            break
        }
        duell = laufend
        duellRueckmeldung(vorher, laufend)
        if laufend.istVorbei { duellAbschliessen() }
    }

    /// Nur Labor und Belege: ein Duell mit diesem Deck in dieser Runde. Runde 3 ist ein Bossduell (Der Nullsender
    /// mit Sperrplatz, C.5).
    public mutating func laborDuell(deck neuesDeck: [PlingyDuell.Kartenart], runde neueRunde: Int = 1) {
        guard zustand == .laeuft, modus == .duell else { return }
        deck = neuesDeck
        runde = neueRunde
        duellAufbauen(saat: saat)
    }

    /// Nur Labor und Tests: ein Duell am Abgrund. Der Durchlauf hat ein Leben, der eigene Held einen Lebenspunkt und
    /// der Gegner ein angriffsbereites Bollwerk; das nächste Zugende kostet das letzte Leben und beendet den Lauf.
    /// `eigeneKarte` legt einen angriffsbereiten Funken aufs eigene Feld (für die Zielknöpfe; das Bollwerk schlägt
    /// dann zuerst ihn).
    public mutating func laborDuellAmAbgrund(punkte wert: Int, eigeneKarte: Bool = false) {
        laborSpringe(zu: .duell)
        leben = 1
        punkte = max(0, wert)
        _ = duellStarten()
        guard var laufend = duell else { return }
        laufend.spielerLeben = 1
        laufend.spielerFeld = eigeneKarte ? [PlingyDuell.Karte(id: 9_998, art: .funke)] : []
        laufend.kiFeld = [PlingyDuell.Karte(id: 9_999, art: .bollwerk)]
        duell = laufend
    }

    // MARK: Abschluss eines Modus

    /// Ein gewonnenes Duell führt weiter; ein verlorenes kostet ein Leben und beginnt neu (mit demselben Deck), und
    /// mit dem letzten Leben endet der Durchlauf.
    private mutating func duellAbschliessen() {
        duellHerzAbrechnen()
        guard zustand == .laeuft, let fertig = duell else { return }
        if fertig.ergebnis == .sieg {
            modusAbschliessen()
            return
        }
        deck = fertig.durchlaufwerte.deck
        // Ein Duell kostet höchstens ein Leben: Hat die Herzmarke es schon genommen, kostet die Niederlage keines mehr.
        if fertig.herzAbgerechnet != true { duellLebenVerlieren() }
        if leben == 0 {
            durchlaufBeenden()
            return
        }
        // A new deal for the retry: the same seed would repeat the lost duel card for card. The remaining lives
        // change with every loss, so the run stays deterministic without new state.
        modusStarten(saat: saat ^ (UInt64(leben) &* 0x9E37_79B9_7F4A_7C15))
        effekte.einblenden("plingy.einblendung.duellverloren", art: .niederlage, dauer: 1.6)
    }

    /// Ein Lebensverlust im Duell. „Reserve“ (Konzept D.2) zahlt ihn mit einem Herz-Splitter statt eines Lebens.
    private mutating func duellLebenVerlieren() {
        if reserveBereit {
            reserveVerbrauchen()
        } else {
            leben = max(0, leben - 1)
            modusVerloren += 1
            // Ton, Haptik und Ansage hängen an diesem Ereignis; zahlt die Reserve, meldet sie sich selbst.
            ereignisse.append(.leben)
        }
        rundeOhneVerlust = false
        if !ruhig { effekte.wackle(staerke: 1.2) }
    }

    /// Die Herzmarke (Konzept B.2): Sobald das gezeigte Heldenleben auf oder unter die Marke gefallen ist, kostet das
    /// einmal je Duell ein Leben des Durchlaufs, und mit dem letzten Leben endet er. Gezählt wird am gezeigten Stand,
    /// damit das Leben mit dem Treffer geht, den man sieht, und nicht schon beim Zugende davor.
    mutating func duellHerzAbrechnen() {
        guard zustand == .laeuft, modus == .duell, let laufend = duell, laufend.herzAbgerechnet != true,
              laufend.anzeige.herzGetroffen == true else { return }
        duell?.herzAbgerechnet = true
        let reserve = reserveBereit
        duellLebenVerlieren()
        if !reserve {
            effekte.einblenden("plingy.einblendung.herzmarke", art: .warnung, dauer: 1.6)
        }
        if leben == 0 { durchlaufBeenden() }
    }

    /// Ein Bossduell ist jede dritte Runde des Durchlaufs (C.5: Der Nullsender statt des normalen Gegners).
    var istBossRunde: Bool { runde % 3 == 0 }

    mutating func duellAufbauen(saat duellSaat: UInt64) {
        var neu = PlingyDuell(saat: duellSaat, stufe: duellStufe, boss: istBossRunde)
        var startDeck = deck.isEmpty ? neu.empfohlenesDeck : deck
        // Die Startkarte kommt auch dann dazu, wenn ihre Art schon im Deck liegt (Doppel ist erlaubt).
        if let karte = sterne.startkarte, startDeck.count < PlingyDuell.deckGrenze {
            startDeck.append(karte)
        }
        _ = neu.starten(mit: startDeck, sterne: sterne.verdient)
        duell = neu
    }
}

/// Das Duell als Modus im Durchlauf.
enum PlingyDuellRegeln: PlingyDurchlaufRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) { lauf.duellAufbauen(saat: saat) }

    /// Rundenbasiert: die Züge kommen über die Duell-Methoden. Die Zeit schaltet nur das Zugende in Schritten weiter
    /// und den letzten Schritt der Führung; ein Tipp überspringt beides.
    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.duellAbspielen(dt: dt, tipp: eingabe.tipp)
    }

    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let d = lauf.duell?.anzeige else { return 0 }
        let start = Double(max(1, PlingyDuell.stufenWerte(stufe: d.stufe).heldLeben))
        return 1 - Double(d.kiLeben) / start
    }

    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.duell else { return false }
        let gewonnen = fertig.ergebnis == .sieg
        if gewonnen { lauf.punkte += 60; lauf.sterne.verdienen(1) }
        lauf.deck = fertig.durchlaufwerte.deck
        return gewonnen
    }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) {}

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { nil }

    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.duell?.spielerLeben ?? 0 }

    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt { lauf.duell?.hudInhalt ?? .leer }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        if let duell = lauf.duell?.anzeige {
            return PlingyDuellText.format("plingy.duell.zug.wert", "\(duell.zug)")
        }
        return PlingyRundeText.fortschrittOhneModus(lauf)
    }
}
