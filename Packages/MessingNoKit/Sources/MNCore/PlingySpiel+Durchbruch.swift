import Foundation

extension PlingySpiel {
    // MARK: Lab

    /// Lab and tests only: one brick per remaining-hit state, a combo and the last brick still standing.
    public mutating func labDurchbruchZiegel() {
        guard zustand == .laeuft else { return }
        springe(zu: .durchbruch, punkte: 40)
        var wand: [Ziegel] = []
        let spalten = 6
        let breite = 13.0
        for spalte in 0 ..< spalten {
            for reihe in 0 ..< 3 {
                let art: Ziegelart = reihe == 0 ? .hart : (reihe == 1 ? .glitch : .normal)
                wand.append(Ziegel(x: 5 + Double(spalte) * (breite + 1.6),
                                   y: 44 + Double(reihe) * 7,
                                   breite: breite, hoehe: 5.5,
                                   treffer: reihe == 0 ? 3 - spalte / 2 : 1, art: art))
            }
        }
        durchbruch.ziegel = wand
        for index in durchbruch.ziegel.indices { durchbruch.ziegel[index].id = index }
        durchbruch.ziegelGesamt = wand.count
        durchbruch.trefferGesamt = 7
        durchbruch.kombo = 4
        durchbruch.ballX = 50
        durchbruch.ballY = 92
        durchbruch.ballVX = 28
        durchbruch.ballVY = -88
        effekte.trefferBlitz(x: 22, y: 48, breite: 13, hoehe: 5.5, magenta: false)
        effekte.popup(x: 62, y: 40, wert: 3)
        effekte.wackle(staerke: 0.6)
    }

    /// Lab and tests only: five bricks left, one before the Kernziegel arrives.
    public mutating func labDurchbruchEndspurt() {
        guard zustand == .laeuft else { return }
        springe(zu: .durchbruch, punkte: 60)
        durchbruch.ziegel = durchbruch.ziegel.prefix(5).map { $0 }
        durchbruch.ziegelGesamt = 40
        durchbruch.trefferGesamt = 20
    }

    /// Lab and tests only: a ball at top speed with a hit flash and sparks, for the high-speed capture.
    public mutating func labHochgeschwindigkeit() {
        guard zustand == .laeuft else { return }
        springe(zu: .durchbruch, punkte: 30)
        durchbruch.temposchub = 60
        durchbruch.ballX = 50
        durchbruch.ballY = 70
        durchbruch.ballVX = 92
        durchbruch.ballVY = -132
        effekte.trefferBlitz(x: 44, y: 34, breite: 12, hoehe: 5, magenta: true)
        var rng = PlingyZufall(saat: 5)
        effekte.splitter(x: 50, y: 60, anzahl: 8, zufall: &rng, gross: true)
    }

    /// Lab and tests only: many effects at once, so a capture shows splinters, flashes and pop-ups.
    public mutating func labEffektSzene() {
        guard zustand == .laeuft else { return }
        labDurchbruchZiegel()
        var rng = PlingyZufall(saat: 9)
        for index in 0 ..< 5 {
            effekte.splitter(x: 18 + Double(index) * 14, y: 70 + Double(index % 2) * 18,
                             anzahl: 8, zufall: &rng, gross: true)
        }
        effekte.popup(x: 34, y: 60, wert: 3, text: "KOMBO")
        effekte.regen(starten: 0.9)
    }

    // MARK: Breakthrough

    mutating func durchbruchStarten() {
        durchbruch = Durchbruch()
        durchbruch.aufbauen(zufall: &zufall, stufe: stufe)
    }

    mutating func durchbruchSchritt(dt: Double, eingabe: PlingyEingabe) {
        var verloren = false
        var gewonnen = 0
        var funkeGefangen = 0
        durchbruch.schritt(dt: dt, eingabe: eingabe, stufe: stufe, zeit: zeit,
                           zufall: &zufall, effekte: &effekte, ruhig: ruhig,
                           ereignisse: &ereignisse,
                           verloren: &verloren, gewonnen: &gewonnen,
                           funkeGefangen: &funkeGefangen)
        punkte += gewonnen + funkeGefangen
        if funkeGefangen > 0 { ereignisse.append(.funke) }
        if verloren { lebenVerlust() }
        if durchbruch.istGeschafft, durchbruch.bereit, durchbruch.zeitlupeRest <= 0 {
            beginneWechsel(zu: .flug)
        }
    }

    // MARK: Breakthrough state

    public nonisolated enum Ziegelart: Sendable, Equatable, Codable {
        case normal, hart, glitch
        /// Konzept C.3: breaks its up to eight neighbours by one hit each.
        case spreng
        /// Konzept C.3: walks sideways in its own lane under the wall.
        case laeufer
        /// Konzept C.3: cannot be broken while a neighbour stands.
        case sperr
        /// Konzept C.3: throws packets that narrow the paddle.
        case werfer
        /// A brick of the Kernziegel's shield row; it moves with the core.
        case kernschild

        /// The remaining hits this kind starts with at a level.
        public func startTreffer(stufe: Int) -> Int {
            switch self {
            case .normal, .glitch, .spreng, .sperr: 1
            case .hart: stufe >= 4 ? 3 : 2
            case .kernschild: stufe >= 5 ? 2 : 1
            case .laeufer, .werfer: 2
            }
        }
    }

    public nonisolated struct Ziegel: Sendable, Equatable, Codable {
        /// Stable identity across removals, used by the pierce tracking.
        public var id: Int = 0
        public var x: Double
        public var y: Double
        public var breite: Double
        public var hoehe: Double
        public var treffer: Int
        public var art: Ziegelart
    }

    public nonisolated struct Funke: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
    }

    /// A Werfer's packet: falls straight down; caught by the paddle it narrows it, it never costs a life.
    public nonisolated struct Paket: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
    }

    /// The power-ups of Glitch bricks and the five items of C.3. Each has its own name and its own icon in the view.
    public nonisolated enum PowerUpArt: String, Sendable, Equatable, Codable, CaseIterable {
        case mehrfachball, durchschlag, breitband
        /// C.3: the paddle shoots, 6 s, two shots per tap.
        case laser
        /// C.3: throws the ball back from the floor once, holds until triggered.
        case fangnetz
        /// C.3: the ball sticks to the paddle and starts on a tap, 8 s.
        case magnet
        /// C.3: every hit counts double, 5 s.
        case glutball
        /// C.3: the ball runs slower, 5 s.
        case zeitlupe

        public var name: String {
            switch self {
            case .mehrfachball: PlingyText.wert("plingy.powerup.mehrfachball")
            case .durchschlag: PlingyText.wert("plingy.powerup.durchschlag")
            case .breitband: PlingyText.wert("plingy.powerup.breitband")
            case .laser: PlingyText.wert("plingy.powerup.laser")
            case .fangnetz: PlingyText.wert("plingy.powerup.fangnetz")
            case .magnet: PlingyText.wert("plingy.powerup.magnet")
            case .glutball: PlingyText.wert("plingy.powerup.glutball")
            case .zeitlupe: PlingyText.wert("plingy.powerup.zeitlupe")
            }
        }
    }

    public nonisolated struct PowerUp: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var art: PowerUpArt
    }

    public nonisolated struct Ball: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var vx: Double
        public var vy: Double
        /// While „Durchschlag“ runs: every brick the packet is currently passing through. They are ignored until the
        /// packet has left them, so one pass can never count the same brick twice – and hitting the next brick does
        /// not make an earlier neighbour hittable again.
        public var durchdrungen: Set<Int> = []
    }

    public nonisolated struct Durchbruch: Sendable, Equatable, Codable {
        public internal(set) var x = 50.0
        public internal(set) var breite = 23.0
        public internal(set) var breiteBis = 0.0
        public internal(set) var baelle: [Ball] = [Ball(x: 50, y: 120, vx: Durchbruch.ballVX, vy: Durchbruch.ballVY)]
        public internal(set) var ziegel: [Ziegel] = []
        public internal(set) var funken: [Funke] = []
        public internal(set) var powerUps: [PowerUp] = []
        public internal(set) var gefangen = 0
        public internal(set) var ziegelGesamt = 0
        public internal(set) var trefferGesamt = 0
        public internal(set) var kombo = 0
        public internal(set) var bestKombo = 0
        public internal(set) var durchschlagBis = 0.0
        public internal(set) var temposchub = 0.0
        public internal(set) var zeitlupeRest = 0.0
        /// Cycles through the power-ups so every Glitch brick brings a known, testable drop.
        public internal(set) var naechstesPowerUp = 0
        /// The power-up caught last, so the view can announce its name.
        public internal(set) var letzterPowerUp: PowerUpArt?
        /// True once the wall was set up; guards the "wall empty" rule against the first frame.
        var bereit = false
        /// The Kernziegel (C.3): appears once only `kernAb` bricks stand; beating it ends the mode.
        public internal(set) var kern: Kern?
        public internal(set) var kernBesiegt = false
        /// The Werfer's falling packets and the time to its next throw.
        public internal(set) var pakete: [Paket] = []
        public internal(set) var werferIn = Durchbruch.werferTakt
        /// The Läufer's direction (−1 or 1), from the seed.
        public internal(set) var laeuferRichtung = 1.0
        /// While above 0, a packet has narrowed the paddle to `schmalFaktor`.
        public internal(set) var schmalRest = 0.0
        /// While above 0, a new packet rests on the paddle; a tap or the end of the time serves it.
        public internal(set) var aufschlag = 0.0
        /// Returns since the last hit on a brick or the core: every empty return makes the aim help stronger.
        public internal(set) var leerlauf = 0
        /// C.3 items: seconds left of Laser, Magnetschläger, Glutball and Zeitlupe.
        public internal(set) var laserRest = 0.0
        public internal(set) var magnetRest = 0.0
        public internal(set) var glutRest = 0.0
        public internal(set) var bremseRest = 0.0
        /// The Laser's shots still to fire and the time to the next one (Takt 0,35 s).
        public internal(set) var laserSchuesse = 0
        public internal(set) var laserTakt = 0.0
        /// The Fangnetz holds until it throws one ball back from the floor.
        public internal(set) var fangnetz = false
        /// Paddle contacts since the last start or life: each one makes the ball 3 % faster, up to 40 %.
        public internal(set) var schlaegerKontakte = 0
        var rundenwerte: PlingyRundenwerte?

        // Compatibility accessors for the tests and the lab: the first ball is the main packet.
        public var ballX: Double {
            get { baelle.first?.x ?? 0 }
            set { if baelle.isEmpty { baelle = [Ball(x: newValue, y: 120, vx: Self.ballVX, vy: Self.ballVY)] } else { baelle[0].x = newValue } }
        }

        public var ballY: Double {
            get { baelle.first?.y ?? 0 }
            set { if baelle.isEmpty { baelle = [Ball(x: 50, y: newValue, vx: Self.ballVX, vy: Self.ballVY)] } else { baelle[0].y = newValue } }
        }

        public var ballVX: Double {
            get { baelle.first?.vx ?? 0 }
            set { if baelle.isEmpty { baelle = [Ball(x: 50, y: 120, vx: newValue, vy: -72)] } else { baelle[0].vx = newValue } }
        }

        public var ballVY: Double {
            get { baelle.first?.vy ?? 0 }
            set { if baelle.isEmpty { baelle = [Ball(x: 50, y: 120, vx: 40, vy: newValue)] } else { baelle[0].vy = newValue } }
        }

        public static let reihen = 3
        /// The packet's base speed. B.2 lets it grow by 3 % per paddle contact up to +40 %, so the base is calmer
        /// than the old fixed 100: the mean over a Durchgang stays at the 40–50 s of B.1.
        static let ballVY = -92.0
        static let ballVX = 45.0
        /// The paddle's plane and the most a return may lean sideways.
        static let schlaegerY = 158.0
        static let ballVXGrenze = 90.0
        /// The most the aim help may turn a return towards the Kernziegel, and the push the pendulum gives a hit.
        static func kernZielhilfe(stufe: Int) -> Double { 16 - 2 * Double(min(max(stufe, 1), 6) - 1) }
        static let kernStoss = 25.0
        /// Empty returns in a row after which a return heads straight for a goal.
        static let rettungAb = 3
        /// In the core fight the rescue comes one return earlier: only a hit on the core counts there.
        static let kernRettungAb = 2
        /// The least sideways speed a return leaves the paddle with, by level.
        static func seitwaertsBoden(stufe: Int) -> Double { 44 + 6 * Double(min(max(stufe, 1), 6)) }
        /// The ball's speed by level: higher levels play faster. Balanced so that the bot's Durchgang lasts 40–50 s
        /// on every level (B.1, measured with 96 and 384 seeds).
        static func stufenTempo(stufe: Int) -> Double { 0.95 + 0.036 * Double(min(max(stufe, 1), 6) - 1) }

        /// The paddle's width right now: narrowed by a Werfer's packet.
        public var wirkBreite: Double { schmalRest > 0 ? breite * Self.schmalFaktor : breite }

        /// Bricks of the wall still standing; the core's shield row does not count.
        public var stehend: Int { ziegel.reduce(0) { $0 + ($1.art == .kernschild ? 0 : 1) } }

        /// A wall of more than `kernAb` bricks ends with the Kernziegel; smaller walls (lab, tests) end when empty.
        public var kernFolgt: Bool { ziegelGesamt > Self.kernAb }

        /// The mode's goal: the Kernziegel beaten, or a wall without core cleared.
        var istGeschafft: Bool { kernBesiegt || (kern == nil && ziegel.isEmpty) }

        mutating func ballNeu(zufall: inout PlingyZufall) {
            baelle = [Ball(x: x, y: Self.schlaegerY - 2 - PlingyKollision.herausTiefe,
                           vx: zufall.doppel() < 0.5 ? -34 : 34, vy: Self.ballVY)]
            aufschlag = Self.aufschlagDauer
            kombo = komboStart
            temposchub = 0
            schlaegerKontakte = 0
        }

        /// The ball's speed factor. C.3/D.1: every paddle contact adds 3 %, capped at 40 %; a lost life resets it.
        /// The endgame push when few bricks are left stays on top, as does the laboratory's tempo push.
        public var tempoFaktor: Double {
            let grund = 1 + min(0.40, 0.03 * Double(schlaegerKontakte))
            let endspurt = kern == nil && ziegel.count <= max(3, ziegelGesamt / 6)
            let temposchubTeil = 1 + min(0.35, temposchub * 0.002)
            let bremse = bremseRest > 0 ? Self.bremseFaktor : 1
            return grund * (endspurt ? 1.18 : 1) * temposchubTeil * bremse
        }

        mutating func schritt(dt: Double, eingabe: PlingyEingabe, stufe: Int, zeit: Double,
                              zufall: inout PlingyZufall, effekte: inout PlingyEffekte, ruhig: Bool,
                              ereignisse: inout [PlingyEreignis],
                              verloren: inout Bool, gewonnen: inout Int, funkeGefangen: inout Int) {
            if let zielX = eingabe.zielX {
                x = min(max(zielX, wirkBreite / 2 + 1), PlingySpiel.feldBreite - wirkBreite / 2 - 1)
            }
            if zeit > breiteBis { breite = 23 }
            if schmalRest > 0 { schmalRest = max(0, schmalRest - dt) }
            if laserRest > 0 { laserRest = max(0, laserRest - dt) }
            if magnetRest > 0 { magnetRest = max(0, magnetRest - dt) }
            if glutRest > 0 { glutRest = max(0, glutRest - dt) }
            if bremseRest > 0 { bremseRest = max(0, bremseRest - dt) }
            laserSchritt(dt: dt, eingabe: eingabe, stufe: stufe, zufall: &zufall,
                         effekte: &effekte, ereignisse: &ereignisse, gewonnen: &gewonnen, ruhig: ruhig)

            // The last hit brings a short slow-motion moment — calm mode skips it.
            var dtBall = dt
            if zeitlupeRest > 0 {
                zeitlupeRest = max(0, zeitlupeRest - dt)
                if !ruhig { dtBall = dt * 0.35 }
            }
            if temposchub > 0 { temposchub = max(0, temposchub - dt) }

            laeuferBewegen(dt: dtBall)
            kernBewegen(dt: dtBall, stufe: stufe, ereignisse: &ereignisse)
            bewegteKoerperSchiebenBaelle()

            // A served packet rests on the paddle until a tap or the end of its time.
            if aufschlag > 0, baelle.count == 1 {
                aufschlag = eingabe.tipp ? 0 : max(0, aufschlag - dt)
                baelle[0].x = x
                baelle[0].y = Self.schlaegerY - 2 - PlingyKollision.herausTiefe
                if aufschlag > 0 {
                    nachBaellen(dt: dt, stufe: stufe, zeit: zeit, zufall: &zufall, effekte: &effekte,
                                ereignisse: &ereignisse, gewonnen: &gewonnen, funkeGefangen: &funkeGefangen)
                    return
                }
                baelle[0].vy = Self.ballVY
            } else {
                aufschlag = 0
            }

            let tempo = tempoFaktor * Self.stufenTempo(stufe: stufe)
            var verloreneBaelle = 0
            for index in baelle.indices {
                var ball = baelle[index]
                ballBewegen(&ball, dt: dtBall, tempo: tempo, stufe: stufe, zeit: zeit, zufall: &zufall,
                            effekte: &effekte, ereignisse: &ereignisse, gewonnen: &gewonnen, ruhig: ruhig)
                baelle[index] = ball
                if ball.y > PlingySpiel.feldHoehe - 1 { verloreneBaelle += 1 }
            }
            if zeitlupeRest > 0 {
                // The goal is already reached: the closing slow-motion must not cost a life.
                for index in baelle.indices where baelle[index].y > PlingySpiel.feldHoehe - 1 {
                    baelle[index].y = PlingySpiel.feldHoehe - 1
                    baelle[index].vy = -abs(baelle[index].vy)
                }
            } else if verloreneBaelle > 0 {
                // C.3 „Fangnetz“: it throws the ball back from the floor once and is used up by doing so.
                let alleUnten = baelle.allSatisfy { $0.y > PlingySpiel.feldHoehe - 1 }
                baelle.removeAll { $0.y > PlingySpiel.feldHoehe - 1 }
                if baelle.isEmpty, fangnetz, alleUnten {
                    fangnetz = false
                    baelle = [Ball(x: x, y: PlingySpiel.feldHoehe - 4, vx: 34, vy: -abs(Self.ballVY))]
                    aufschlag = 0
                    ereignisse.append(.schildGebrochen)
                    effekte.trefferBlitz(x: x, y: PlingySpiel.feldHoehe - 4, breite: 12, hoehe: 3, magenta: false)
                } else if baelle.isEmpty {
                    verloren = true
                    kombo = komboStart
                    ballNeu(zufall: &zufall)
                }
            }
            nachBaellen(dt: dt, stufe: stufe, zeit: zeit, zufall: &zufall, effekte: &effekte,
                        ereignisse: &ereignisse, gewonnen: &gewonnen, funkeGefangen: &funkeGefangen)
        }

        /// Everything after the balls: the Werfer's packets, falling power-ups and sparks.
        private mutating func nachBaellen(dt: Double, stufe: Int, zeit: Double, zufall: inout PlingyZufall,
                                          effekte: inout PlingyEffekte, ereignisse: inout [PlingyEreignis],
                                          gewonnen: inout Int, funkeGefangen: inout Int) {
            werferSchritt(dt: dt, effekte: &effekte, ereignisse: &ereignisse)

            // Falling power-ups: swept against the paddle so a fast capsule cannot skip it.
            var offenePowerUps: [PowerUp] = []
            for powerUp in powerUps {
                var fallend = powerUp
                fallend.y += 34 * dt
                let koerper = PlingyKollision.Rechteck(x: x - wirkBreite / 2, y: 150, breite: wirkBreite, hoehe: 10)
                if PlingyKollision.sweep(x: fallend.x, y: fallend.y - 2, radius: 2.5,
                                         dx: 0, dy: 34 * dt, gegen: koerper) != nil {
                    powerUpAnwenden(fallend.art, zeit: zeit, effekte: &effekte, ereignisse: &ereignisse,
                                    gewonnen: &gewonnen)
                } else if fallend.y <= PlingySpiel.feldHoehe - 4 {
                    offenePowerUps.append(fallend)
                }
            }
            powerUps = offenePowerUps

            // Falling sparks: catching one is a signal, every second one widens the paddle for a while.
            var offen: [Funke] = []
            for funke in funken {
                var fallender = funke
                fallender.y += 30 * dt
                if fallender.y > 148, fallender.y < 166, abs(fallender.x - x) < wirkBreite / 2 + 3 {
                    funkeGefangen += 1
                    gefangen += 1
                    if gefangen % 2 == 0 { breiteBis = zeit + 8; breite = min(36, breite + 8) }
                } else if fallender.y <= PlingySpiel.feldHoehe {
                    offen.append(fallender)
                }
            }
            funken = offen
        }

        /// One ball for one step: substeps against walls, paddle, bricks and the Kernziegel.
        private mutating func ballBewegen(_ ball: inout Ball, dt: Double, tempo: Double, stufe: Int, zeit: Double,
                                          zufall: inout PlingyZufall, effekte: inout PlingyEffekte,
                                          ereignisse: inout [PlingyEreignis], gewonnen: inout Int, ruhig: Bool) {
            let restX = ball.vx * tempo * dt
            let restY = ball.vy * tempo * dt
            // Substeps: no single movement is longer than the ball's diameter, so no thin body is skipped.
            let strecke = hypot(restX, restY)
            let unterschritte = max(1, min(8, Int(ceil(strecke / 3.0))))
            var ziegelGetroffen = false
            var abgeprallt = false
            for _ in 0 ..< unterschritte {
                var sx = restX / Double(unterschritte)
                var sy = restY / Double(unterschritte)
                var spruenge = 0
                while (abs(sx) > 1e-9 || abs(sy) > 1e-9), spruenge < 4, !ziegelGetroffen, !abgeprallt {
                    spruenge += 1
                    // „Durchschlag“: every brick the packet is inside is ignored until it has left it. A set is
                    // needed because the expanded bodies of neighbouring bricks overlap: remembering only the
                    // last brick made the previous one hittable again while the packet was still inside it.
                    if !ball.durchdrungen.isEmpty {
                        ball.durchdrungen = Set(ball.durchdrungen.filter { id in
                            guard let durch = ziegel.first(where: { $0.id == id }) else { return false }
                            // A hair wider: a packet that stopped exactly on the edge has not left the brick yet.
                            let koerper = PlingyKollision.Rechteck(x: durch.x - 0.05, y: durch.y - 0.05,
                                                                   breite: durch.breite + 0.1,
                                                                   hoehe: durch.hoehe + 0.1)
                            return PlingyKollision.sweep(x: ball.x, y: ball.y, radius: 2,
                                                         dx: 0, dy: 0, gegen: koerper) != nil
                        })
                    }
                    var koerper: [PlingyKollision.Rechteck] = [
                        PlingyKollision.Rechteck(x: -10, y: -10, breite: 13, hoehe: 200),
                        PlingyKollision.Rechteck(x: 97, y: -10, breite: 13, hoehe: 200),
                        PlingyKollision.Rechteck(x: -10, y: -10, breite: 120, hoehe: 14),
                        // A packet that already slipped past the paddle's face is lost: moving the paddle onto it
                        // afterwards must not scoop it back up (the body is parked off the field).
                        PlingyKollision.Rechteck(x: x - wirkBreite / 2,
                                                 y: ball.y > Self.schlaegerY - 1 ? 1000 : Self.schlaegerY,
                                                 breite: wirkBreite, hoehe: 6),
                    ]
                    var ziegelIndizes: [Int] = []
                    for (ziegelIndex, ziegel) in ziegel.enumerated()
                    where !ball.durchdrungen.contains(ziegel.id) {
                        koerper.append(PlingyKollision.Rechteck(x: ziegel.x, y: ziegel.y,
                                                                breite: ziegel.breite, hoehe: ziegel.hoehe))
                        ziegelIndizes.append(ziegelIndex)
                    }
                    let kernIndex = koerper.count
                    if let kern, kern.aufbau <= 0 {
                        koerper.append(PlingyKollision.Rechteck(x: kern.x, y: kern.y,
                                                                breite: Kern.breite, hoehe: Kern.hoehe))
                    }
                    guard let (index, treffer) = PlingyKollision.ersterTreffer(
                        x: ball.x, y: ball.y, radius: 2, dx: sx, dy: sy, gegen: koerper) else {
                        ball.x += sx
                        ball.y += sy
                        break
                    }
                    ball.x = treffer.x
                    ball.y = treffer.y
                    // A body the ball already overlaps (a lab setup or a deep contact) is left entirely, not by a
                    // hair — otherwise the next step would hit the same body again.
                    if treffer.zeit == 0,
                       let raus = PlingyKollision.herausschieben(x: ball.x, y: ball.y, radius: 2,
                                                                 gegen: koerper[index]) {
                        ball.x = raus.x
                        ball.y = raus.y
                    }
                    let verbraucht = treffer.zeit
                    sx *= (1 - verbraucht)
                    sy *= (1 - verbraucht)

                    if index < 3 {
                        // A wall: reflect the axis the normal names. The normal points to the escape side.
                        if treffer.normalX != 0 { ball.vx = treffer.normalX < 0 ? -abs(ball.vx) : abs(ball.vx) }
                        if treffer.normalY != 0 { ball.vy = treffer.normalY < 0 ? -abs(ball.vy) : abs(ball.vy) }
                        ball.x += treffer.normalX * PlingyKollision.herausTiefe
                        ball.y += treffer.normalY * PlingyKollision.herausTiefe
                        // The remaining movement of this substep belongs to the old direction.
                        abgeprallt = true
                    } else if index == 3 {
                        schlaegerRueckgabe(&ball, stufe: stufe)
                        effekte.trefferBlitz(x: ball.x, y: 154, breite: 10, hoehe: 3, magenta: false)
                        abgeprallt = true
                        break
                    } else {
                        let (normalX, normalY) = tiefenNormale(ball: &ball, treffer: treffer, koerper: koerper[index],
                                                               sx: sx, sy: sy)
                        if index == kernIndex {
                            trefferKern(stufe: stufe, zufall: &zufall, effekte: &effekte,
                                        ereignisse: &ereignisse, gewonnen: &gewonnen, ruhig: ruhig)
                        } else {
                            let ziegelIndex = ziegelIndizes[index - 4]
                            let getroffenerId = ziegel[ziegelIndex].id
                            let durchschlagen = trefferZiegel(index: ziegelIndex, stufe: stufe, zeit: zeit,
                                                              zufall: &zufall, effekte: &effekte,
                                                              ereignisse: &ereignisse, gewonnen: &gewonnen,
                                                              ruhig: ruhig)
                            if durchschlagen, durchschlagBis > zeit {
                                // „Durchschlag“: remember the brick being passed and keep the direction. The rest of
                                // this substep is swept like any other movement, so the packet meets the next brick
                                // at its face. Moved unswept it landed inside the neighbour, and the deep-contact
                                // rule then carried it brick by brick along the row into the gap at the side wall.
                                ball.durchdrungen.insert(getroffenerId)
                                continue
                            }
                        }
                        if normalX != 0 { ball.vx = normalX < 0 ? -abs(ball.vx) : abs(ball.vx) }
                        if normalY != 0 { ball.vy = normalY < 0 ? -abs(ball.vy) : abs(ball.vy) }
                        if index == kernIndex, let kern {
                            // The pendulum pushes the packet aside: it comes back at a slant.
                            ball.vx = min(max(ball.vx + kern.richtung * Self.kernStoss, -Self.ballVXGrenze),
                                          Self.ballVXGrenze)
                        }
                        // At most one brick per substep without „Durchschlag“.
                        ziegelGetroffen = true
                    }
                }
                if ziegelGetroffen || abgeprallt { break }
            }
        }

        /// The normal of a brick or core contact. A deep contact (a lab setup or a very fast step) leaves the body the
        /// way the ball came from, so the next step cannot hit the same body a second time.
        private func tiefenNormale(ball: inout Ball, treffer: PlingyKollision.Treffer,
                                   koerper: PlingyKollision.Rechteck, sx: Double, sy: Double) -> (Double, Double) {
            guard treffer.zeit == 0 else {
                ball.x += treffer.normalX * PlingyKollision.herausTiefe
                ball.y += treffer.normalY * PlingyKollision.herausTiefe
                return (treffer.normalX, treffer.normalY)
            }
            if abs(sx) > abs(sy) {
                ball.x = sx > 0
                    ? koerper.minX - 2 - PlingyKollision.herausTiefe
                    : koerper.maxX + 2 + PlingyKollision.herausTiefe
                ball.y = min(max(ball.y, koerper.minY), koerper.maxY)
                return (sx > 0 ? -1 : 1, 0)
            }
            ball.y = sy > 0
                ? koerper.minY - 2 - PlingyKollision.herausTiefe
                : koerper.maxY + 2 + PlingyKollision.herausTiefe
            ball.x = min(max(ball.x, koerper.minX), koerper.maxX)
            return (0, sy > 0 ? -1 : 1)
        }

        /// The paddle, across its whole plane: the return leans by where the ball landed and a little towards the goal.
        private mutating func schlaegerRueckgabe(_ ball: inout Ball, stufe: Int) {
            ball.y = Self.schlaegerY - 2 - PlingyKollision.herausTiefe
            ball.vy = -abs(ball.vy)
            // D.1 „Kombo zählt“ zählt Ziegel ohne Schlägerkontakt: jeder Kontakt beginnt die Kette neu.
            kombo = komboStart
            // D.1/B.2 „Ball wird schneller“: +3 % je Kontakt, Deckel +40 %, nach einem Lebensverlust zurück.
            schlaegerKontakte += 1
            // C.3 „Magnetschläger“: der Ball bleibt haften und startet auf einen Tipp.
            if magnetRest > 0 { aufschlag = max(aufschlag, magnetRest) }
            // Every return without a hit in between makes the aim help stronger, so no path misses the goal for long.
            leerlauf += 1
            let nachdruck = 1 + 0.5 * Double(min(leerlauf - 1, 6))
            let versatz = min(1, max(-1, (ball.x - x) / (wirkBreite / 2)))
            ball.vx = min(max(ball.vx + versatz * 18, -Self.ballVXGrenze), Self.ballVXGrenze)
            // After `rettungAb` empty returns the packet heads straight for a goal (the next candidate on every further
            // miss), so no path can circle the last bricks or the core for ever.
            // The earlier rescue belongs to the standing core only; while it builds up the wall's rule goes on.
            let kernKampf = kern.map { $0.aufbau <= 0 } ?? false
            let rettung = leerlauf >= (kernKampf ? Self.kernRettungAb : Self.rettungAb)
            defer {
                // Otherwise every return leaves at a slant of at least the level's sideways speed.
                let boden = Self.seitwaertsBoden(stufe: stufe)
                if !rettung, abs(ball.vx) < boden { ball.vx = ball.vx < 0 ? -boden : boden }
                ball.vx = min(max(ball.vx, -Self.ballVXGrenze), Self.ballVXGrenze)
            }
            if let kern, kern.aufbau <= 0 {
                if rettung, let flanke = kernFlanke(von: ball, stufe: stufe) {
                    ball.vx = flanke
                    return
                }
                // Core fight: the return heads for where the core will be when the packet arrives. The help is
                // capped per return, so an off-centre hit still sends it wide.
                let unten = kern.y + Kern.hoehe + 2
                let dauer = max(0.2, (ball.y - unten) / abs(ball.vy))
                let mitte = kern.mitteX(nach: dauer / max(0.1, tempoFaktor))
                let wunsch = (mitte - ball.x) / dauer
                let hilfe = rettung ? .infinity : Self.kernZielhilfe(stufe: stufe) * nachdruck
                ball.vx += min(hilfe, max(-hilfe, wunsch - ball.vx))
                return
            }
            if rettung, let ziel = rettungsZiel(von: ball, versuch: max(0, leerlauf - Self.rettungAb)) {
                ball.vx = (ziel.x - ball.x) / max(0.2, (ball.y - ziel.y) / abs(ball.vy))
                return
            }
            let ziel = zielMitte(fuer: ball.x)
            // A packet returned almost straight up would bounce on one line forever and miss the last bricks: it gets
            // a small sideways push (to the side of the goal).
            if abs(ball.vx) < 10 { ball.vx = ((ziel ?? 50) < ball.x ? -1 : 1) * 14 }
            // Aim help: every return leans a little towards the goal; near the end (a quarter of the wall) the lean
            // gets stronger.
            if let ziel {
                let endspurt = ziegel.count <= max(3, ziegelGesamt / 4)
                let grenze = (endspurt ? 8.0 : 3.0) * nachdruck
                ball.vx += min(grenze, max(-grenze, (ziel - ball.x) * (endspurt ? 0.5 : 0.12)))
            }
        }

        /// The x the aim help leans to: the Kernziegel, else the nearest brick that can take a hit.
        private func zielMitte(fuer ballX: Double) -> Double? {
            if let kern { return kern.x + Kern.breite / 2 }
            let brechbar = ziegel.indices.filter { !istGesperrt($0) }
            let kandidaten = brechbar.isEmpty ? Array(ziegel.indices) : brechbar
            return kandidaten.map { ziegel[$0].x + ziegel[$0].breite / 2 }
                .min { abs($0 - ballX) < abs($1 - ballX) }
        }

        /// The point a rescue return heads for, on a straight free line from the packet: the middle of a brick that can
        /// take a hit (lowest first), else a point under the ceiling through a gap, so the packet drops onto the wall
        /// from above. Each further miss tries the next candidate.
        private func rettungsZiel(von ball: Ball, versuch: Int) -> (x: Double, y: Double)? {
            let koerper = ziegel.map { PlingyKollision.Rechteck(x: $0.x, y: $0.y, breite: $0.breite, hoehe: $0.hoehe) }
            let steigzeit = { (y: Double) in max(0.2, (ball.y - y) / abs(ball.vy)) }
            func frei(_ zielX: Double, _ zielY: Double, erlaubt: Int?) -> Bool {
                guard abs((zielX - ball.x) / steigzeit(zielY)) <= Self.ballVXGrenze else { return false }
                let treffer = PlingyKollision.ersterTreffer(x: ball.x, y: ball.y, radius: 2, dx: zielX - ball.x,
                                                            dy: zielY - ball.y, gegen: koerper)
                return treffer == nil || treffer?.index == erlaubt
            }
            let brechbar = ziegel.indices.filter { !istGesperrt($0) }
                .sorted { (ziegel[$0].y, ziegel[$0].x) > (ziegel[$1].y, ziegel[$1].x) }
            var ziele: [(x: Double, y: Double)] = brechbar.compactMap { index in
                let z = ziegel[index]
                let punkt = (x: z.x + z.breite / 2, y: z.y + z.hoehe / 2)
                return frei(punkt.x, punkt.y, erlaubt: index) ? punkt : nil
            }
            let naechstes = { (x: Double) in brechbar.map { abs(ziegel[$0].x + ziegel[$0].breite / 2 - x) }.min() ?? 0 }
            ziele += stride(from: 6.0, through: PlingySpiel.feldBreite - 6, by: 4)
                .filter { frei($0, 8, erlaubt: nil) }
                .sorted { naechstes($0) < naechstes($1) }
                .map { (x: $0, y: 8) }
            guard !ziele.isEmpty else { return nil }
            return ziele[versuch % ziele.count]
        }
    }
}
