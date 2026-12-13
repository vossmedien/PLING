import Foundation

extension PlingySpiel {
    // MARK: Abwehr: Schwelle und Regeln

    /// Schwelle B: twenty pixels shot in the defence bring the Rauschkönig; beating him opens Durchbruch.
    public static let schwelleAbwehr = 20

    /// How fast the spam pixels fall in the defence; the view uses it to interpolate between fixed steps.
    /// A2: level 1 starts at 28 instead of 16 and rises by 0,5 per level (levels 5 and 6 stay near the old 28 / 31),
    /// so a short lapse costs a pixel on level 1 too (Konzept B.2: fehlbar 0,20 / 0,40 / 0,60).
    public static func abwehrFallTempo(stufe: Int) -> Double {
        28 + 0.5 * Double(max(0, stufe - 1))
    }

    /// Hits of the Rauschkönig: 22 on level 1, six more per level. A2 raised the base from 18, so the fight stays
    /// long enough to be a threat although the items shorten it (B.1 40–50 s, B.2).
    public static func abwehrBossTreffer(stufe: Int) -> Int {
        22 + 6 * max(0, stufe - 1)
    }

    /// Time between two of the Rauschkönig's shots (the fan multiplies it). Level 6 fires every 0,9 s, so the
    /// highest level of the defence reaches B.2's 0,60 lost lives.
    public static func abwehrBossTakt(stufe: Int) -> Double {
        stufe >= 6 ? 0.9 : max(0.8, 1.5 - 0.08 * Double(max(0, stufe - 1)))
    }

    /// Time between two new pixels before the Rauschkönig. Longer than before A1 (1,0 − 0,1·(Stufe − 1), at least
    /// 0,45 s), so the 20 pixels take 40 to 50 s together with his phases (Konzept B.1).
    public static func abwehrNachschub(stufe: Int) -> Double {
        max(0.9, 1.3 - 0.08 * Double(max(0, stufe - 1)))
    }

    /// Share of special enemies among new pixels (Konzept C.2): 20 % on level 1 and 2 (only from the 6th pixel),
    /// 30 % on level 3, 40 % on level 4, 50 % from level 5.
    public static func abwehrSonderAnteil(stufe: Int) -> Double {
        switch stufe {
        case ...2: 0.2
        case 3: 0.3
        case 4: 0.4
        default: 0.5
        }
    }

    // MARK: Defence

    fileprivate mutating func abwehrSchritt(dt: Double, eingabe: PlingyEingabe) {
        // A phase change holds the picture for a moment (Konzept D.1); the effects run on in the frame.
        if abwehr.halt > 0 {
            abwehr.halt = max(0, abwehr.halt - dt)
            return
        }
        var bericht = Abwehr.Bericht()
        abwehr.schritt(dt: dt, zielX: eingabe.zielX, tipp: eingabe.tipp, stufe: stufe,
                       zufall: &zufall, effekte: &effekte, bericht: &bericht, ruhig: ruhig)
        if eingabe.tipp { ereignisse.append(.schlag) }
        if bericht.punkte > 0 {
            punkte += bericht.punkte
            ereignisse.append(.ziegel)
        }
        if bericht.harterTreffer { ereignisse.append(.harterZiegel) }
        if bericht.itemGenommen { ereignisse.append(.itemGenommen) }
        if bericht.itemAbgelaufen { ereignisse.append(.itemAbgelaufen) }
        if bericht.schildGebrochen { ereignisse.append(.schildGebrochen) }
        if bericht.welle { ereignisse.append(.horde) }
        if bericht.neueArt { ereignisse.append(.sonderGegner) }
        if bericht.bossGetroffen {
            ereignisse.append(.bossTreffer)
            if !ruhig { effekte.wackle(staerke: 0.5) }
        }
        if bericht.phasenWechsel {
            ereignisse.append(.bossPhase)
            abwehr.halt = Abwehr.haltDauer
            if !ruhig { effekte.wackle(staerke: 1.0) }
        }
        if bericht.verloren { lebenVerlust() }
        if bericht.bossBesiegt {
            punkte += 5
            ereignisse.append(.bossBesiegt)
            effekte.regen(starten: 1.2)
            beginneWechsel(zu: .durchbruch)
            return
        }
        if abwehr.boss == nil, abwehr.fortschritt >= Self.schwelleAbwehr {
            abwehr.bossErscheinen(stufe: stufe)
            effekte.regen(starten: 1.0)
        }
    }

    // MARK: Defence state

    public nonisolated struct Gegner: Sendable, Equatable, Codable {
        /// The kinds of the defence (Konzept C.2). `teil` is one half of a split Zwilling.
        public nonisolated enum Art: String, Sendable, Equatable, Codable, CaseIterable {
            case spam, zickzack, klotz, zwilling, teil, stoerer

            /// The new enemies in the order they unlock.
            public static let sonderArten: [Art] = [.zickzack, .klotz, .zwilling, .stoerer]

            /// First level the kind appears on.
            public var abStufe: Int {
                switch self {
                case .spam, .zickzack, .teil: 1
                case .klotz: 3
                case .zwilling: 4
                case .stoerer: 5
                }
            }

            public var treffer: Int { self == .klotz ? 3 : self == .stoerer ? 2 : 1 }

            /// Points for the kill (the Zwilling's hit only splits it and gives one).
            public var punkte: Int { self == .klotz ? 3 : self == .zickzack || self == .stoerer ? 2 : 1 }

            public var groesse: (breite: Double, hoehe: Double) {
                switch self {
                case .spam: (8, 6)
                case .zickzack, .teil: (6, 6)
                case .klotz: (11, 8.5)
                case .zwilling, .stoerer: (8.5, 6)
                }
            }

            /// Share of the level's fall speed.
            public var tempo: Double { self == .klotz ? 0.6 : 1 }
        }

        public var x: Double
        public var y: Double
        public var breite: Double
        public var hoehe: Double
        /// Cyan or magenta spam pixel.
        public var magenta: Bool
        public var art: Art = .spam
        /// Hits it still takes.
        public var treffer = 1
        /// Zickzack: time to the next side step. Störer: time to the next shot once it stands.
        public var takt = 0.0
        /// Zickzack: the column it slides to.
        public var zielX = 0.0
        /// One pixel of the storm wave (Konzept D.1).
        public var welle = false

        public init(x: Double, y: Double, breite: Double, hoehe: Double, magenta: Bool) {
            (self.x, self.y, self.breite, self.hoehe, self.magenta, zielX) = (x, y, breite, hoehe, magenta, x)
        }

        public init(art: Art, x: Double, y: Double, magenta: Bool = true) {
            self.init(x: x, y: y, breite: art.groesse.breite, hoehe: art.groesse.hoehe, magenta: magenta)
            self.art = art
            treffer = art.treffer
            takt = art == .stoerer ? Abwehr.stoererTakt : Abwehr.zickzackTakt
        }
    }

    public nonisolated struct Geschoss: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var vy: Double
        /// True for the Rauschkönig's own shots.
        public var feindlich: Bool
        /// Sideways speed: only the shots of the Rauschkönig's fan have one.
        public var vx = 0.0
        /// Durchschuss: how many further targets this shot passes through (C.2).
        public var durchschlag = 0
    }

    public nonisolated struct Boss: Sendable, Equatable, Codable {
        public var x = PlingySpiel.feldBreite / 2
        public var y = 52.0
        public var breite = 44.0
        public var hoehe = 24.0
        public var treffer = 18
        public var maxTreffer = 18
        public var schussBis = 1.4
        /// Build-up after the appearance (`auftrittDauer`, as long as every boss's arrival): no shots yet, the view
        /// scales the block in and the hit area grows with it.
        public var auftritt = Boss.auftrittDauer
        public static let auftrittDauer = PlingyEffekte.auftrittDauer
        /// 0 at the appearance, 1 once he stands.
        public var aufbau: Double { 1 - min(1, max(0, auftritt) / Self.auftrittDauer) }
        /// His size during the build-up, shared by drawing and hit area. Calm mode skips the growth (no motion):
        /// he fades in at full size.
        public func skala(ruhig: Bool) -> Double { ruhig ? 1 : 0.35 + 0.65 * aufbau }
        /// Short flicker after a hit, drawn by the view.
        public var blitz = 0.0
        /// 1, 2 or 3 (Konzept C.2); phase 3 only from level 4 (`phasen`).
        public var phase = 1
        public var phasen = 2
        /// His drift as an angle, so a faster phase changes the speed without a jump in place.
        public var winkel = 0.0
        /// Phase 2: the second shot of a salvo is due in this time (negative: none waiting).
        public var salveBis = -1.0
        /// Phase 2: time to the next call of two spam pixels.
        public var rufBis = 0.0
        /// White flash of the crown after a hit in the weak spot.
        public var kroneBlitz = 0.0

        /// Below these shares of his hits the next phase begins.
        public static let schwellen = [0.5, 0.2]
        /// Half the width of the crown (Konzept C.2: the middle 4 units).
        public static let kroneHalb = 2.0

        /// The phase that belongs to the hits he still has.
        public static func phase(treffer: Int, maxTreffer: Int, phasen: Int) -> Int {
            let anteil = Double(treffer) / Double(max(1, maxTreffer))
            if phasen >= 3, anteil < schwellen[1] { return 3 }
            return anteil < schwellen[0] ? 2 : 1
        }

        /// How far he drifts from the middle to each side.
        static func drift(breite: Double) -> Double { PlingySpiel.feldBreite / 2 - breite / 2 - 6 }

        /// The thresholds this Rauschkönig has, as shares of his hits (for the boss bar).
        public var schwellen: [Double] { Array(Self.schwellen.prefix(phasen - 1)) }

        /// The crown counts double once he stands; during the build-up he has none yet.
        public func inKrone(x schussX: Double) -> Bool { auftritt <= 0 && abs(schussX - x) <= Self.kroneHalb }
    }

    public nonisolated struct Abwehr: Sendable, Equatable, Codable {
        public internal(set) var x = 50.0
        public internal(set) var schussBis = 0.0
        public internal(set) var gegner: [Gegner] = []
        public internal(set) var geschosse: [Geschoss] = []
        public internal(set) var boss: Boss?
        public internal(set) var fortschritt = 0
        var spawnBis = 0.8
        /// Pixels that have entered the field so far (the special kinds come only from the 6th on level 1).
        public internal(set) var erschienen = 0
        /// Special kinds this defence has already shown (each is announced once).
        public internal(set) var gesehen: [String] = []
        /// The hold after a phase change.
        public internal(set) var halt = 0.0
        /// A2: Funde, Wirkzeiten, Schild, Trefferserie und Sturmwelle (C.2/D.1).
        public internal(set) var hilfen = Hilfen()

        static let haltDauer = 0.25
        static let zickzackTakt = 0.9
        static let zickzackSchritt = 12.0
        static let zickzackTempo = 40.0
        static let stoererHoehe = 60.0
        static let stoererTakt = 2.0
        static let stoererSchuss = 60.0
        static let teilAbstand = 10.0
        static let bossSchuss = 52.0
        static let salveAbstand = 0.25
        static let rufTakt = 4.0
        static let rufAbstand = 26.0
        static let faecherWinkel = 18.0
        static let faecherTakt = 1.3

        /// What one step brought, for the game's points, events and lives.
        struct Bericht {
            var punkte = 0
            var verloren = false, harterTreffer = false, neueArt = false
            var bossBesiegt = false, bossGetroffen = false, phasenWechsel = false
            var itemGenommen = false, itemAbgelaufen = false, schildGebrochen = false, welle = false
        }

        mutating func getroffen() {
            serieReissen()
            gegner = []
            geschosse = []
            schussBis = 0.4
            if var boss { (boss.salveBis, boss.rufBis) = (-1, max(boss.rufBis, 2)); self.boss = boss }
        }

        mutating func bossErscheinen(stufe: Int) {
            let treffer = PlingySpiel.abwehrBossTreffer(stufe: stufe)
            boss = Boss(x: PlingySpiel.feldBreite / 2, treffer: treffer, maxTreffer: treffer)
            boss?.phasen = stufe >= 4 ? 3 : 2
            // Sturmrunde (Konzept D.2 Nr. 3): der Rauschkönig beginnt in Phase 2, mit derselben Schonfrist vor dem
            // ersten Pixelruf wie nach einem Phasenwechsel. Ohne sie verlor selbst der Bot 1,75 Leben.
            if hilfen.rundenwerte?.sturm == true { boss?.phase = 2; boss?.rufBis = 2 }
            geschosse.removeAll { $0.feindlich }
            // A Störer would stand inside his body, out of reach of every shot: it leaves with his arrival.
            gegner.removeAll { $0.art == .stoerer }
        }

        /// Three shots with ±18° (phase 3).
        static func faecher(x: Double, y: Double) -> [Geschoss] {
            [-faecherWinkel, 0, faecherWinkel].map { grad in
                let bogen = grad * .pi / 180
                return Geschoss(x: x, y: y, vy: bossSchuss * cos(bogen), feindlich: true, vx: bossSchuss * sin(bogen))
            }
        }

        /// The kind of the next pixel from the field's rules and the seed.
        mutating func naechsteArt(stufe: Int, zufall: inout PlingyZufall) -> Gegner.Art {
            let wurf = zufall.doppel()
            let anteil = PlingySpiel.abwehrSonderAnteil(stufe: stufe)
            guard stufe > 2 || erschienen >= 5, wurf < anteil else { return .spam }
            let stoererDa = gegner.contains { $0.art == .stoerer }
            let moeglich = Gegner.Art.sonderArten.filter { $0.abStufe <= stufe && !($0 == .stoerer && stoererDa) }
            guard !moeglich.isEmpty else { return .spam }
            return moeglich[min(moeglich.count - 1, Int(zufall.doppel() * Double(moeglich.count)))]
        }

        mutating func schritt(dt: Double, zielX: Double?, tipp: Bool, stufe: Int,
                              zufall: inout PlingyZufall, effekte: inout PlingyEffekte,
                              bericht: inout Bericht, ruhig: Bool = false) {
            if let zielX { x = min(max(zielX, 9), PlingySpiel.feldBreite - 9) }

            // Automatic fire: one shot per interval. A tap only brings a shot that is almost ready forward, so holding
            // the key or tapping fast can never exceed the level's rate.
            schussBis -= dt
            if tipp, schussBis > 0, schussBis <= 0.12 { schussBis = 0 }
            if schussBis <= 0 { feuer(stufe: stufe) }

            spawnBis -= dt
            if boss == nil, fortschritt < PlingySpiel.schwelleAbwehr, spawnBis <= 0 {
                let art = naechsteArt(stufe: stufe, zufall: &zufall)
                let neuX = 10 + 80 * zufall.doppel()
                gegner.append(Gegner(art: art, x: neuX, y: -6, magenta: art != .spam || zufall.doppel() < 0.5))
                erschienen += 1
                if art != .spam, !gesehen.contains(art.rawValue) {
                    gesehen.append(art.rawValue)
                    bericht.neueArt = true
                }
                spawnBis = PlingySpiel.abwehrNachschub(stufe: stufe)
            }

            wirkzeitenSchritt(dt: dt, bericht: &bericht)
            wellenSchritt(dt: dt, bericht: &bericht)
            fundeSchritt(dt: dt, plingyX: x, stufe: stufe, bericht: &bericht)
            gegnerBewegen(dt: dt, stufe: stufe, zufall: &zufall)
            schuesseBewegen(dt: dt, stufe: stufe, zufall: &zufall, effekte: &effekte, bericht: &bericht, ruhig: ruhig)

            // Enemies that reach the floor cost a life — checked at the body's edge, not in a fixed band.
            if let index = gegner.firstIndex(where: { $0.y + $0.hoehe / 2 > PlingySpiel.feldHoehe - 4 }) {
                gegner.remove(at: index)
                bericht.verloren = true
            }

            bossSchritt(dt: dt, stufe: stufe)

            // Enemy shots that reach Plingy were already handled above, shot by shot.
            geschosse.removeAll { $0.y < -8 || $0.y > PlingySpiel.feldHoehe + 8 || $0.x < -8
                || $0.x > PlingySpiel.feldBreite + 8 }
        }

        private mutating func gegnerBewegen(dt: Double, stufe: Int, zufall: inout PlingyZufall) {
            let fallTempo = PlingySpiel.abwehrFallTempo(stufe: stufe)
            for index in gegner.indices {
                var g = gegner[index]
                switch g.art {
                case .stoerer:
                    if g.y < Self.stoererHoehe {
                        g.y = min(Self.stoererHoehe, g.y + fallTempo * dt)
                    } else {
                        // It stands and fires straight down; the view blinks its muzzle in the last half second.
                        g.takt -= dt
                        if g.takt <= 0 {
                            geschosse.append(Geschoss(x: g.x, y: g.y + g.hoehe / 2, vy: Self.stoererSchuss,
                                                      feindlich: true))
                            g.takt = Self.stoererTakt
                        }
                    }
                case .zickzack:
                    g.y += fallTempo * dt
                    g.takt -= dt
                    if g.takt <= 0 {
                        g.takt = Self.zickzackTakt
                        var richtung: Double = zufall.doppel() < 0.5 ? -1 : 1
                        if g.x + richtung * Self.zickzackSchritt > 92 || g.x + richtung * Self.zickzackSchritt < 8 {
                            richtung = -richtung
                        }
                        g.zielX = g.x + richtung * Self.zickzackSchritt
                    }
                    let weg = g.zielX - g.x
                    g.x += max(-Self.zickzackTempo * dt, min(Self.zickzackTempo * dt, weg))
                default:
                    g.y += fallTempo * g.art.tempo * dt
                }
                gegner[index] = g
            }
        }

        // Shots move and are swept against their targets, so no shot can jump over a body between two frames.
        private mutating func schuesseBewegen(dt: Double, stufe: Int, zufall: inout PlingyZufall,
                                              effekte: inout PlingyEffekte, bericht: inout Bericht, ruhig: Bool) {
            var neueGeschosse: [Geschoss] = []
            for var schuss in geschosse {
                let dx = schuss.vx * dt
                let dy = schuss.vy * dt
                var verbraucht = false
                if schuss.feindlich {
                    // An enemy shot on Plingy's body (a real rectangle, not a y-band).
                    // Gleiche Fläche wie die gezeichnete hochkante Figur (`schlaeger(hochkant:)`: x ± 4,
                    // y 150…160). Vorher war die Fläche 20×16 und lag 4–10 Einheiten zu tief, sodass sichtbar
                    // vorbeigehende Schüsse ein Leben kosteten.
                    let koerper = PlingyKollision.Rechteck(x: x - 4, y: 150, breite: 8, hoehe: 10)
                    if PlingyKollision.sweep(x: schuss.x, y: schuss.y, radius: 1.5,
                                             dx: dx, dy: dy, gegen: koerper) != nil {
                        if hilfen.schild {
                            hilfen.schild = false
                            bericht.schildGebrochen = true
                        } else {
                            bericht.verloren = true
                            serieReissen()
                        }
                        effekte.splitter(x: schuss.x, y: 162, anzahl: 5, zufall: &zufall, gross: false)
                        continue
                    }
                } else if bossTreffen(schuss, dy: dy, effekte: &effekte, bericht: &bericht, ruhig: ruhig)
                    || gegnerTreffen(&schuss, dy: dy, stufe: stufe, zufall: &zufall, effekte: &effekte,
                                     bericht: &bericht) {
                    verbraucht = true
                }
                schuss.x += dx
                schuss.y += dy
                if !verbraucht, !schuss.feindlich, schuss.y < -8 { serieReissen() }
                if !verbraucht, schuss.y > -8, schuss.y < PlingySpiel.feldHoehe + 8 {
                    neueGeschosse.append(schuss)
                }
            }
            geschosse = neueGeschosse
        }

        /// The Rauschkönig first: he is the big, obvious target. A hit in the crown counts double.
        private mutating func bossTreffen(_ schuss: Geschoss, dy: Double, effekte: inout PlingyEffekte,
                                          bericht: inout Bericht, ruhig: Bool) -> Bool {
            guard var aktuellerBoss = boss else { return false }
            // The view draws the Rauschkönig growing during his build-up; the hit area grows with it.
            let skala = aktuellerBoss.skala(ruhig: ruhig)
            let koerper = PlingyKollision.Rechteck(x: aktuellerBoss.x - aktuellerBoss.breite * skala / 2,
                                                   y: aktuellerBoss.y - aktuellerBoss.hoehe * skala / 2,
                                                   breite: aktuellerBoss.breite * skala,
                                                   hoehe: aktuellerBoss.hoehe * skala)
            guard PlingyKollision.sweep(x: schuss.x, y: schuss.y, radius: 1.5, dx: 0, dy: dy, gegen: koerper) != nil
            else { return false }
            let krone = aktuellerBoss.inKrone(x: schuss.x)
            aktuellerBoss.treffer -= krone ? 2 : 1
            trefferSerie()
            bericht.punkte += punkte(krone ? 2 : 1)
            aktuellerBoss.blitz = 0.18
            if krone { aktuellerBoss.kroneBlitz = 0.18 }
            bericht.bossGetroffen = true
            effekte.trefferBlitz(x: schuss.x, y: schuss.y, breite: krone ? 14 : 10, hoehe: 8, magenta: !krone)
            if aktuellerBoss.treffer <= 0 {
                boss = nil
                bericht.bossBesiegt = true
                return true
            }
            let phase = Boss.phase(treffer: aktuellerBoss.treffer, maxTreffer: aktuellerBoss.maxTreffer,
                                   phasen: aktuellerBoss.phasen)
            if phase > aktuellerBoss.phase {
                aktuellerBoss.phase = phase
                aktuellerBoss.rufBis = min(aktuellerBoss.rufBis > 0 ? aktuellerBoss.rufBis : 2, 2)
                if phase >= 3 { aktuellerBoss.salveBis = -1 }
                bericht.phasenWechsel = true
            }
            boss = aktuellerBoss
            return true
        }

        private mutating func gegnerTreffen(_ schuss: inout Geschoss, dy: Double, stufe: Int,
                                            zufall: inout PlingyZufall, effekte: inout PlingyEffekte,
                                            bericht: inout Bericht) -> Bool {
            for gegnerIndex in gegner.indices {
                var getroffener = gegner[gegnerIndex]
                let koerper = PlingyKollision.Rechteck(x: getroffener.x - getroffener.breite / 2,
                                                       y: getroffener.y - getroffener.hoehe / 2,
                                                       breite: getroffener.breite, hoehe: getroffener.hoehe)
                guard PlingyKollision.sweep(x: schuss.x, y: schuss.y, radius: 1.5,
                                            dx: 0, dy: dy, gegen: koerper) != nil else { continue }
                getroffener.treffer -= 1
                trefferSerie()
                effekte.trefferBlitz(x: getroffener.x, y: getroffener.y, breite: getroffener.breite,
                                     hoehe: getroffener.hoehe, magenta: getroffener.magenta)
                if getroffener.treffer > 0 {
                    // The Klotz cracks, the Störer flinches: one hit less, no kill yet.
                    gegner[gegnerIndex] = getroffener
                    bericht.harterTreffer = true
                    return true
                }
                gegner.remove(at: gegnerIndex)
                bericht.punkte += punkte(getroffener.art.punkte)
                // A Zwilling counts once: its halves bring points, not progress towards the Rauschkönig.
                if boss == nil, getroffener.art != .teil, !getroffener.welle { fortschritt += 1 }
                if getroffener.welle {
                    wellePunktGefallen(x: getroffener.x, y: getroffener.y)
                } else if getroffener.art != .teil, let item = itemWurf(stufe: stufe, zufall: &zufall) {
                    hilfen.funde.append(Fund(x: getroffener.x, y: getroffener.y, item: item))
                }
                if schuss.durchschlag > 0 {
                    schuss.durchschlag -= 1
                    return false
                }
                effekte.splitter(x: getroffener.x, y: getroffener.y, anzahl: 4, zufall: &zufall, gross: false)
                if getroffener.art == .zwilling {
                    // It splits into two halves that fall on beside each other.
                    for seite in [-1.0, 1.0] {
                        let teilX = min(92, max(8, getroffener.x + seite * Self.teilAbstand))
                        gegner.append(Gegner(art: .teil, x: teilX, y: getroffener.y))
                    }
                }
                return true
            }
            return false
        }

        /// The Rauschkönig drifts and shoots once his build-up is done: single shots, then salvos and called pixels
        /// (phase 2), then a fan instead of both (phase 3).
        private mutating func bossSchritt(dt: Double, stufe: Int) {
            guard var b = boss else { return }
            if b.auftritt > 0 {
                b.auftritt = max(0, b.auftritt - dt)
            } else {
                let mund = b.y + b.hoehe / 2
                b.schussBis -= dt
                if b.schussBis <= 0 {
                    let versatz = b.winkel.truncatingRemainder(dividingBy: 2 * .pi) < .pi ? -12.0 : 12.0
                    if b.phase >= 3 {
                        geschosse += Self.faecher(x: b.x, y: mund)
                    } else {
                        geschosse.append(Geschoss(x: b.x + versatz, y: mund, vy: Self.bossSchuss, feindlich: true))
                        if b.phase == 2 {
                            b.salveBis = Self.salveAbstand
                        }
                    }
                    // The fan carries three shots; it comes less often than a single shot.
                    b.schussBis = PlingySpiel.abwehrBossTakt(stufe: stufe) * (b.phase >= 3 ? Self.faecherTakt : 1)
                }
                if b.salveBis >= 0 {
                    b.salveBis -= dt
                    if b.salveBis < 0 {
                        // The salvo's second shot aims at Plingy, as far as it can leave his body.
                        let zielX = min(b.x + b.breite / 2, max(b.x - b.breite / 2, x))
                        geschosse.append(Geschoss(x: zielX, y: mund, vy: Self.bossSchuss, feindlich: true))
                    }
                }
                // Phase 2 calls pixels; in phase 3 the fan takes their place.
                if b.phase == 2 {
                    b.rufBis -= dt
                    if b.rufBis <= 0 {
                        // Beside his body, away from the columns his own shots fall in.
                        for seite in [-1.0, 1.0] {
                            gegner.append(Gegner(art: .spam, x: min(92, max(8, b.x + seite * Self.rufAbstand)),
                                                 y: b.y))
                        }
                        b.rufBis = Self.rufTakt
                    }
                }
            }
            b.winkel += dt * 0.9 * (b.phase >= 2 ? 1.4 : 1)
            b.x = PlingySpiel.feldBreite / 2 + sin(b.winkel) * Boss.drift(breite: b.breite)
            b.blitz = max(0, b.blitz - dt)
            b.kroneBlitz = max(0, b.kroneBlitz - dt)
            boss = b
        }
    }
}

// MARK: - Duldsame Dekodierung

/// Stände von vor A1 kennen die neuen Felder nicht; sie bekommen ihre Startwerte, der Modus läuft weiter.
private extension KeyedDecodingContainer {
    func wert<T: Decodable>(_ schluessel: Key, _ standard: T) throws -> T {
        try decodeIfPresent(T.self, forKey: schluessel) ?? standard
    }
}

extension PlingySpiel.Gegner {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y),
                  breite: try c.decode(Double.self, forKey: .breite), hoehe: try c.decode(Double.self, forKey: .hoehe),
                  magenta: try c.decode(Bool.self, forKey: .magenta))
        art = try c.wert(.art, .spam)
        treffer = try c.wert(.treffer, art.treffer)
        takt = try c.wert(.takt, 0)
        zielX = try c.wert(.zielX, x)
        welle = try c.wert(.welle, false)
    }
}

extension PlingySpiel.Geschoss {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y),
                  vy: try c.decode(Double.self, forKey: .vy), feindlich: try c.decode(Bool.self, forKey: .feindlich),
                  vx: try c.wert(.vx, 0))
        durchschlag = try c.wert(.durchschlag, 0)
    }
}

extension PlingySpiel.Boss {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        x = try c.wert(.x, x)
        y = try c.wert(.y, y)
        breite = try c.wert(.breite, breite)
        hoehe = try c.wert(.hoehe, hoehe)
        treffer = try c.wert(.treffer, treffer)
        maxTreffer = try c.wert(.maxTreffer, maxTreffer)
        schussBis = try c.wert(.schussBis, schussBis)
        auftritt = try c.wert(.auftritt, auftritt)
        blitz = try c.wert(.blitz, 0)
        phasen = try c.wert(.phasen, 2)
        phase = try c.wert(.phase, Self.phase(treffer: treffer, maxTreffer: maxTreffer, phasen: phasen))
        // Before A1 he drifted by time; his angle is taken from where he stood, so he does not jump.
        let seite = (x - PlingySpiel.feldBreite / 2) / Self.drift(breite: breite)
        winkel = try c.wert(.winkel, asin(min(1, max(-1, seite))))
        salveBis = try c.wert(.salveBis, -1)
        rufBis = try c.wert(.rufBis, 0)
        kroneBlitz = try c.wert(.kroneBlitz, 0)
    }
}

extension PlingySpiel.Abwehr {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        x = try c.wert(.x, x)
        schussBis = try c.wert(.schussBis, 0)
        gegner = try c.wert(.gegner, [])
        geschosse = try c.wert(.geschosse, [])
        boss = try c.decodeIfPresent(PlingySpiel.Boss.self, forKey: .boss)
        fortschritt = try c.wert(.fortschritt, 0)
        spawnBis = try c.wert(.spawnBis, spawnBis)
        erschienen = try c.wert(.erschienen, fortschritt)
        gesehen = try c.wert(.gesehen, [])
        halt = try c.wert(.halt, 0)
        hilfen = try c.wert(.hilfen, Hilfen())
    }
}

/// Die Abwehr als Modus: was der Spielrahmen und der Durchlauf von ihr wissen.
enum PlingyAbwehrRegeln: PlingySpielRegeln, PlingyDurchlaufRegeln {
    static let schluessel: [String] = [
        "plingy.modus.abwehr",
        "plingy.fortschritt.abwehr",
        "plingy.fortschritt.rauschkoenig",
        "plingy.einblendung.phase",
        "plingy.ansage.bossleiste",
    ] + PlingySpiel.Gegner.Art.sonderArten.map { "plingy.gegner.\($0.rawValue)" }

    static func modusStarten(_ spiel: inout PlingySpiel) { spiel.abwehr = PlingySpiel.Abwehr() }

    static func nachWechselStarten(_ spiel: inout PlingySpiel) { modusStarten(&spiel) }

    static func nachLebensverlust(_ spiel: inout PlingySpiel) { spiel.abwehr.getroffen() }

    static func schritt(_ spiel: inout PlingySpiel, dt: Double, eingabe: PlingyEingabe) {
        spiel.abwehrSchritt(dt: dt, eingabe: eingabe)
    }

    /// The first half is the defence's goal, the second the Rauschkönig.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        if let boss = lauf.spiel?.abwehr.boss {
            return 0.5 + 0.5 * (1 - Double(max(0, boss.treffer)) / Double(max(1, boss.maxTreffer)))
        }
        return 0.5 * Double(lauf.spiel?.abwehr.fortschritt ?? 0) / Double(PlingySpiel.schwelleAbwehr)
    }

    /// Won also when the goal stands without the Rauschkönig beaten; a won defence earns a star.
    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.spiel else { return false }
        lauf.punkte += fertig.punkte
        var gewonnen = bestandGeschafft
        if fertig.abwehr.boss == nil, fertig.abwehr.fortschritt >= PlingySpiel.schwelleAbwehr {
            gewonnen = true
        }
        if gewonnen { lauf.sterne.verdienen(1) }
        return gewonnen
    }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        // Ohne Simulation (hinter einer fortgesetzten Bilanz) kein Platzhalter „0/15“, sondern das Rundenergebnis.
        guard let spiel = lauf.spiel else { return PlingyRundeText.fortschrittOhneModus(lauf) }
        if let boss = spiel.abwehr.boss {
            return PlingyText.format("plingy.fortschritt.rauschkoenig", "\(max(0, boss.treffer))", "\(boss.maxTreffer)")
        }
        return PlingyText.format("plingy.fortschritt.abwehr", "\(spiel.abwehr.fortschritt)",
                                 "\(PlingySpiel.schwelleAbwehr)")
    }
}

extension PlingyAbwehrRegeln {
    /// Wirkzeiten und Gabenleiste dieses Modus im HUD (U5). A1 bringt keine Wirkung auf Zeit; die Items folgen in A2.
    static func hudInhalt(_ spiel: PlingySpiel) -> PlingyHUDInhalt { spiel.abwehr.hudInhalt }

    /// Der Tipp wirkt hier und beendet deshalb die Trefferpause.
    static let tippWirkt = true
}
