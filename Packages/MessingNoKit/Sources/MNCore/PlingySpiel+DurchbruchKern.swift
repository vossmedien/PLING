import Foundation

/// Der Kernziegel (Konzept C.3, D.1 „Kern als Finale“): Er erscheint, sobald nur noch vier Ziegel der Wand stehen,
/// pendelt über ihr, baut sich alle 5 s eine Schildreihe und ist das Ziel des Modus. Die Restziegel bleiben stehen
/// und schirmen ihn ab.
extension PlingySpiel {
    public nonisolated struct Kern: Sendable, Equatable, Codable {
        /// Left edge and top; the core is `breite` × `hoehe`.
        public var x: Double
        public var y: Double
        public var richtung: Double
        public var treffer: Int
        public var maxTreffer: Int
        /// Time to the next shield row; the row is announced `schildWarnung` before.
        public var schildIn: Double
        /// While above 0 the core builds up: drawn growing, no collision, no shields.
        public var aufbau: Double
        /// A short flash after a hit.
        public var blitz = 0.0

        public static let breite = 24.0
        public static let hoehe = 10.0
        public static let tempo = 14.0
        public static let schildTakt = 5.0
        public static let schildWarnung = 0.6
        public static let aufbauDauer = 0.8
        static let obenY = 16.0

        /// Hits by level: 8 / 12 / 16 / 20 (level 1–2 / 3–4 / 5 / 6). X1 raised level 6 from 16: with 16 the bot's
        /// Durchgang took 40,9 s there, at the lower edge of B.1; with 20 it takes about 44,5 s (96 seeds).
        public static func treffer(stufe: Int) -> Int { stufe >= 6 ? 20 : stufe >= 5 ? 16 : (stufe >= 3 ? 12 : 8) }

        /// Bricks of one shield row: 4, from level 4 six.
        public static func schildPlaetze(stufe: Int) -> Int { stufe >= 4 ? 6 : 4 }

        static func neu(stufe: Int, richtung: Double) -> Kern {
            let treffer = treffer(stufe: stufe)
            return Kern(x: (PlingySpiel.feldBreite - breite) / 2, y: obenY, richtung: richtung,
                        treffer: treffer, maxTreffer: treffer,
                        schildIn: aufbauDauer + schildWarnung, aufbau: aufbauDauer)
        }

        /// True while the next shield row is announced.
        public var schildWarnt: Bool { aufbau <= 0 && schildIn <= Self.schildWarnung }

        /// The centre x after `zeit` seconds of pendulum, turning at the field's edges like `kernBewegen`.
        public func mitteX(nach zeit: Double) -> Double {
            let spanne = PlingySpiel.feldBreite - 8 - Self.breite
            var weg = (x - 4 + richtung * Self.tempo * zeit).truncatingRemainder(dividingBy: 2 * spanne)
            if weg < 0 { weg += 2 * spanne }
            return 4 + (weg > spanne ? 2 * spanne - weg : weg) + Self.breite / 2
        }

        /// The y of the shield row under the core.
        public var schildY: Double { y + Self.hoehe + 1.2 }
    }
}

extension PlingySpiel.Durchbruch {
    /// The core appears once only this many bricks of the wall stand.
    public static let kernAb = 4
    /// Returns without a hit on the core after which the shield row stops growing back; after the next hit on the core
    /// it comes again at its usual beat.
    static let schildPauseAb = 4

    /// After a hit on the wall: when it brings the wall down to `kernAb` bricks, the Kernziegel arrives. A wall that
    /// already stood at or below that (lab, tests) ends when empty.
    mutating func kernPruefen(vorher: Int, stufe: Int, zufall: inout PlingyZufall,
                              ereignisse: inout [PlingyEreignis]) {
        guard kern == nil, !kernBesiegt, kernFolgt, vorher > Self.kernAb, stehend <= Self.kernAb else { return }
        kern = PlingySpiel.Kern.neu(stufe: stufe, richtung: zufall.doppel() < 0.5 ? -1 : 1)
        ereignisse.append(.bossPhase)
    }

    /// The core pendulums between the field's edges and takes its shield row along; every `schildTakt` it fills the
    /// row again.
    mutating func kernBewegen(dt: Double, stufe: Int, ereignisse: inout [PlingyEreignis]) {
        guard var neu = kern else { return }
        neu.blitz = max(0, neu.blitz - dt)
        if neu.aufbau > 0 {
            neu.aufbau = max(0, neu.aufbau - dt)
            kern = neu
            return
        }
        var ziel = neu.x + neu.richtung * PlingySpiel.Kern.tempo * dt
        let rechts = PlingySpiel.feldBreite - 4 - PlingySpiel.Kern.breite
        if ziel < 4 { ziel = 4; neu.richtung = 1 }
        if ziel > rechts { ziel = rechts; neu.richtung = -1 }
        let dx = ziel - neu.x
        neu.x = ziel
        for index in ziegel.indices where ziegel[index].art == .kernschild { ziegel[index].x += dx }
        neu.schildIn -= dt
        kern = neu
        if neu.schildIn <= 0 {
            kern?.schildIn += PlingySpiel.Kern.schildTakt
            // A row is skipped while the core has not been hit for `schildPauseAb` returns: the fight cannot stall.
            if leerlauf < Self.schildPauseAb { schildReiheAuffuellen(stufe: stufe) }
        }
    }

    /// The Läufer, the Kernziegel and its shield row move or appear between two sweeps. A packet they then cover has
    /// not hit them: it is shoved out the shortest way and keeps its direction. Left inside, the next sweep read a
    /// contact at once, counted a hit the packet never made and set it down on the body's far side.
    mutating func bewegteKoerperSchiebenBaelle() {
        var koerper: [(id: Int?, flaeche: PlingyKollision.Rechteck)] = ziegel
            .filter { $0.art == .laeufer || $0.art == .kernschild }
            .map { ($0.id, PlingyKollision.Rechteck(x: $0.x, y: $0.y, breite: $0.breite, hoehe: $0.hoehe)) }
        if let kern, kern.aufbau <= 0 {
            koerper.append((nil, PlingyKollision.Rechteck(x: kern.x, y: kern.y, breite: PlingySpiel.Kern.breite,
                                                          hoehe: PlingySpiel.Kern.hoehe)))
        }
        for index in baelle.indices {
            // A brick „Durchschlag“ is passing through keeps its packet.
            for (id, flaeche) in koerper where id.map({ !baelle[index].durchdrungen.contains($0) }) ?? true {
                guard let raus = PlingyKollision.herausschieben(x: baelle[index].x, y: baelle[index].y, radius: 2,
                                                                gegen: flaeche) else { continue }
                baelle[index].x = raus.x
                baelle[index].y = raus.y
            }
        }
    }

    /// A rescue return in the core fight. The shield row covers the core from below and grows back, so a return at
    /// its middle can chip at the row for ever. The packet heads for a flank instead: the side face it reaches on a
    /// free straight line, coming from outside. Returns the sideways speed, or nil when no flank is open. The line is
    /// an estimate: the shield row is taken where it stands on arrival, the Läufer where it stands now, so a return
    /// to the flank the core moves away from can still meet the row; the next return then tries again.
    func kernFlanke(von ball: PlingySpiel.Ball, stufe: Int) -> Double? {
        guard let kern, kern.aufbau <= 0 else { return nil }
        let zielY = kern.y + PlingySpiel.Kern.hoehe / 2
        let dauer = max(0.2, (ball.y - zielY) / abs(ball.vy))
        let mitte = kern.mitteX(nach: dauer / max(0.1, tempoFaktor * Self.stufenTempo(stufe: stufe)))
        let weg = mitte - (kern.x + PlingySpiel.Kern.breite / 2)
        let koerper = ziegel.map {
            PlingyKollision.Rechteck(x: $0.x + ($0.art == .kernschild ? weg : 0), y: $0.y,
                                     breite: $0.breite, hoehe: $0.hoehe)
        }
        // Where the packet's centre touches a flank; a flank at the side wall cannot be reached.
        let flanken = [-1.0, 1.0].map { mitte + $0 * (PlingySpiel.Kern.breite / 2 + 2) }
            .filter { $0 > 7 && $0 < PlingySpiel.feldBreite - 7 }
            .sorted { abs($0 - ball.x) < abs($1 - ball.x) }
        for zielX in flanken where (zielX - ball.x) * (mitte - zielX) > 0 {
            let vx = (zielX - ball.x) / dauer
            guard abs(vx) <= Self.ballVXGrenze,
                  PlingyKollision.ersterTreffer(x: ball.x, y: ball.y, radius: 2, dx: zielX - ball.x,
                                                dy: zielY - ball.y, gegen: koerper) == nil else { continue }
            return vx
        }
        return nil
    }

    /// Fills the empty places of the shield row under the core.
    mutating func schildReiheAuffuellen(stufe: Int) {
        guard let kern else { return }
        let plaetze = PlingySpiel.Kern.schildPlaetze(stufe: stufe)
        let platz = PlingySpiel.Kern.breite / Double(plaetze)
        var naechsteId = (ziegel.map(\.id).max() ?? -1) + 1
        for nummer in 0 ..< plaetze {
            let zielX = kern.x + Double(nummer) * platz + 0.3
            let besetzt = ziegel.contains { $0.art == .kernschild && abs($0.x - zielX) < platz / 2 }
            guard !besetzt else { continue }
            ziegel.append(PlingySpiel.Ziegel(id: naechsteId, x: zielX, y: kern.schildY, breite: platz - 0.6,
                                             hoehe: 3, treffer: PlingySpiel.Ziegelart.kernschild.startTreffer(stufe: stufe),
                                             art: .kernschild))
            naechsteId += 1
        }
    }

    /// One ball contact with the core: every fourth hit drops a power-up, the last one ends the mode.
    mutating func trefferKern(stufe: Int, zufall: inout PlingyZufall, effekte: inout PlingyEffekte,
                              ereignisse: inout [PlingyEreignis], gewonnen: inout Int, ruhig: Bool) {
        guard var neu = kern else { return }
        neu.treffer -= 1
        neu.blitz = 0.15
        trefferGesamt += 1
        leerlauf = 0
        kombo += 1
        bestKombo = max(bestKombo, kombo)
        gewonnen += Self.kernPunkte
        let mitteX = neu.x + PlingySpiel.Kern.breite / 2
        let mitteY = neu.y + PlingySpiel.Kern.hoehe / 2
        effekte.trefferBlitz(x: mitteX, y: mitteY, breite: PlingySpiel.Kern.breite, hoehe: PlingySpiel.Kern.hoehe,
                             magenta: true)
        effekte.splitter(x: mitteX, y: mitteY, anzahl: 4, zufall: &zufall, gross: false)
        if neu.treffer > 0 {
            kern = neu
            ereignisse.append(.bossTreffer)
            if (neu.maxTreffer - neu.treffer) % 4 == 0 { powerUpFallen(x: mitteX, y: mitteY + 4, stufe: stufe) }
            if !ruhig { effekte.wackle(staerke: 0.3) }
            return
        }
        // Beaten: the shield row and the rest of the wall burst with it, a slow-motion moment closes the mode.
        kern = nil
        kernBesiegt = true
        for rest in ziegel {
            effekte.splitter(x: rest.x + rest.breite / 2, y: rest.y + rest.hoehe / 2, anzahl: 3, zufall: &zufall,
                             gross: false)
        }
        ziegel.removeAll()
        effekte.splitter(x: mitteX, y: mitteY, anzahl: 12, zufall: &zufall, gross: true)
        effekte.popup(x: mitteX, y: neu.y, wert: 5)
        gewonnen += 5
        ereignisse.append(.bossBesiegt)
        zeitlupeRest = 0.55
        effekte.regen(starten: 1.2)
        if !ruhig { effekte.wackle(staerke: 1.0) }
    }
}

extension PlingySpiel {
    // MARK: Lab

    /// Lab and tests only: the Kernziegel beaten by its last hit, followed by the slow-motion moment.
    public mutating func labLetzterZiegel() {
        guard zustand == .laeuft else { return }
        labKernziegel(stufe: 1)
        guard var kern = durchbruch.kern else { return }
        kern.treffer = 1
        durchbruch.kern = kern
        durchbruch.ziegel.removeAll { $0.art == .kernschild }
        durchbruch.ballX = kern.x + Kern.breite / 2
        durchbruch.ballY = kern.y + Kern.hoehe + 8
        durchbruch.ballVX = 4
        durchbruch.ballVY = -120
    }

    /// Lab and tests only: a seeded wall of the given level with every brick kind it brings (level 5: all four).
    public mutating func labDurchbruchArten(stufe: Int = 5) {
        guard zustand == .laeuft else { return }
        springe(zu: .durchbruch, punkte: 20, stufe: stufe)
        durchbruch.ballX = 50
        durchbruch.ballY = 110
        durchbruch.ballVX = 20
        durchbruch.ballVY = -90
        // The Werfer is about to throw: its warning shows, one packet is already falling.
        durchbruch.werferIn = Durchbruch.werferWarnung / 2
        if let werfer = durchbruch.ziegel.first(where: { $0.art == .werfer }) {
            durchbruch.pakete = [Paket(x: werfer.x + werfer.breite / 2, y: 104)]
        }
    }

    /// Lab and tests only: the Kernziegel with four bricks of the wall left, its shield row and a damaged core.
    public mutating func labKernziegel(stufe: Int = 4) {
        guard zustand == .laeuft else { return }
        springe(zu: .durchbruch, punkte: 50, stufe: stufe)
        let rest = durchbruch.ziegel.filter { $0.art == .normal }.suffix(Durchbruch.kernAb)
        durchbruch.ziegel = Array(rest)
        durchbruch.kern = Kern.neu(stufe: stufe, richtung: 1)
        durchbruch.kern?.aufbau = 0
        durchbruch.kern?.treffer -= 3
        durchbruch.kern?.schildIn = Kern.schildTakt
        durchbruch.schildReiheAuffuellen(stufe: stufe)
        durchbruch.ballX = 30
        durchbruch.ballY = 96
        durchbruch.ballVX = 24
        durchbruch.ballVY = -90
    }

}
