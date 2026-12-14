import Foundation

extension PlingyGewoelbe {
    // MARK: Fundstücke und Tür

    mutating func fundeSchritt() {
        guard raeume.indices.contains(raum) else { return }
        var aktuell = raeume[raum]
        var genommen: [Fund] = []
        aktuell.funde.removeAll { gegenstand in
            guard hypot(gegenstand.x - spieler.x, gegenstand.y - spieler.y) <= Self.fundRadius else { return false }
            genommen.append(gegenstand.fund)
            return true
        }
        raeume[raum] = aktuell
        for fund in genommen { aufnehmen(fund) }
    }

    /// Nimmt eine Waffe oder eine Stärkung auf. Eine neue Waffe rüstet nicht mehr sofort aus: sie fragt „NEHMEN“ oder
    /// „BEHALTEN“ (Konzept D.1) und hält den Lauf bis zur Antwort an. Stärkungen stapeln sich bis zur Obergrenze.
    public mutating func aufnehmen(_ fund: Fund) {
        switch fund {
        case let .waffe(neue):
            if neue != waffe, !waffen.contains(neue), waffenwahl == nil { waffenwahl = neue }
        case let .staerkung(staerkung):
            let neu = min(Self.staerkeMax, staerke(staerkung) + 1)
            staerkungen[staerkung] = neu
            if staerkung == .leben {
                // Never below what the run brought in (A7): the strengthening adds one on top. It raises only the
                // highest life and heals nothing (Konzept B.2, X1); the run's life limit (#25) holds here too.
                maxLeben = min(PlingyDurchlauf.lebenGrenze,
                               max(maxLeben + 1, Self.lebenStart + neu + startLebenBonus))
            }
            if staerkung == .schild {
                // Die Schildstärkung wirkt je Raum: ein neues Stück schützt sofort auch im laufenden Raum.
                schilde = min(Self.staerkeMax, schilde + 1)
            }
        }
        belohnen(1)
    }

    /// „NEHMEN“ rüstet die gefundene Waffe aus und nimmt sie in den Durchlauf, „BEHALTEN“ lässt alles, wie es ist.
    public mutating func waehleWaffe(nehmen: Bool) {
        guard let neue = waffenwahl else { return }
        waffenwahl = nil
        guard nehmen else { return }
        if !waffen.contains(neue) { waffen.append(neue) }
        waffe = neue
        angriffBis = min(angriffBis, takt(neue))
    }

    mutating func tuerSchritt() {
        guard raeume.indices.contains(raum) else { return }
        var aktuell = raeume[raum]
        guard aktuell.geleert, var tuer = aktuell.tuer else {
            if aktuell.tuer?.offen == true {
                aktuell.tuer?.offen = false
                raeume[raum] = aktuell
            }
            return
        }
        if !tuer.offen {
            tuer.offen = true
            aktuell.tuer = tuer
            belohnen(Self.raumBonus)
            raeume[raum] = aktuell
            return
        }
        let mitte = tuer.mitte
        guard hypot(spieler.x - mitte.x, spieler.y - mitte.y) <= Self.tuerRadius else {
            raeume[raum] = aktuell
            return
        }
        // Was im Raum liegt, wird mitgenommen: Die Tür führt erst weiter, wenn der Boden leer ist. Sonst ließe der
        // Bot eine Waffe liegen, die er im gleichen Bild schon passiert hätte.
        guard aktuell.funde.isEmpty else {
            raeume[raum] = aktuell
            return
        }
        betrittNaechstenRaum()
    }

    mutating func betrittNaechstenRaum() {
        guard raum + 1 < raeume.count else { return }
        raum += 1
        raeume[raum].besucht = true
        spieler = Spieler()
        kugeln = []
        feindschuesse = []
        minen = []
        angriffBis = 0
        // Die Schildstärkung fängt je Raum einen Treffer ab (Konzept C.6).
        schilde = staerke(.schild)
        // Eine Ruhe heilt ein Leben, höchstens einmal je Durchgang und nur, wenn eines fehlt.
        if raeume[raum].typ == .ruhe, !ruheGeheilt, verlorenImLauf, leben < maxLeben {
            leben = min(maxLeben, leben + 1)
            ruheGeheilt = true
        }
        // Kurze Schonzeit beim Raumwechsel, damit niemand direkt im neuen Raum getroffen wird.
        unverwundbarBis = zeit + 0.6
    }

    /// Internal (not private) so the round-rule test can end a Gewölbe without playing it to the end.
    mutating func verletzen() {
        guard zustand == .laeuft, verwundbar else { return }
        // Die Schildstärkung fängt den Treffer ab, statt ein Leben zu kosten.
        if schilde > 0 {
            schilde -= 1
            unverwundbarBis = zeit + Self.unverwundbarDauer
            return
        }
        // „Reserve“ (Konzept D.2): der Treffer kostet den Durchlauf einen Herz-Splitter statt dieses Lebens.
        if rundenwerte.reserveFaengtAb() {
            unverwundbarBis = zeit + Self.unverwundbarDauer
            return
        }
        leben -= 1
        verlorenImLauf = true
        unverwundbarBis = zeit + Self.unverwundbarDauer
        if leben <= 0 {
            leben = 0
            ergebnis = .verloren
            zustand = .vorbei
        }
    }

    // MARK: Erzeugung des Gangs

    /// Vier Pfade über ein 3 × 3-Raster, auf denen jeder Schritt waagerecht oder senkrecht zum Nachbarn führt.
    static let karten: [[(Int, Int)]] = [
        [(0, 0), (1, 0), (2, 0), (2, 1), (1, 1), (0, 1), (0, 2), (1, 2), (2, 2)],
        [(0, 0), (0, 1), (0, 2), (1, 2), (1, 1), (1, 0), (2, 0), (2, 1), (2, 2)],
        [(0, 0), (0, 1), (1, 1), (1, 0), (2, 0), (2, 1), (2, 2), (1, 2), (0, 2)],
        [(0, 0), (1, 0), (1, 1), (0, 1), (0, 2), (1, 2), (2, 2), (2, 1), (2, 0)],
    ]

    /// Fünf oder sechs Räume liegen als Gang aneinander; die Tür eines Raums zeigt immer zur Lage des nächsten Raums.
    /// Ein Gang führt höchstens vier Waffen und je Kampfraum eine Stärkung.
    static func erzeugeRaeume(zufall: inout GewoelbeZufall, stufe: Int, kennung: inout Int) -> [Raum] {
        let faktor = stufenFaktor(stufe)
        // Fünf oder sechs Räume: Truhe und Ruhe nehmen keinen Kampf weg, sonst würde der Durchgang zu kurz (B.1).
        let anzahl = 5 + Int(zufall.naechste() % 2)
        var pfad = karten[Int(zufall.naechste() % UInt64(karten.count))]
        if zufall.doppel() < 0.5 { pfad.reverse() }
        let lagen = Array(pfad.prefix(anzahl))
        let typen = raumtypen(zufall: &zufall, anzahl: anzahl)
        var raeume: [Raum] = []
        for index in 0 ..< anzahl {
            let lage = lagen[index]
            let letzterRaum = index == anzahl - 1
            var raum = Raum(spalte: lage.0, reihe: lage.1,
                            tuer: letzterRaum ? nil : Tuer(seite: seite(von: lage, nach: lagen[index + 1])))
            raum.typ = typen[index]
            if letzterRaum {
                // Ab Stufe 6 wechselt der Hüter je Seed mit dem Schlund. Der Bossraum bleibt frei von Hindernissen:
                // Sprung und Stoß brauchen die ganze Fläche.
                let hueter = stufe >= hueterAbStufe && zufall.doppel() < 0.5
                raum.boss = neuerBoss(hueter ? .hueter : .schlund, faktor: faktor)
            } else {
                if index >= 1 {
                    raum.saeulen = erzeugeSaeulen(zufall: &zufall)
                    if stufe >= stachelAbStufe {
                        raum.stachelfelder = erzeugeStachelfelder(zufall: &zufall, saeulen: raum.saeulen)
                    }
                }
                // Truhe und Ruhe sind leer; dort wird nicht gekämpft (Konzept D.1).
                if raum.typ.hatKampf {
                    raum.gegner = erzeugeGegner(zufall: &zufall, stufe: stufe, raumIndex: index,
                                                saeulen: raum.saeulen, kennung: &kennung)
                }
                if raum.typ == .elite { verstaerkeEinenGegner(&raum) }
            }
            raeume.append(raum)
        }
        verteileFunde(&raeume, zufall: &zufall, stufe: stufe)
        return raeume
    }

    /// Die Typen eines Gangs: der erste Raum ist Kampf, höchstens einer Elite und genau einer Truhe oder Ruhe.
    static func raumtypen(zufall: inout GewoelbeZufall, anzahl: Int) -> [Raumtyp] {
        var typen = Array(repeating: Raumtyp.kampf, count: anzahl)
        let kandidaten = Array(1 ..< max(1, anzahl - 1))
        guard !kandidaten.isEmpty else { return typen }
        if zufall.doppel() < 0.55 {
            typen[kandidaten[Int(zufall.naechste() % UInt64(kandidaten.count))]] = .elite
        }
        let frei = kandidaten.filter { typen[$0] == .kampf }
        if !frei.isEmpty, zufall.doppel() < 0.75 {
            let ziel = frei[Int(zufall.naechste() % UInt64(frei.count))]
            typen[ziel] = zufall.doppel() < 0.5 ? .truhe : .ruhe
        }
        return typen
    }

    /// Der verstärkte Gegner eines Elite-Raums: doppeltes Leben und zwei Punkte mehr; er ist das Ziel des Raums.
    static func verstaerkeEinenGegner(_ raum: inout Raum) {
        guard !raum.gegner.isEmpty else { return }
        let index = raum.gegner.indices.max { raum.gegner[$0].maxLeben < raum.gegner[$1].maxLeben } ?? 0
        raum.gegner[index].leben *= 2
        raum.gegner[index].maxLeben *= 2
        raum.gegner[index].punkte += 2
    }

    static func seite(von lage: (Int, Int), nach ziel: (Int, Int)) -> Seite {
        if ziel.0 > lage.0 { return .ost }
        if ziel.0 < lage.0 { return .west }
        if ziel.1 > lage.1 { return .sued }
        return .nord
    }

    /// Das Budget eines Raums an Gefahr; jeder zweite Raum ist etwas voller. Es ist auf jeder Stufe gleich: die
    /// Arten kosten verschieden viel (`Gegnerart.kosten`), und mit der Stufe kommen teurere Arten dazu, die mehr
    /// aushalten und schneller sind. So springt die Zahl der Gegner zwischen zwei Stufen nicht (Konzept B.2), und
    /// ein Raum dauert auf Stufe 10 nicht doppelt so lang wie auf Stufe 1 (B.1).
    static func gegnerBudget(raumIndex: Int) -> Double {
        7 + 0.6 * Double(raumIndex % 2)
    }

    /// So viele Gegner stehen höchstens in einem frischen Raum.
    static let gegnerHoechstens = 9

    static func erzeugeGegner(zufall: inout GewoelbeZufall, stufe: Int, raumIndex: Int, saeulen: [Saeule],
                              kennung: inout Int) -> [Gegner] {
        let faktor = stufenFaktor(stufe)
        let bloecke = kaesten(saeulen)
        var budget = gegnerBudget(raumIndex: raumIndex)
        var anzahl: [Gegnerart: Int] = [:]
        var gegner: [Gegner] = []
        while gegner.count < gegnerHoechstens {
            let waehlbar = Gegnerart.allCases.filter {
                stufe >= $0.abStufe && raumIndex >= $0.abRaum && anzahl[$0, default: 0] < $0.hoechstens
                    && ($0.kosten <= budget + 0.4 || gegner.count < 2)
            }
            guard !waehlbar.isEmpty else { break }
            let art = waehlbar[Int(zufall.naechste() % UInt64(waehlbar.count))]
            budget -= art.kosten
            anzahl[art, default: 0] += 1
            var x = 0.0
            var y = 0.0
            // Nicht im Startfeld in der Mitte: dort steht Plingy beim Betreten des Raums.
            repeat {
                x = Self.rand + 10 + (Self.raumBreite - 2 * Self.rand - 20) * zufall.doppel()
                y = Self.rand + 10 + (Self.raumHoehe - 2 * Self.rand - 20) * zufall.doppel()
            } while hypot(x - Self.raumBreite / 2, y - Self.raumHoehe / 2) < 30
            schiebeHeraus(x: &x, y: &y, halb: art.halbmesser + 1, aus: bloecke)
            gegner.append(neuerGegner(art, x: x, y: y, faktor: faktor, kennung: kennung,
                                      takt: 1.2 + 0.6 * zufall.doppel()))
            kennung += 1
        }
        return gegner
    }

    /// Mit dieser Wahrscheinlichkeit liegt in einem Gang eine Lebensstärkung. Sie heilt ein Leben; damit das Gewölbe
    /// nicht mehr Leben schenkt, als es kostet (Konzept B.2), ist sie selten und auf hohen Stufen etwas häufiger.
    static func lebensChance(stufe: Int) -> Double {
        min(0.34, 0.1 + 0.0225 * Double(max(1, stufe) - 1))
    }

    /// Jeder Gang führt bis zu vier Waffen mit und je Kampf- oder Elite-Raum eine Stärkung. Eine Truhe trägt zuerst
    /// eine Waffe; die Lebensstärkung bleibt selten (`lebensChance`), damit das Gewölbe nicht mehr Leben schenkt, als
    /// es kostet (Konzept B.2).
    static func verteileFunde(_ raeume: inout [Raum], zufall: inout GewoelbeZufall, stufe: Int) {
        let normale = raeume.indices.filter { !raeume[$0].istBossraum }
        guard !normale.isEmpty else { return }

        // Waffen: welche im Gang liegen, entscheidet der Seed und die Stufe; die Truhe bekommt zuerst eine.
        var pool = Waffe.allCases.filter { $0 != .stakkato && stufe >= $0.abStufe }
        if pool.count > 1 {
            for index in stride(from: pool.count - 1, to: 0, by: -1) {
                pool.swapAt(index, Int(zufall.naechste() % UInt64(index + 1)))
            }
        }
        // Der Bumerang liegt in jedem Gang: Er trifft den Boss auf Hin- und Rückweg, sonst würde der Bossraum mit
        // einer schwachen Waffe über 30 s dauern (G1-Ziel, Konzept B.1).
        if !pool.contains(.bumerang), !pool.isEmpty { pool[0] = .bumerang }
        var plaetze = normale.filter { raeume[$0].typ == .truhe }
        plaetze += normale.filter { raeume[$0].typ != .truhe }
        for (nummer, raumIndex) in plaetze.prefix(4).enumerated() where nummer < pool.count {
            raeume[raumIndex].funde.append(Gegenstand(fund: .waffe(pool[nummer]),
                                                      x: PlingyGewoelbe.rand + 14 + 16 * Double(nummer % 3),
                                                      y: PlingyGewoelbe.raumHoehe / 2))
        }

        // Stärkungen: eine je Kampf- oder Elite-Raum. Schaden, Tempo, Fernrohr und Taktgeber wechseln, das Schild
        // kommt ab Stufe 3 dazu; die Lebensstärkung nimmt keinen Platz im Wechsel ein.
        let staerkungsRaeume = normale.filter { raeume[$0].typ.hatKampf }
        var katalog: [Staerkung] = [.schaden, .tempo, .fernrohr, .taktgeber]
        if stufe >= Staerkung.schild.abStufe { katalog.append(.schild) }
        var rotation = 0
        // Eine Ruhe ist die Lebensquelle ihres Gangs: Dann liegt keine zusätzliche Lebensstärkung mehr, sonst
        // überschritte das Gewölbe die Lebensgrenze aus B.2.
        let hatRuhe = raeume.contains { $0.typ == .ruhe }
        let lebensRaum = !staerkungsRaeume.isEmpty && !hatRuhe
            && zufall.doppel() < lebensChance(stufe: stufe)
            ? staerkungsRaeume[Int(zufall.naechste() % UInt64(staerkungsRaeume.count))] : nil
        for (nummer, raumIndex) in staerkungsRaeume.enumerated() {
            let staerkung: Staerkung
            if raumIndex == lebensRaum {
                staerkung = .leben
            } else {
                staerkung = katalog[rotation % katalog.count]
                rotation += 1
            }
            raeume[raumIndex].funde.append(Gegenstand(fund: .staerkung(staerkung),
                                                      x: PlingyGewoelbe.raumBreite / 2 + 16 * Double(nummer % 3),
                                                      y: PlingyGewoelbe.raumHoehe / 2 + 18))
        }
        // Kein Fund liegt in einer Säule oder auf einem Stachelfeld: er rückt an dessen Rand.
        for raumIndex in normale {
            let hindernisse = kaesten(raeume[raumIndex].saeulen)
                + raeume[raumIndex].stachelfelder.map { Kasten(x: $0.x, y: $0.y, halb: stachelHalb) }
            for index in raeume[raumIndex].funde.indices {
                var fund = raeume[raumIndex].funde[index]
                schiebeHeraus(x: &fund.x, y: &fund.y, halb: 5, aus: hindernisse)
                raeume[raumIndex].funde[index] = fund
            }
        }
    }
}
