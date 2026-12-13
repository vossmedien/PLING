import Foundation

/// Die Bot-Strategie des Gewölbes. Sie bleibt in Bewegung: in einem Raum im Uhrzeigersinn um die Raummitte, mit
/// Abstand zu allem, was nah ist, im Bossraum auf einer geschlossenen Bahn um den Boss. Wer läuft, den verfehlt ein
/// gezielter Schuss von selbst; so hängt der Bot nicht an jeder einzelnen Reaktion. Jeden Schritt prüft er vorher
/// (`Vorausblick`): Schüsse, Landeschatten, den Stoß des Hüters, Minen und scharfe Stachelfelder sieht er eine
/// Sekunde kommen und nimmt sonst eine andere Richtung. Wege führen um Säulen herum (`PlingyGewoelbe.wegpunkt`).
/// In einem leeren Raum sammelt er die Fundstücke ein und geht zur Tür. Der Bot merkt sich nichts: jede Eingabe
/// folgt allein aus dem Spielstand. Er ist der Beleg dafür, dass die Stufenkurve machbar bleibt.
public nonisolated enum PlingyGewoelbeBot {
    private typealias Kasten = PlingyGewoelbe.Kasten
    private typealias Punkt = (x: Double, y: Double)

    /// Der Halbmesser des Rings, auf dem der Bot um die Raummitte läuft.
    private static let ring = 40.0
    /// So weit vor sich setzt er sein Ziel.
    private static let schrittweite = 30.0
    /// Die beiden Bögen um einen Boss (beide in Feuerreichweite), ihr Abstand zur Mauer und ihre Auflösung.
    private static let bahnInnen = 48.0
    private static let bahnAussen = 56.0
    private static let bahnRand = 9.0
    private static let bahnTeile = 48
    /// Die Ausweichrichtungen (Winkel zur Wunschrichtung in Grad, Weite): erst weite Schritte nah an der
    /// Wunschrichtung, dann kurze (zwischen zwei Geschossen hindurch), zuletzt stehen bleiben.
    private static let ausweichen: [(Double, Double)] = {
        let winkel = [30.0, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180]
        return winkel.map { ($0, 28.0) } + ([0.0] + winkel).map { ($0, 11.0) } + [(0, 0)]
    }()

    /// Der Gewölbe-Bot antwortet auf eine gefundene Waffe: Er nimmt sie, wenn sie mehr Schaden je Sekunde
    /// verspricht als die getragene, sonst behält er seine Waffe.

    public static func eingabe(fuer spiel: PlingyGewoelbe) -> GewoelbeEingabe {
        guard spiel.zustand == .laeuft, let raum = spiel.aktuellerRaum else { return GewoelbeEingabe() }
        let sp = spiel.spieler
        let bloecke = PlingyGewoelbe.kaesten(raum.saeulen)
        // Wo der Bot nicht hingeht: Säulen, Stachelfelder und Minen. Ein Stachelfeld und eine Mine treffen erst,
        // wenn Plingys Mitte darin steht; ihr Kasten ist deshalb um Plingys halbe Breite kleiner (plus eine Einheit
        // Abstand), damit der Weg zwischen Feld und Säule frei bleibt.
        let mitte = 1 - PlingyGewoelbe.spielerHalb
        let gesperrt = bloecke
            + raum.stachelfelder.map { Kasten(x: $0.x, y: $0.y, halb: PlingyGewoelbe.stachelHalb + mitte) }
            + spiel.minen.map { Kasten(x: $0.x, y: $0.y, halb: PlingyGewoelbe.minenRadius + mitte) }

        let wunsch = wunschziel(spiel, raum, bloecke: bloecke)
        let erster = weg(von: sp, nach: wunsch, gesperrt: gesperrt)
        let blick = Vorausblick(spiel: spiel, raum: raum, bloecke: bloecke)
        guard let ersteZeit = blick.ersterTreffer(nach: erster) else {
            return GewoelbeEingabe(zielX: erster.x, zielY: erster.y)
        }

        // Der Wunschweg führt in einen Treffer: die nächstliegende Richtung nehmen, die frei bleibt; sonst die, auf
        // der der Treffer am spätesten kommt.
        var basisX = erster.x - sp.x
        var basisY = erster.y - sp.y
        let laenge = hypot(basisX, basisY)
        if laenge > 0.5 {
            basisX /= laenge
            basisY /= laenge
        } else {
            basisX = 1
            basisY = 0
        }
        var bester = erster
        var besteZeit = ersteZeit
        for (grad, weit) in ausweichen {
            let winkel = grad * .pi / 180
            let kandidat: Punkt = (
                begrenzt(sp.x + (basisX * cos(winkel) - basisY * sin(winkel)) * weit, PlingyGewoelbe.raumBreite,
                         rand: 8),
                begrenzt(sp.y + (basisX * sin(winkel) + basisY * cos(winkel)) * weit, PlingyGewoelbe.raumHoehe,
                         rand: 8))
            guard let zeit = blick.ersterTreffer(nach: kandidat) else {
                return GewoelbeEingabe(zielX: kandidat.x, zielY: kandidat.y)
            }
            if zeit > besteZeit {
                besteZeit = zeit
                bester = kandidat
            }
        }
        return GewoelbeEingabe(zielX: bester.x, zielY: bester.y)
    }

    // MARK: Wohin

    /// Wohin der Bot ohne Gefahr im Weg will: in einem leeren Raum zum nächsten Fund und dann zur Tür, im Kampf auf
    /// dem Ring um die Raummitte weiter, von allem Nahen weg und in Feuerreichweite des nächsten Ziels.
    private static func wunschziel(_ spiel: PlingyGewoelbe, _ raum: PlingyGewoelbe.Raum, bloecke: [Kasten]) -> Punkt {
        let sp = spiel.spieler
        if raum.geleert {
            if let fund = naechsterFund(raum, nahe: sp) { return fund }
            if let tuer = raum.tuer { return tuer.mitte }
        }
        if let boss = raum.boss { return umkreisen(boss, sp) }

        // Gefahrendruck: von jedem Gegner weg, dazu von der Wand weg.
        let gefahren = gefahrenListe(raum)
        var x = 0.0
        var y = 0.0
        for gefahr in gefahren {
            let dx = sp.x - gefahr.x
            let dy = sp.y - gefahr.y
            let abstand = max(0.001, hypot(dx, dy))
            guard abstand < gefahr.weite else { continue }
            let gewicht = (gefahr.weite - abstand) / gefahr.weite * gefahr.gewicht
            x += dx / abstand * gewicht
            y += dy / abstand * gewicht
        }
        let druck = hypot(x, y)
        let wand = 20.0
        if sp.x < wand { x += (wand - sp.x) / wand }
        if sp.x > PlingyGewoelbe.raumBreite - wand { x -= (sp.x - (PlingyGewoelbe.raumBreite - wand)) / wand }
        if sp.y < wand { y += (wand - sp.y) / wand }
        if sp.y > PlingyGewoelbe.raumHoehe - wand { y -= (sp.y - (PlingyGewoelbe.raumHoehe - wand)) / wand }

        // Der Ring: im Uhrzeigersinn um die Raummitte, auf seinen Halbmesser zurück.
        let vonMitteX = sp.x - PlingyGewoelbe.raumBreite / 2
        let vonMitteY = sp.y - PlingyGewoelbe.raumHoehe / 2
        let zurMitte = hypot(vonMitteX, vonMitteY)
        if zurMitte > 1 {
            let aussenX = vonMitteX / zurMitte
            let aussenY = vonMitteY / zurMitte
            let zug = min(1, max(-1, (ring - zurMitte) / 15))
            x += -aussenY + aussenX * zug
            y += aussenX + aussenY * zug
        } else if hypot(x, y) < 0.01 {
            y += 1
        }

        // Das nächste Ziel: außer Reichweite oder hinter einer Säule zieht es den Bot zu sich.
        if let ziel = gefahren.filter(\.ziel).min(by: {
            hypot($0.x - sp.x, $0.y - sp.y) < hypot($1.x - sp.x, $1.y - sp.y)
        }) {
            let dx = ziel.x - sp.x
            let dy = ziel.y - sp.y
            let abstand = max(0.001, hypot(dx, dy))
            let sicht = PlingyGewoelbe.sichtFrei(vonX: sp.x, vonY: sp.y, nachX: ziel.x, nachY: ziel.y,
                                                 kaesten: bloecke, rand: PlingyGewoelbe.kugelRadius)
            // Drängt nichts und ist das Ziel fern oder verdeckt, geht er geradewegs hin (um Säulen herum): sonst
            // hielte ihn der Ring von einem Gegner fern, der sich in einer Ecke verschanzt.
            if druck < 0.25, !sicht || abstand > 50 { return (ziel.x, ziel.y) }
            if !sicht {
                // Um die Kante der Säule herum, bis die Sicht frei ist.
                let punkt = PlingyGewoelbe.wegpunkt(vonX: sp.x, vonY: sp.y, nachX: ziel.x, nachY: ziel.y,
                                                    halb: PlingyGewoelbe.spielerHalb + 0.5, kaesten: bloecke)
                let weit = max(0.001, hypot(punkt.x - sp.x, punkt.y - sp.y))
                x += (punkt.x - sp.x) / weit * 1.5
                y += (punkt.y - sp.y) / weit * 1.5
            } else if abstand > 46 {
                x += dx / abstand * min(2, (abstand - 46) / 8)
                y += dy / abstand * min(2, (abstand - 46) / 8)
            }
        }

        let staerke = hypot(x, y)
        guard staerke > 0.01 else { return (sp.x, sp.y) }
        return (begrenzt(sp.x + x / staerke * schrittweite, PlingyGewoelbe.raumBreite),
                begrenzt(sp.y + y / staerke * schrittweite, PlingyGewoelbe.raumHoehe))
    }

    /// Im Bossraum läuft der Bot eine geschlossene Bahn um den Boss ab, immer in derselben Richtung. Wer quer zum
    /// Boss läuft, den verfehlen Fächer und Stoß, die auf seinen Platz gezielt waren; eine geschlossene Bahn hat
    /// kein Ende, an dem er stehen bliebe.
    private static func umkreisen(_ boss: PlingyGewoelbe.Boss, _ sp: PlingyGewoelbe.Spieler) -> Punkt {
        // Im Sprung zählt der Landeplatz: dort steht der Schlund gleich, und um ihn schlägt die Stoßwelle auf.
        let springt = boss.art == .schlund && boss.takt == .sprung
        let bahn = umlauf(um: springt ? (boss.zielX, boss.zielY) : (boss.x, boss.y))
        return voraus(auf: bahn, von: (sp.x, sp.y), um: schrittweite)
    }

    /// Die Bahn um einen Punkt: Passt der innere Kreis in den Raum (an einer Mauer darf er anliegen), ist er die
    /// Bahn. Steht der Boss dafür zu nah an einer Mauer, bleibt der Bogen auf der offenen Seite: auf ihm hin und auf
    /// dem äußeren Bogen zurück.
    private static func umlauf(um mitte: Punkt) -> [Punkt] {
        func ort(_ nummer: Int, _ halbmesser: Double) -> Punkt {
            let winkel = 2 * Double.pi * Double(nummer) / Double(bahnTeile)
            return (begrenzt(mitte.x + cos(winkel) * halbmesser, PlingyGewoelbe.raumBreite, rand: bahnRand),
                    begrenzt(mitte.y + sin(winkel) * halbmesser, PlingyGewoelbe.raumHoehe, rand: bahnRand))
        }
        // Ein Bahnpunkt taugt, solange die Mauer ihn höchstens 4 Einheiten an den Boss heranschiebt.
        func taugt(_ nummer: Int, _ halbmesser: Double) -> Bool {
            let punkt = ort(nummer, halbmesser)
            return hypot(punkt.x - mitte.x, punkt.y - mitte.y) >= halbmesser - 4
        }
        let innen = (0 ..< bahnTeile).map { taugt($0, bahnInnen) }
        guard innen.contains(false) else { return (0 ..< bahnTeile).map { ort($0, bahnInnen) } }

        // Der längste zusammenhängende Bogen, der taugt.
        var bester = (start: 0, laenge: 0)
        for start in 0 ..< bahnTeile where innen[start] && !innen[(start + bahnTeile - 1) % bahnTeile] {
            var laenge = 0
            while laenge < bahnTeile, innen[(start + laenge) % bahnTeile] { laenge += 1 }
            if laenge > bester.laenge { bester = (start, laenge) }
        }
        let bogen = (0 ..< bester.laenge).map { (bester.start + $0) % bahnTeile }
        let zurueck = bogen.filter { taugt($0, bahnAussen) }
        // Ohne äußeren Bogen (der Boss in einer Ecke) führt der Rückweg näher am Boss vorbei.
        return bogen.map { ort($0, bahnInnen) }
            + (zurueck.isEmpty ? bogen.reversed().map { ort($0, bahnInnen - 10) }
                : zurueck.reversed().map { ort($0, bahnAussen) })
    }

    /// Der Punkt, der `weite` Einheiten hinter der Stelle der Bahn liegt, die `sp` am nächsten ist.
    private static func voraus(auf bahn: [Punkt], von sp: Punkt, um weite: Double) -> Punkt {
        var naechste = (index: 0, anteil: 0.0, abstand: Double.infinity)
        for index in bahn.indices {
            let anfang = bahn[index]
            let ende = bahn[(index + 1) % bahn.count]
            let dx = ende.x - anfang.x
            let dy = ende.y - anfang.y
            let quadrat = dx * dx + dy * dy
            let anteil = quadrat > 0.0001
                ? min(1, max(0, ((sp.x - anfang.x) * dx + (sp.y - anfang.y) * dy) / quadrat)) : 0
            let abstand = hypot(anfang.x + dx * anteil - sp.x, anfang.y + dy * anteil - sp.y)
            if abstand < naechste.abstand { naechste = (index, anteil, abstand) }
        }
        var rest = weite
        var index = naechste.index
        var anteil = naechste.anteil
        for _ in bahn.indices {
            let anfang = bahn[index]
            let ende = bahn[(index + 1) % bahn.count]
            let laenge = hypot(ende.x - anfang.x, ende.y - anfang.y)
            let uebrig = laenge * (1 - anteil)
            if rest <= uebrig, laenge > 0.0001 {
                let stelle = anteil + rest / laenge
                return (anfang.x + (ende.x - anfang.x) * stelle, anfang.y + (ende.y - anfang.y) * stelle)
            }
            rest -= uebrig
            index = (index + 1) % bahn.count
            anteil = 0
        }
        return bahn[index]
    }

    /// Der nächste Schritt zum Ziel: das Ziel aus allem Gesperrten heraus, dann um das Gesperrte herum. Türen und
    /// Fundstücke liegen an der Mauer; nur wer ausweicht, begrenzt sein Ziel vorher selbst (`begrenzt`).
    private static func weg(von sp: PlingyGewoelbe.Spieler, nach ziel: Punkt, gesperrt: [Kasten]) -> Punkt {
        let halb = PlingyGewoelbe.spielerHalb
        var x = ziel.x
        var y = ziel.y
        PlingyGewoelbe.schiebeHeraus(x: &x, y: &y, halb: halb + 2.5, aus: gesperrt)
        // Steht der Bot selbst auf Gesperrtem (ein Stachelfeld, eine frisch gelegte Mine), erst auf kurzem Weg hinaus.
        var hinausX = sp.x
        var hinausY = sp.y
        PlingyGewoelbe.schiebeHeraus(x: &hinausX, y: &hinausY, halb: halb + 0.5, aus: gesperrt)
        if hypot(hinausX - sp.x, hinausY - sp.y) > 0.5 {
            let laenge = hypot(hinausX - sp.x, hinausY - sp.y)
            return (sp.x + (hinausX - sp.x) / laenge * 12, sp.y + (hinausY - sp.y) / laenge * 12)
        }
        return PlingyGewoelbe.wegpunkt(vonX: sp.x, vonY: sp.y, nachX: x, nachY: y, halb: halb + 0.5, kaesten: gesperrt)
    }

    /// Wovor der Bot in einem Raum weicht: Gegner, dazu der Landeschatten eines Hüpfers als kurze, starke Gefahr.
    /// `ziel` sagt, ob man darauf schießen kann.
    private static func gefahrenListe(_ raum: PlingyGewoelbe.Raum)
        -> [(x: Double, y: Double, weite: Double, gewicht: Double, ziel: Bool)] {
        var liste: [(x: Double, y: Double, weite: Double, gewicht: Double, ziel: Bool)] = []
        for gegner in raum.gegner {
            // Ein Turm steht fest: Abstand zu ihm hilft nicht, seine Schüsse verfehlen, wer läuft.
            liste.append((gegner.x, gegner.y, gegner.art == .turm ? 22 : 46, 1, true))
            if let zielX = gegner.zielX, let zielY = gegner.zielY { liste.append((zielX, zielY, 20, 2.5, false)) }
        }
        return liste
    }

    private static func begrenzt(_ wert: Double, _ grenze: Double, rand: Double = 14) -> Double {
        min(max(wert, rand), grenze - rand)
    }

    private static func naechsterFund(_ raum: PlingyGewoelbe.Raum, nahe sp: PlingyGewoelbe.Spieler) -> Punkt? {
        raum.funde
            .map { (x: $0.x, y: $0.y, abstand: hypot($0.x - sp.x, $0.y - sp.y)) }
            .min { $0.abstand < $1.abstand }
            .map { (x: $0.x, y: $0.y) }
    }

    // MARK: Vorausblick

    /// Spielt die nächsten Bilder für einen Zielpunkt vor: Plingy läuft geradeaus dorthin, alles andere bewegt sich,
    /// wie es angekündigt ist. Gegner und Boss laufen dabei auf Plingys jetzigen Platz zu.
    private struct Vorausblick {
        let spiel: PlingyGewoelbe
        let raum: PlingyGewoelbe.Raum
        let bloecke: [Kasten]

        static let takt = 1.0 / 30
        static let bilder = 30

        /// Die Zeit bis zum ersten Treffer auf dem Weg zu `ziel`, oder `nil`, wenn der Weg frei bleibt.
        func ersterTreffer(nach ziel: Punkt) -> Double? {
            var x = spiel.spieler.x
            var y = spiel.spieler.y
            let untere = PlingyGewoelbe.rand + 1
            for bild in 1 ... Self.bilder {
                let zeit = Double(bild) * Self.takt
                let dx = ziel.x - x
                let dy = ziel.y - y
                let abstand = hypot(dx, dy)
                if abstand > 0.001 {
                    let schritt = min(abstand, spiel.tempo * Self.takt)
                    x += dx / abstand * schritt
                    y += dy / abstand * schritt
                }
                PlingyGewoelbe.schiebeHeraus(x: &x, y: &y, halb: PlingyGewoelbe.spielerHalb, aus: bloecke)
                x = min(max(x, untere), PlingyGewoelbe.raumBreite - untere)
                y = min(max(y, untere), PlingyGewoelbe.raumHoehe - untere)
                if trifft(x, y, zeit) { return zeit }
            }
            return nil
        }

        private func trifft(_ x: Double, _ y: Double, _ zeit: Double) -> Bool {
            let halb = PlingyGewoelbe.spielerHalb
            for schuss in spiel.feindschuesse
                where hypot(schuss.x + schuss.vx * zeit - x, schuss.y + schuss.vy * zeit - y) < halb + 3 {
                return true
            }
            for mine in spiel.minen
                where mine.alter + zeit >= PlingyGewoelbe.minenScharfNach - 0.1
                && hypot(mine.x - x, mine.y - y) < PlingyGewoelbe.minenRadius + 1 {
                return true
            }
            for feld in raum.stachelfelder
                where (feld.scharf(spiel.zeit + zeit) || feld.scharf(spiel.zeit + zeit + 0.1))
                && abs(x - feld.x) < PlingyGewoelbe.stachelHalb + 0.7
                && abs(y - feld.y) < PlingyGewoelbe.stachelHalb + 0.7 {
                return true
            }
            for gegner in raum.gegner {
                let ort = ort(gegner, zeit)
                if hypot(ort.x - x, ort.y - y) < gegner.halbmesser + halb + 1.5 { return true }
            }
            if let boss = raum.boss { return trifft(boss, x, y, zeit) }
            return false
        }

        /// Wo ein Gegner in `zeit` Sekunden steht: Der Hüpfer fliegt auf seinen Schatten zu, Läufer kommen auf
        /// Plingy zu, Turm, Minenleger und Beschwörer gelten als stehend.
        private func ort(_ gegner: PlingyGewoelbe.Gegner, _ zeit: Double) -> Punkt {
            if let zielX = gegner.zielX, let zielY = gegner.zielY {
                let anteil = min(1, zeit / max(0.001, gegner.schussBis))
                return (gegner.x + (zielX - gegner.x) * anteil, gegner.y + (zielY - gegner.y) * anteil)
            }
            switch gegner.art {
            case .krabbler, .speier, .waechter, .teiler:
                return naeher(gegner.x, gegner.y, tempo: gegner.tempo, zeit)
            case .huepfer, .turm, .minenleger, .beschwoerer:
                return (gegner.x, gegner.y)
            }
        }

        /// Ein Punkt, der mit `tempo` auf Plingys jetzigen Platz zuläuft.
        private func naeher(_ x: Double, _ y: Double, tempo: Double, _ zeit: Double) -> Punkt {
            let dx = spiel.spieler.x - x
            let dy = spiel.spieler.y - y
            let abstand = hypot(dx, dy)
            guard abstand > 0.001 else { return (x, y) }
            let schritt = min(abstand, tempo * zeit)
            return (x + dx / abstand * schritt, y + dy / abstand * schritt)
        }

        private func trifft(_ boss: PlingyGewoelbe.Boss, _ x: Double, _ y: Double, _ zeit: Double) -> Bool {
            let nah = boss.halbmesser + PlingyGewoelbe.spielerHalb + 2.5
            switch boss.art {
            case .schlund:
                if boss.takt == .sprung {
                    // Im Flug trifft er nicht; die Landung trifft im Umkreis der Stoßwelle, danach steht er dort.
                    guard zeit >= boss.taktBis else { return false }
                    let abstand = hypot(boss.zielX - x, boss.zielY - y)
                    return abstand < (zeit - boss.taktBis < 0.12 ? PlingyGewoelbe.schlundStosswelle + 2.5 : nah)
                }
                let ort = naeher(boss.x, boss.y, tempo: PlingyGewoelbe.schlundTempo(spiel.faktor), zeit)
                return hypot(ort.x - x, ort.y - y) < nah
            case .hueter:
                var ortX = boss.x
                var ortY = boss.y
                switch boss.takt {
                case .warnung, .stoss:
                    // Er stößt in die gezeigte Richtung, nach der Warnung.
                    let warten = boss.takt == .warnung ? boss.taktBis : 0
                    let dauer = boss.takt == .warnung ? PlingyGewoelbe.hueterStossDauer : boss.taktBis
                    let lauf = min(max(0, zeit - warten), max(0, dauer)) * PlingyGewoelbe.hueterStossTempo
                    ortX += boss.zielX * lauf
                    ortY += boss.zielY * lauf
                case .ruhe, .sprung:
                    (ortX, ortY) = naeher(boss.x, boss.y, tempo: min(18, 8 * spiel.faktor), zeit)
                case .offen:
                    break
                }
                return hypot(ortX - x, ortY - y) < nah
            }
        }
    }

    /// Ob der Bot eine gefundene Waffe nimmt: ja, wenn sie nach seiner Rangfolge mehr Schaden je Sekunde
    /// verspricht als die getragene. Er entscheidet wie ein Mensch nach einer Faustregel, nicht nach dem Spielstand.

    /// Die Waffenwahl des Bots: Er nimmt eine Waffe, wenn ihr erwarteter Schaden je Sekunde nicht kleiner ist als
    /// der der getragenen. So bleibt die Messung frei von einer künstlichen Wartezeit.
    public static func nehmen(_ angebot: PlingyGewoelbe.Waffe, fuer spiel: PlingyGewoelbe) -> Bool {
        PlingyGewoelbe.regel(angebot).guete >= PlingyGewoelbe.regel(spiel.waffe).guete
    }

    /// Spielt einen Lauf bis zum Ende und liefert das Ergebnis.
    @discardableResult
    public static func spiele(_ spiel: inout PlingyGewoelbe, maxSchritte: Int = 60 * 240) -> PlingyGewoelbe.Ergebnis? {
        var schritte = 0
        while spiel.zustand != .vorbei, schritte < maxSchritte {
            if let angebot = spiel.waffenwahl {
                spiel.waehleWaffe(nehmen: nehmen(angebot, fuer: spiel))
                continue
            }
            spiel.schritt(dt: 1.0 / 60, eingabe: eingabe(fuer: spiel))
            schritte += 1
        }
        return spiel.ergebnis
    }
}
