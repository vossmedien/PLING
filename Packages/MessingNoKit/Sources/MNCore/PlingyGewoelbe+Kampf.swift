import Foundation

extension PlingyGewoelbe {
    // MARK: Spieler

    mutating func spielerSchritt(dt: Double, zielX: Double?, zielY: Double?) {
        guard let zielX, let zielY else { return }
        let dx = zielX - spieler.x
        let dy = zielY - spieler.y
        let abstand = hypot(dx, dy)
        guard abstand > 0.001 else { return }
        let schritt = min(abstand, tempo * dt)
        spieler.x += dx / abstand * schritt
        spieler.y += dy / abstand * schritt
        begrenzeSpieler()
    }

    /// Plingy bleibt zwischen den Mauern und gleitet an Säulen entlang.
    mutating func begrenzeSpieler() {
        if let saeulen = aktuellerRaum?.saeulen, !saeulen.isEmpty {
            Self.schiebeHeraus(x: &spieler.x, y: &spieler.y, halb: Self.spielerHalb, aus: Self.kaesten(saeulen))
        }
        spieler.x = min(max(spieler.x, Self.rand + 1), Self.raumBreite - Self.rand - 1)
        spieler.y = min(max(spieler.y, Self.rand + 1), Self.raumHoehe - Self.rand - 1)
    }

    // MARK: Eigenes Feuer

    mutating func angriff(dt: Double) {
        angriffBis -= dt
        guard angriffBis <= 0 else { return }
        guard let ziel = naechstesZiel() else {
            angriffBis = 0
            return
        }
        let regel = Self.regel(waffe)
        angriffBis = takt(waffe)
        let basis = atan2(ziel.y - spieler.y, ziel.x - spieler.x)
        for nummer in 0 ..< regel.anzahl {
            let versatz = (Double(nummer) - Double(regel.anzahl - 1) / 2) * regel.streuung
            let winkel = basis + versatz
            var kugel = Kugel(x: spieler.x, y: spieler.y,
                              vx: cos(winkel) * regel.tempo, vy: sin(winkel) * regel.tempo,
                              schaden: schaden, restTreffer: 1 + regel.durchschlag)
            kugel.waffe = waffe
            kugel.abpraller = regel.abpraller
            if regel.bumerang {
                kugel.restTreffer = 64
                kugel.wendeBis = 0.62
            }
            if regel.bogen > 0 {
                // Der Mörser fällt nach fester Flugzeit auf den Punkt, auf den er gezielt war.
                kugel.vx = (ziel.x - spieler.x) / regel.bogen
                kugel.vy = (ziel.y - spieler.y) / regel.bogen
                kugel.bogenBis = regel.bogen
                kugel.zielX = ziel.x
                kugel.zielY = ziel.y
                kugel.restTreffer = 1
            }
            kugeln.append(kugel)
        }
    }

    /// Nächstes Ziel in Reichweite und in freier Sicht: erst ein Gegner, sonst der Boss. Hinter einer Säule
    /// steht kein Ziel; dorthin ginge jeder Schuss verloren. Das Fernrohr verlängert die Reichweite.
    func naechstesZiel() -> (x: Double, y: Double)? {
        guard let raum = aktuellerRaum else { return nil }
        let bloecke = Self.kaesten(raum.saeulen)
        var bestes: (x: Double, y: Double)?
        var besteEntfernung = reichweite
        for gegner in raum.gegner {
            let entfernung = hypot(gegner.x - spieler.x, gegner.y - spieler.y) - gegner.halbmesser
            if entfernung < besteEntfernung,
               Self.sichtFrei(vonX: spieler.x, vonY: spieler.y, nachX: gegner.x, nachY: gegner.y, kaesten: bloecke) {
                besteEntfernung = entfernung
                bestes = (gegner.x, gegner.y)
            }
        }
        if let boss = raum.boss {
            let entfernung = hypot(boss.x - spieler.x, boss.y - spieler.y) - boss.halbmesser
            if entfernung < besteEntfernung { bestes = (boss.x, boss.y) }
        }
        return bestes
    }

    // MARK: Kugeln

    mutating func kugelnSchritt(dt: Double) {
        guard raeume.indices.contains(raum) else { return }
        var aktuell = raeume[raum]
        var tote = Set<Int>()
        var erledigt = Set<Int>()
        let heimTempo = Self.regel(.bumerang).tempo * 1.15
        let bloecke = Self.kaesten(aktuell.saeulen)

        for index in kugeln.indices {
            if kugeln[index].wendeBis > 0 {
                kugeln[index].wendeBis -= dt
                if kugeln[index].wendeBis <= 0 {
                    // Der Bumerang dreht um und nimmt den Rückweg auf: dort darf er wieder treffen.
                    kugeln[index].heimweg = true
                    kugeln[index].getroffen = []
                }
            }
            if kugeln[index].heimweg {
                let dx = spieler.x - kugeln[index].x
                let dy = spieler.y - kugeln[index].y
                let abstand = max(0.001, hypot(dx, dy))
                kugeln[index].vx = dx / abstand * heimTempo
                kugeln[index].vy = dy / abstand * heimTempo
            }
            // Der Zielsucher lenkt nach: seine Flugrichtung dreht zum nächsten Ziel.
            let regel = Self.regel(kugeln[index].waffe)
            if regel.wendet > 0, let ziel = zielFuer(kugeln[index], in: aktuell) {
                drehe(&kugeln[index], zu: ziel, gradJeSekunde: regel.wendet, dt: dt)
            }
            kugeln[index].x += kugeln[index].vx * dt
            kugeln[index].y += kugeln[index].vy * dt

            // Der Mörser fliegt im Bogen über alles hinweg und schlägt am Zielort ein.
            if kugeln[index].bogenBis > 0 {
                kugeln[index].bogenBis -= dt
                if kugeln[index].bogenBis <= 0 {
                    flaechenschaden(x: kugeln[index].x, y: kugeln[index].y, radius: regel.flaeche,
                                    schaden: kugeln[index].schaden, raum: &aktuell, tote: &tote)
                    erledigt.insert(index)
                }
                continue
            }

            if kugeln[index].heimweg, hypot(kugeln[index].x - spieler.x, kugeln[index].y - spieler.y) < 7 {
                erledigt.insert(index)
                continue
            }
            let ausserhalb = kugeln[index].x < -12 || kugeln[index].x > Self.raumBreite + 12
                || kugeln[index].y < -12 || kugeln[index].y > Self.raumHoehe + 12
            // Eine Säule hält Geschosse auf wie die Mauer; nur der heimkehrende Bumerang fliegt darüber zurück.
            let anSaeule = !kugeln[index].heimweg
                && Self.trifft(x: kugeln[index].x, y: kugeln[index].y, halb: 0, kaesten: bloecke)
            if ausserhalb || anSaeule {
                if !anSaeule, kugeln[index].abpraller > 0 {
                    // Das Sägeblatt prallt von der Wand ab und darf danach wieder treffen.
                    if kugeln[index].x < 0 { kugeln[index].x = 0; kugeln[index].vx = abs(kugeln[index].vx) }
                    if kugeln[index].x > Self.raumBreite {
                        kugeln[index].x = Self.raumBreite
                        kugeln[index].vx = -abs(kugeln[index].vx)
                    }
                    if kugeln[index].y < 0 { kugeln[index].y = 0; kugeln[index].vy = abs(kugeln[index].vy) }
                    if kugeln[index].y > Self.raumHoehe {
                        kugeln[index].y = Self.raumHoehe
                        kugeln[index].vy = -abs(kugeln[index].vy)
                    }
                    kugeln[index].abpraller -= 1
                    kugeln[index].getroffen = []
                } else if kugeln[index].wendeBis > 0 {
                    // Der Bumerang dreht an der Wand früher um, statt dort zu verschwinden.
                    kugeln[index].x = min(max(kugeln[index].x, 0), Self.raumBreite)
                    kugeln[index].y = min(max(kugeln[index].y, 0), Self.raumHoehe)
                    kugeln[index].wendeBis = 0
                    kugeln[index].heimweg = true
                    kugeln[index].getroffen = []
                } else {
                    erledigt.insert(index)
                    continue
                }
            }

            // Gegner treffen; der Durchschlag nimmt in einem Bild mehrere Ziele mit.
            while kugeln[index].restTreffer > 0 {
                guard let trefferIndex = aktuell.gegner.indices.first(where: { kandidat in
                    let gegner = aktuell.gegner[kandidat]
                    return !kugeln[index].getroffen.contains(gegner.kennung)
                        && !tote.contains(gegner.kennung)
                        && gegner.leben > 0
                        && hypot(kugeln[index].x - gegner.x, kugeln[index].y - gegner.y)
                        <= gegner.halbmesser + Self.kugelRadius
                }) else { break }
                let kennung = aktuell.gegner[trefferIndex].kennung
                kugeln[index].getroffen.append(kennung)
                kugeln[index].restTreffer -= 1
                aktuell.gegner[trefferIndex].schadenNehmen(kugeln[index].schaden)
                if aktuell.gegner[trefferIndex].leben <= 0 { tote.insert(kennung) }
                sprung(&kugeln[index], von: trefferIndex, raum: &aktuell, tote: &tote)
            }

            // … und den Boss. Eine Schildplatte des Hüters fängt das Geschoss vorher ab.
            if let boss = aktuell.boss, boss.plattenFangen(x: kugeln[index].x, y: kugeln[index].y) {
                if kugeln[index].wendeBis > 0 {
                    kugeln[index].wendeBis = 0
                    kugeln[index].heimweg = true
                    kugeln[index].getroffen = []
                } else if !kugeln[index].heimweg {
                    erledigt.insert(index)
                }
                continue
            }
            if var boss = aktuell.boss, boss.leben > 0, !kugeln[index].getroffen.contains(-1),
               hypot(kugeln[index].x - boss.x, kugeln[index].y - boss.y) <= boss.halbmesser + Self.kugelRadius {
                kugeln[index].getroffen.append(-1)
                kugeln[index].restTreffer -= 1
                boss.schadenNehmen(kugeln[index].schaden)
                aktuell.boss = boss
            }
        }

        let gefallen = aktuell.gegner.filter { tote.contains($0.kennung) }
        aktuell.gegner.removeAll { tote.contains($0.kennung) }
        for gegner in gefallen {
            belohnen(gegner.punkte)
            besiegt = min(Self.punkteMax, besiegt + 1)
        }
        nachlass(von: gefallen, in: &aktuell)
        if let boss = aktuell.boss, boss.leben <= 0 {
            aktuell.boss = nil
            belohnen(Self.bossBonus)
            ergebnis = .gewonnen
            zustand = .vorbei
        }
        kugeln = kugeln.enumerated()
            .filter { !erledigt.contains($0.offset) && $0.element.restTreffer > 0 }
            .map(\.element)
        raeume[raum] = aktuell
    }

    /// Das nächste Ziel eines Geschosses fürs Nachlenken des Zielsuchers.
    private func zielFuer(_ kugel: Kugel, in raum: Raum) -> (x: Double, y: Double)? {
        var bestes: (x: Double, y: Double)?
        var abstand = Double.infinity
        for gegner in raum.gegner {
            let d = hypot(gegner.x - kugel.x, gegner.y - kugel.y)
            if d < abstand { abstand = d; bestes = (gegner.x, gegner.y) }
        }
        if let boss = raum.boss {
            let d = hypot(boss.x - kugel.x, boss.y - kugel.y)
            if d < abstand { bestes = (boss.x, boss.y) }
        }
        return bestes
    }

    /// Dreht die Flugrichtung eines Geschosses um höchstens `gradJeSekunde` zum Ziel.
    private func drehe(_ kugel: inout Kugel, zu ziel: (x: Double, y: Double), gradJeSekunde: Double, dt: Double) {
        let tempo = max(0.001, hypot(kugel.vx, kugel.vy))
        let jetzt = atan2(kugel.vy, kugel.vx)
        let soll = atan2(ziel.y - kugel.y, ziel.x - kugel.x)
        var unterschied = soll - jetzt
        unterschied = atan2(sin(unterschied), cos(unterschied))
        let grenze = gradJeSekunde * .pi / 180 * dt
        let neu = jetzt + min(grenze, max(-grenze, unterschied))
        kugel.vx = cos(neu) * tempo
        kugel.vy = sin(neu) * tempo
    }

    /// Der Einschlag des Mörsers: Schaden an allem im Umkreis.
    private func flaechenschaden(x: Double, y: Double, radius: Double, schaden: Double, raum: inout Raum,
                                 tote: inout Set<Int>) {
        for index in raum.gegner.indices where !tote.contains(raum.gegner[index].kennung)
            && hypot(raum.gegner[index].x - x, raum.gegner[index].y - y) <= radius + raum.gegner[index].halbmesser {
            raum.gegner[index].schadenNehmen(schaden)
            if raum.gegner[index].leben <= 0 { tote.insert(raum.gegner[index].kennung) }
        }
        if var boss = raum.boss, hypot(boss.x - x, boss.y - y) <= radius + boss.halbmesser {
            boss.schadenNehmen(schaden)
            raum.boss = boss
        }
    }

    /// Der Funkenbogen springt vom getroffenen Gegner auf den nächsten in Reichweite, mit abnehmendem Schaden.
    private func sprung(_ kugel: inout Kugel, von index: Int, raum: inout Raum, tote: inout Set<Int>) {
        let regel = Self.regel(kugel.waffe)
        guard regel.sprung > 0, kugel.spruenge < regel.sprung, raum.gegner.indices.contains(index) else { return }
        let herkunft = raum.gegner[index]
        let kandidaten = raum.gegner.indices.filter { kandidat in
            kandidat != index && !kugel.getroffen.contains(raum.gegner[kandidat].kennung)
                && !tote.contains(raum.gegner[kandidat].kennung) && raum.gegner[kandidat].leben > 0
                && hypot(raum.gegner[kandidat].x - herkunft.x, raum.gegner[kandidat].y - herkunft.y) <= regel.sprungAbstand
        }
        guard let naechster = kandidaten.min(by: {
            hypot(raum.gegner[$0].x - herkunft.x, raum.gegner[$0].y - herkunft.y)
                < hypot(raum.gegner[$1].x - herkunft.x, raum.gegner[$1].y - herkunft.y)
        }) else { return }
        let abfall = regel.sprungAbfall[min(kugel.spruenge, max(0, regel.sprungAbfall.count - 1))]
        kugel.spruenge += 1
        let kennung = raum.gegner[naechster].kennung
        kugel.getroffen.append(kennung)
        raum.gegner[naechster].schadenNehmen(kugel.schaden * abfall)
        if raum.gegner[naechster].leben <= 0 { tote.insert(kennung) }
        // Der Bogen kann ein zweites Mal springen (C.6: zwei Sprünge).
        sprung(&kugel, von: naechster, raum: &raum, tote: &tote)
    }

    // MARK: Feindliche Schüsse

    mutating func feindschussSchritt(dt: Double, bloecke: [Kasten]) {
        for index in feindschuesse.indices {
            feindschuesse[index].x += feindschuesse[index].vx * dt
            feindschuesse[index].y += feindschuesse[index].vy * dt
        }
        if !bloecke.isEmpty {
            feindschuesse.removeAll { Self.trifft(x: $0.x, y: $0.y, halb: 0, kaesten: bloecke) }
        }
        if verwundbar, let index = feindschuesse.firstIndex(where: {
            hypot($0.x - spieler.x, $0.y - spieler.y) < Self.spielerHalb + 1.5
        }) {
            feindschuesse.remove(at: index)
            verletzen()
        }
        feindschuesse.removeAll {
            $0.x < -10 || $0.x > Self.raumBreite + 10 || $0.y < -10 || $0.y > Self.raumHoehe + 10
        }
    }

    /// Zählt Punkte gut, ohne über die Obergrenze hinauszulaufen.
    mutating func belohnen(_ betrag: Int) {
        guard betrag > 0 else { return }
        punkte = punkte >= Self.punkteMax - betrag ? Self.punkteMax : punkte + betrag
    }

}
