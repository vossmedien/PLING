import Foundation

extension PlingySchwarm {
    // MARK: Boss

    /// Ab dieser Stufe wechselt der Boss je Seed zwischen Rauschschwarm und Brutmutter (Konzept C.4).
    public static let brutmutterAbStufe = 6
    /// Ab dieser Runde nimmt der Wechsel zusätzlich die Runde auf: Runden desselben Durchlaufs wechseln einander ab,
    /// statt ab Runde 17 (Stufe 10) immer denselben Boss zu zeigen.
    public static let bossAbRunde = 20
    /// Kreisen und Sturz des Rauschschwarms; in Phase 2 kreist er kürzer und stürzt öfter.
    static let kreisDauer = 3.0
    static let kreisDauerPhase2 = 2.0
    static let sturzDauer = 3.0
    /// Die Brutmutter setzt alle 2,5 s drei Kriecher und schießt alle 6 s einen Ring aus 10 Geschossen mit 60° Lücke.
    static let brutTakt = 2.5
    /// Höchstens zwei Brut zugleich: vier Brut schirmten den Boss fast dauerhaft ab und zogen den Kampf in die Länge.
    static let brutGrenze = 2
    static let ringTakt = 6.0
    static let ringGeschosse = 10
    static let ringLuecke = Double.pi / 3
    static let trabantRadius = 14.0

    /// Welcher Boss in diesem Schwarm kommt. Bis Runde 19 entscheiden Seed und Stufe; ab Runde 20 nimmt der Wechsel die
    /// Runde dazu, damit verschiedene Runden desselben Durchlaufs verschiedene Bosse zeigen können (Konzept C.4).
    public var bossart: Bossart {
        guard stufe >= Self.brutmutterAbStufe else { return .rauschschwarm }
        let runde = self.runde ?? 0
        let bezug = runde >= Self.bossAbRunde ? runde : stufe
        return (saat &+ UInt64(bezug)) % 2 == 1 ? .brutmutter : .rauschschwarm
    }

    /// Halbe Breite und Höhe der Trefferfläche und der Abstand, ab dem die Berührung ein Leben kostet.
    static func bossMasse(_ art: Bossart) -> (halbX: Double, halbY: Double, kontakt: Double) {
        art == .brutmutter ? (12, 10, 16) : (17, 12, 20)
    }

    /// Die Leben des Bosses: Grundwert je Art, gehoben durch die Gaben dieses Durchgangs (nicht mehr durch die Stufe:
    /// Ohne mitgebrachte Gaben zog sich der Kampf auf Stufe 10 sonst über 75 s). Schwarm 2.0 senkt
    /// den Grundwert (Rauschschwarm 39 → 33, Brutmutter 58 → 44): ohne mitgebrachte Gaben schießt Plingy schwächer, der Kampf soll trotzdem 10 bis
    /// 15 s dauern.
    func bossLeben(_ art: Bossart) -> Int {
        let grund = art == .brutmutter ? 44.0 : 33.0
        return Int(grund * bossLebenFaktor)
    }

    mutating func bossSchritt(dt: Double) {
        if boss == nil, ergebnis == nil, zeit >= Self.bossAb {
            let art = bossart
            let leben = bossLeben(art)
            boss = Boss(x: Self.feldBreite / 2, y: art == .brutmutter ? 52 : 46, leben: leben, maxLeben: leben,
                        schussBis: art == .brutmutter ? 1.5 : 1.6, brutBis: art == .brutmutter ? 1.0 : 0,
                        art: art == .rauschschwarm ? nil : art)
            gegner = []
            // Sturmrunde (Konzept D.2): der Rauschschwarm beginnt in Phase 2; die Brutmutter hat keine zweite Phase.
            if rundenwerte?.sturm == true, art == .rauschschwarm { zweitePhaseBeginnen() }
        }
        guard var aktuellerBoss = boss else { return }
        let vorherX = aktuellerBoss.x
        let vorherY = aktuellerBoss.y
        if aktuellerBoss.bossart == .brutmutter {
            brutmutterSchritt(&aktuellerBoss, dt: dt)
        } else {
            rauschschwarmSchritt(&aktuellerBoss, dt: dt)
        }
        if dt > 0 {
            aktuellerBoss.vx = (aktuellerBoss.x - vorherX) / dt
            aktuellerBoss.vy = (aktuellerBoss.y - vorherY) / dt
        }
        boss = aktuellerBoss
        if hypot(spieler.x - aktuellerBoss.x, spieler.y - aktuellerBoss.y) < Self.bossMasse(aktuellerBoss.bossart).kontakt {
            spielerGetroffen()
        }
    }

    private mutating func rauschschwarmSchritt(_ aktuellerBoss: inout Boss, dt: Double) {
        let kreis = aktuellerBoss.inZweiterPhase ? Self.kreisDauerPhase2 : Self.kreisDauer
        aktuellerBoss.phase += dt
        if aktuellerBoss.phase >= kreis + Self.sturzDauer {
            aktuellerBoss.phase -= kreis + Self.sturzDauer
            aktuellerBoss.brutBis = 0
        }
        if aktuellerBoss.phase < kreis {
            // Kreisen und ein gezielter Fächer.
            aktuellerBoss.winkel += dt * 1.1
            aktuellerBoss.x = Self.feldBreite / 2 + sin(aktuellerBoss.winkel) * 34
            aktuellerBoss.y = 46 + cos(aktuellerBoss.winkel) * 12
            aktuellerBoss.schussBis -= dt
            if aktuellerBoss.schussBis <= 0 {
                faecher(von: aktuellerBoss)
                aktuellerBoss.schussBis = max(0.75, 0.95 - 0.02 * Double(stufe - 1))
            }
        } else {
            // Sturz auf Plingy, dazu Brut.
            let dx = spieler.x - aktuellerBoss.x
            let dy = spieler.y - aktuellerBoss.y
            let abstand = max(0.001, hypot(dx, dy))
            let tempo = 28 + 2 * Self.stufenFaktor(stufe)
            aktuellerBoss.x += dx / abstand * tempo * dt
            aktuellerBoss.y += dy / abstand * tempo * dt
            aktuellerBoss.brutBis -= dt
            if aktuellerBoss.brutBis <= 0 {
                radial(von: aktuellerBoss, anzahl: aktuellerBoss.inZweiterPhase ? 12 : 8)
                // Brood comes out of the swarm itself, not from the edge behind Plingy.
                for index in 0 ..< 2 {
                    let winkel = aktuellerBoss.winkel + Double(index) * .pi
                    spawne(art: naechsteArt(nurAlte: true), x: aktuellerBoss.x + cos(winkel) * 10,
                           y: aktuellerBoss.y + sin(winkel) * 10)
                }
                aktuellerBoss.brutBis = 4
            }
        }
    }

    /// Ist der Boss gerade im Sturz (der Bot hält dann mehr Abstand)?
    public func bossStuerzt(_ boss: Boss) -> Bool {
        guard boss.bossart == .rauschschwarm else { return false }
        return boss.phase >= (boss.inZweiterPhase ? Self.kreisDauerPhase2 : Self.kreisDauer)
    }

    private mutating func brutmutterSchritt(_ aktuellerBoss: inout Boss, dt: Double) {
        // Sie steht in der Mitte und wiegt sich nur leicht.
        aktuellerBoss.phase += dt
        aktuellerBoss.winkel += dt * 0.6
        aktuellerBoss.x = Self.feldBreite / 2 + sin(aktuellerBoss.phase * 0.5) * 6
        aktuellerBoss.brutBis -= dt
        if aktuellerBoss.brutBis <= 0 {
            // Never more than `brutGrenze` living brood: the field must not silt up.
            let lebend = gegner.filter { $0.brut ?? false }.count
            for index in 0 ..< min(3, max(0, Self.brutGrenze - lebend)) {
                let winkel = Double(index) * 2 * .pi / 3 + aktuellerBoss.winkel
                spawne(art: .kriecher, x: aktuellerBoss.x + cos(winkel) * 12, y: aktuellerBoss.y + sin(winkel) * 12,
                       brut: true)
            }
            aktuellerBoss.brutBis = Self.brutTakt
        }
        aktuellerBoss.schussBis -= dt
        if aktuellerBoss.schussBis <= 0 {
            ring(von: aktuellerBoss, luecke: zufall.doppel() * 2 * .pi)
            aktuellerBoss.schussBis = Self.ringTakt
        }
    }

    /// Die Orte der Trabanten: auf ihrem Radius, einander gegenüber, auch während des Sturzes kreisend.
    public func trabantOrte(_ boss: Boss) -> [(x: Double, y: Double)] {
        (boss.trabanten ?? []).enumerated().map { index, trabant in
            let winkel = zeit * 2.6 + (trabant.versatz ?? Double(index) * .pi)
            return (boss.x + cos(winkel) * Self.trabantRadius, boss.y + sin(winkel) * Self.trabantRadius)
        }
    }

    mutating func faecher(von boss: Boss) {
        let dx = spieler.x - boss.x
        let dy = spieler.y - boss.y
        let basis = atan2(dy, dx)
        for index in -1 ... 1 {
            let winkel = basis + Double(index) * 0.22
            feindschuesse.append(Feindschuss(x: boss.x, y: boss.y,
                                             vx: cos(winkel) * 54, vy: sin(winkel) * 54))
        }
    }

    mutating func radial(von boss: Boss, anzahl: Int = 8) {
        for index in 0 ..< anzahl {
            let winkel = Double(index) * 2 * .pi / Double(anzahl) + boss.winkel
            feindschuesse.append(Feindschuss(x: boss.x, y: boss.y,
                                             vx: cos(winkel) * 40, vy: sin(winkel) * 40))
        }
    }

    /// Ein Ring aus 10 Geschossen; um den Winkel `luecke` bleibt ein Bogen von 60° frei.
    mutating func ring(von boss: Boss, luecke: Double) {
        let bogen = 2 * .pi - Self.ringLuecke
        for index in 0 ..< Self.ringGeschosse {
            let winkel = luecke + Self.ringLuecke / 2 + bogen * Double(index) / Double(Self.ringGeschosse - 1)
            feindschuesse.append(Feindschuss(x: boss.x, y: boss.y, vx: cos(winkel) * 38, vy: sin(winkel) * 38))
        }
    }

    mutating func feindschussSchritt(dt: Double) {
        for index in feindschuesse.indices {
            feindschuesse[index].x += feindschuesse[index].vx * dt
            feindschuesse[index].y += feindschuesse[index].vy * dt
        }
        if let treffer = feindschuesse.firstIndex(where: {
            hypot($0.x - spieler.x, $0.y - spieler.y) < 5
        }) {
            feindschuesse.remove(at: treffer)
            spielerGetroffen()
        }
        feindschuesse.removeAll {
            $0.x < -10 || $0.x > Self.feldBreite + 10 || $0.y < -10 || $0.y > Self.feldHoehe + 10
        }
    }

    /// Ein Treffer am Boss. Fällt der Rauschschwarm unter die Hälfte, beginnt Phase 2 mit zwei Trabanten.
    mutating func bossTreffer(_ schaden: Int) {
        guard var aktuellerBoss = boss else { return }
        aktuellerBoss.leben -= schaden
        if aktuellerBoss.leben <= 0 {
            boss = nil
            punkte += 50
            ende(.gewonnen)
            return
        }
        boss = aktuellerBoss
        if aktuellerBoss.bossart == .rauschschwarm, !aktuellerBoss.inZweiterPhase,
           aktuellerBoss.leben * 2 < aktuellerBoss.maxLeben { zweitePhaseBeginnen() }
    }

    /// Phase 2 des Rauschschwarms: zwei Trabanten, kürzeres Kreisen, dichtere Fächer.
    mutating func zweitePhaseBeginnen() {
        boss?.zweitePhase = true
        let leben = max(1, Int((6 * Self.stufenFaktor(stufe).squareRoot() * gegnerLebenFaktor).rounded()))
        boss?.trabanten = [0.0, .pi].map { Trabant(leben: leben, maxLeben: leben, versatz: $0) }
    }

    /// Schüsse auf dem Weg zum Boss treffen zuerst einen Trabanten.
    mutating func trabantFaengt(kugel: Kugel) -> Bool {
        guard var aktuellerBoss = boss, var trabanten = aktuellerBoss.trabanten, !trabanten.isEmpty else { return false }
        let orte = trabantOrte(aktuellerBoss)
        guard let index = orte.indices.first(where: { hypot(kugel.x - orte[$0].x, kugel.y - orte[$0].y) < 4.5 })
        else { return false }
        trabanten[index].leben -= kugel.schaden
        if trabanten[index].leben <= 0 {
            trabanten.remove(at: index)
            punkte += 3
        }
        aktuellerBoss.trabanten = trabanten
        boss = aktuellerBoss
        return true
    }

    // MARK: Treffer, Aufstieg, Ende

    mutating func spielerGetroffen() {
        guard zustand == .laeuft, zeit >= spieler.unverwundbarBis else { return }
        // Zweite Luft: je Stapel 1 s länger unverwundbar, dazu eine Stoßwelle (Konzept C.4).
        spieler.unverwundbarBis = zeit + Self.unverwundbarDauer + zweiteLuftSekunden
        ereignisAbbrechen()
        // Atempause (Schwarm 2.0): nach einem Treffer kommt eine Weile kein neuer Gegner. Die Horde kommt trotzdem.
        if hordephase != .warnung, hordephase != .ansturm { spawnBis = max(spawnBis, Self.atempause) }
        if zweiteLuftSekunden > 0 { stossWelle() }
        if spieler.schild {
            spieler.schild = false
            return
        }
        // „Reserve“ (Konzept D.2): der Treffer kostet den Durchlauf einen Herz-Splitter statt dieses Lebens.
        if rundenwerte.reserveFaengtAb() { return }
        leben -= 1
        if leben == 1 { ankuendigungAbbrechen() }
        if leben <= 0 { ende(.verloren) }
    }

    /// Genug Erfahrung öffnet die Gabenwahl. Sind alle Gaben voll, bietet sie „+1 Splitter“ oder „+50 Punkte“.
    mutating func aufstiegPruefen() {
        guard zustand == .laeuft else { return }
        let schwelle = Self.naechsteErfahrung(niveau: niveau)
        guard erfahrung >= schwelle else { return }
        erfahrung -= schwelle
        niveau += 1
        oeffneWahl()
    }

    mutating func ende(_ wie: Ergebnis) {
        guard zustand == .laeuft else { return }
        ergebnis = wie
        zustand = .vorbei
        wahl = []
        bonusWahl = nil
    }
}
