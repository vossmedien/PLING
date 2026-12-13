import Foundation

/// Die fünf Items des Durchbruchs aus Konzept C.3: Laser, Fangnetz, Magnetschläger, Glutball und Zeitlupe.
/// Jedes bringt seine Zahlen aus der Tabelle mit und erscheint ab seiner Stufe im Umlauf der Glitch-Ziegel und des Kerns.
extension PlingySpiel.Durchbruch {
    // MARK: Zahlen aus C.3

    /// Laser: 6 s, 2 Schüsse je Tipp, Takt 0,35 s, je 1 Treffer.
    static let laserDauer = 6.0
    static let laserTakt = 0.35
    static let laserSchuesseJeTipp = 2
    /// Magnetschläger: 8 s, der Ball bleibt haften und startet auf Tipp.
    static let magnetDauer = 8.0
    /// Glutball: 5 s, 2 Schaden je Treffer.
    static let glutDauer = 5.0
    static let glutSchaden = 2
    /// Zeitlupe: 5 s, Tempo × 0,7.
    static let bremseDauer = 5.0
    static let bremseFaktor = 0.7

    /// Ab welcher Modusstufe ein Item im Umlauf ist (C.3 „ab Stufe“). Die drei Bestands-Power-ups gibt es überall.
    static func itemVerfuegbar(_ art: PlingySpiel.PowerUpArt, stufe: Int) -> Bool {
        switch art {
        case .mehrfachball, .durchschlag, .breitband, .laser, .fangnetz: true
        case .magnet, .glutball: stufe >= 3
        case .zeitlupe: stufe >= 4
        }
    }

    /// True, solange der Magnetschläger ein Paket auf dem Schläger festhält (es startet auf einen Tipp).
    public var magnetHaelt: Bool { magnetRest > 0 && aufschlag > 0 }

    // MARK: Laser

    /// Der Laser feuert je Tipp zwei Schüsse im Takt 0,35 s. Ein Schuss trifft den tiefsten Ziegel über dem Schläger in
    /// seiner Spalte, sonst den Kernziegel; jeder Schuss zählt 1 Treffer.
    mutating func laserSchritt(dt: Double, eingabe: PlingyEingabe, stufe: Int, zufall: inout PlingyZufall,
                               effekte: inout PlingyEffekte, ereignisse: inout [PlingyEreignis],
                               gewonnen: inout Int, ruhig: Bool) {
        guard laserRest > 0 else {
            laserSchuesse = 0
            laserTakt = 0
            return
        }
        if eingabe.tipp { laserSchuesse = min(2 * Self.laserSchuesseJeTipp, laserSchuesse + Self.laserSchuesseJeTipp) }
        laserTakt = max(0, laserTakt - dt)
        guard laserSchuesse > 0, laserTakt <= 0 else { return }
        laserSchuesse -= 1
        laserTakt = Self.laserTakt
        laserSchuss(stufe: stufe, zufall: &zufall, effekte: &effekte, ereignisse: &ereignisse,
                    gewonnen: &gewonnen, ruhig: ruhig)
    }

    /// One laser shot: the lowest breakable brick over the paddle in its column, else the core.
    private mutating func laserSchuss(stufe: Int, zufall: inout PlingyZufall, effekte: inout PlingyEffekte,
                                      ereignisse: inout [PlingyEreignis], gewonnen: inout Int, ruhig: Bool) {
        let treffer = ziegel.indices.filter { index in
            let z = ziegel[index]
            return z.art != .kernschild && x >= z.x - 2 && x <= z.x + z.breite + 2
        }
        .max { ziegel[$0].y < ziegel[$1].y }
        if let index = treffer {
            let z = ziegel[index]
            effekte.trefferBlitz(x: x, y: z.y + z.hoehe / 2, breite: 1.6, hoehe: 3, magenta: false)
            let vorher = stehend
            schaden(an: [z.id], stufe: stufe, zufall: &zufall, effekte: &effekte,
                    ereignisse: &ereignisse, gewonnen: &gewonnen, ruhig: ruhig)
            // A shot that brings the wall down to `kernAb` bricks calls the core like a hit of the packet.
            kernPruefen(vorher: vorher, stufe: stufe, zufall: &zufall, ereignisse: &ereignisse)
            return
        }
        guard let kern, kern.aufbau <= 0, x >= kern.x - 2, x <= kern.x + PlingySpiel.Kern.breite + 2 else { return }
        effekte.trefferBlitz(x: x, y: kern.y + PlingySpiel.Kern.hoehe / 2, breite: 1.6, hoehe: 3, magenta: false)
        trefferKern(stufe: stufe, zufall: &zufall, effekte: &effekte, ereignisse: &ereignisse,
                    gewonnen: &gewonnen, ruhig: ruhig)
    }

    // MARK: Der Umlauf der Items

    /// C.3: Items fallen wie die Bestands-Power-ups aus Glitch-Ziegeln und dem Kern; die Stufe entscheidet, welche im
    /// Umlauf sind. Der feste Zyklus hält jeden Fund prüfbar.
    mutating func powerUpFallen(x: Double, y: Double, stufe: Int) {
        let arten = PlingySpiel.PowerUpArt.allCases.filter { Self.itemVerfuegbar($0, stufe: stufe) }
        guard !arten.isEmpty else { return }
        powerUps.append(PlingySpiel.PowerUp(x: x, y: y, art: arten[naechstesPowerUp % arten.count]))
        naechstesPowerUp += 1
    }

    /// Die Wirkung eines aufgenommenen Items (C.3).
    mutating func powerUpAnwenden(_ art: PlingySpiel.PowerUpArt, zeit: Double, effekte: inout PlingyEffekte,
                                  ereignisse: inout [PlingyEreignis], gewonnen: inout Int) {
        switch art {
        case .mehrfachball, .durchschlag, .breitband: ereignisse.append(.powerUp)
        case .laser, .fangnetz, .magnet, .glutball, .zeitlupe: ereignisse.append(.itemGenommen)
        }
        // B.3: jedes aufgenommene Item hebt die Punkte des Durchgangs.
        gewonnen += Self.itemPunkte
        letzterPowerUp = art
        effekte.popup(x: x, y: 140, wert: 0, text: art.name)
        switch art {
        case .mehrfachball:
            // Two extra packets leave the paddle at an angle; all of them have to fall before a life is lost.
            for versatz in [-24.0, 24.0] {
                baelle.append(PlingySpiel.Ball(x: x + versatz / 6, y: 140, vx: versatz, vy: Self.ballVY))
            }
            aufschlag = 0
        case .durchschlag:
            durchschlagBis = zeit + 6
        case .breitband:
            breite = min(36, breite + 8)
            breiteBis = zeit + 8
        case .laser:
            laserRest = Self.laserDauer
            laserSchuesse = 0
            laserTakt = 0
        case .fangnetz:
            // It holds until it is used once; a second catch cannot stack.
            fangnetz = true
        case .magnet:
            magnetRest = Self.magnetDauer
        case .glutball:
            glutRest = Self.glutDauer
        case .zeitlupe:
            bremseRest = Self.bremseDauer
        }
    }
}

extension PlingySpiel.Durchbruch {
    /// Wirkzeiten für das HUD (U5): Laser, Magnetschläger, Glutball und Zeitlupe mit ihrer Restzeit.
    var wirkzeiten: [PlingyHUDInhalt.Wirkzeit] {
        var zeiten: [PlingyHUDInhalt.Wirkzeit] = []
        if laserRest > 0 {
            zeiten.append(.init(kurz: "LS", name: PlingySpiel.PowerUpArt.laser.name, rest: laserRest,
                                dauer: Self.laserDauer))
        }
        if magnetRest > 0 {
            zeiten.append(.init(kurz: "MG", name: PlingySpiel.PowerUpArt.magnet.name, rest: magnetRest,
                                dauer: Self.magnetDauer))
        }
        if glutRest > 0 {
            zeiten.append(.init(kurz: "GL", name: PlingySpiel.PowerUpArt.glutball.name, rest: glutRest,
                                dauer: Self.glutDauer))
        }
        if bremseRest > 0 {
            zeiten.append(.init(kurz: "ZL", name: PlingySpiel.PowerUpArt.zeitlupe.name, rest: bremseRest,
                                dauer: Self.bremseDauer))
        }
        return zeiten
    }

    /// Das Fangnetz läuft nicht ab, es wartet auf seine eine Auslösung: es steht in der Gabenleiste.
    var itemGaben: [PlingyHUDInhalt.Gabe] {
        fangnetz ? [.init(kurz: "FN", name: PlingySpiel.PowerUpArt.fangnetz.name, stapel: 1)] : []
    }
}

// MARK: Saved stands

extension PlingySpiel.Durchbruch {
    /// The saved keys stand in the extension that reads them: a synthesised key list is only visible inside the
    /// file that declares the conformance, and this decoder lives in its own file.
    enum CodingKeys: String, CodingKey {
        case x, breite, breiteBis, baelle, ziegel, funken, powerUps, gefangen, ziegelGesamt, trefferGesamt
        case kombo, bestKombo, durchschlagBis, temposchub, zeitlupeRest, naechstesPowerUp, letzterPowerUp
        case bereit, kern, kernBesiegt, pakete, werferIn, laeuferRichtung, schmalRest, aufschlag, leerlauf
        case laserRest, magnetRest, glutRest, bremseRest, laserSchuesse, laserTakt, fangnetz, schlaegerKontakte
        case rundenwerte
    }

    /// A stand saved before B1 has no core, packets, Läufer or serve: those fields start fresh, the rest is read.
    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        breite = try c.decode(Double.self, forKey: .breite)
        breiteBis = try c.decode(Double.self, forKey: .breiteBis)
        baelle = try c.decode([PlingySpiel.Ball].self, forKey: .baelle)
        ziegel = try c.decode([PlingySpiel.Ziegel].self, forKey: .ziegel)
        funken = try c.decode([PlingySpiel.Funke].self, forKey: .funken)
        powerUps = try c.decode([PlingySpiel.PowerUp].self, forKey: .powerUps)
        gefangen = try c.decode(Int.self, forKey: .gefangen)
        ziegelGesamt = try c.decode(Int.self, forKey: .ziegelGesamt)
        trefferGesamt = try c.decode(Int.self, forKey: .trefferGesamt)
        kombo = try c.decode(Int.self, forKey: .kombo)
        bestKombo = try c.decode(Int.self, forKey: .bestKombo)
        durchschlagBis = try c.decode(Double.self, forKey: .durchschlagBis)
        temposchub = try c.decode(Double.self, forKey: .temposchub)
        zeitlupeRest = try c.decode(Double.self, forKey: .zeitlupeRest)
        naechstesPowerUp = try c.decode(Int.self, forKey: .naechstesPowerUp)
        letzterPowerUp = try c.decodeIfPresent(PlingySpiel.PowerUpArt.self, forKey: .letzterPowerUp)
        bereit = try c.decode(Bool.self, forKey: .bereit)
        kern = try c.decodeIfPresent(PlingySpiel.Kern.self, forKey: .kern)
        kernBesiegt = try c.decodeIfPresent(Bool.self, forKey: .kernBesiegt) ?? false
        pakete = try c.decodeIfPresent([PlingySpiel.Paket].self, forKey: .pakete) ?? []
        werferIn = try c.decodeIfPresent(Double.self, forKey: .werferIn) ?? Self.werferTakt
        laeuferRichtung = try c.decodeIfPresent(Double.self, forKey: .laeuferRichtung) ?? 1
        schmalRest = try c.decodeIfPresent(Double.self, forKey: .schmalRest) ?? 0
        aufschlag = try c.decodeIfPresent(Double.self, forKey: .aufschlag) ?? 0
        leerlauf = try c.decodeIfPresent(Int.self, forKey: .leerlauf) ?? 0
        laserRest = try c.decodeIfPresent(Double.self, forKey: .laserRest) ?? 0
        magnetRest = try c.decodeIfPresent(Double.self, forKey: .magnetRest) ?? 0
        glutRest = try c.decodeIfPresent(Double.self, forKey: .glutRest) ?? 0
        bremseRest = try c.decodeIfPresent(Double.self, forKey: .bremseRest) ?? 0
        laserSchuesse = try c.decodeIfPresent(Int.self, forKey: .laserSchuesse) ?? 0
        laserTakt = try c.decodeIfPresent(Double.self, forKey: .laserTakt) ?? 0
        fangnetz = try c.decodeIfPresent(Bool.self, forKey: .fangnetz) ?? false
        schlaegerKontakte = try c.decodeIfPresent(Int.self, forKey: .schlaegerKontakte) ?? 0
        rundenwerte = try c.decodeIfPresent(PlingyRundenwerte.self, forKey: .rundenwerte)
    }
}
