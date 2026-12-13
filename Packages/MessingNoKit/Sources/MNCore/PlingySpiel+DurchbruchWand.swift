import Foundation

/// Die gesäte Wand des Durchbruchs und ihre Ziegelarten (Konzept C.3): Sprengziegel, Läufer, Sperrziegel, Werfer.
extension PlingySpiel.Durchbruch {

    static let spalten = 8
    static let wandOben = 38.0
    static let reihenAbstand = 6.6
    static let ziegelHoehe = 5.4
    static let luecke = 1.4
    /// The Läufer's lane under the wall and its speed.
    static var laeuferY: Double { wandOben + Double(reihen) * reihenAbstand }
    static let laeuferTempo = 12.0
    /// The Werfer: a throw every 3.5 s, announced 0.6 s before; packets fall at 55 and narrow the paddle for 4 s.
    static let werferTakt = 3.5
    static let werferWarnung = 0.6
    static let paketTempo = 55.0
    static let schmalDauer = 4.0
    static let schmalFaktor = 0.7
    /// After a lost life the new packet rests on the paddle this long unless a tap serves it.
    static let aufschlagDauer = 1.0

    /// The kinds of a fresh wall at a level, in an order the seed decides (C.3 „Gesäte Wand“). Glitch and hard bricks
    /// keep the number the old formula gave; the new kinds replace normal bricks.
    static func wandPlan(stufe: Int, zufall: inout PlingyZufall) -> [PlingySpiel.Ziegelart] {
        var glitch = 0
        var hart = 0
        for reihe in 0 ..< reihen {
            for spalte in 0 ..< spalten {
                if (reihe + spalte + stufe) % 9 == 0 { glitch += 1 }
                else if (reihe * spalten + spalte + stufe) % 6 == 0 { hart += 1 }
            }
        }
        let zellen = reihen * spalten
        var plan = [PlingySpiel.Ziegelart](repeating: .normal, count: zellen)
        // The Sperrziegel first, never side by side: two of them would shelter each other for good.
        var frei = Array(0 ..< zellen)
        for _ in 0 ..< (stufe >= 4 ? 2 : 0) {
            let erlaubt = frei.filter { zelle in
                !plan.indices.contains { plan[$0] == .sperr && abs($0 / spalten - zelle / spalten) <= 1
                    && abs($0 % spalten - zelle % spalten) <= 1 }
            }
            guard !erlaubt.isEmpty else { break }
            let zelle = erlaubt[Int(zufall.naechste() % UInt64(erlaubt.count))]
            plan[zelle] = .sperr
            frei.removeAll { $0 == zelle }
        }
        var arten = [PlingySpiel.Ziegelart](repeating: .glitch, count: glitch)
        arten += [PlingySpiel.Ziegelart](repeating: .hart, count: hart)
        arten += [PlingySpiel.Ziegelart](repeating: .spreng, count: stufe >= 4 ? 2 : 1)
        if stufe >= 5 { arten.append(.werfer) }
        arten += [PlingySpiel.Ziegelart](repeating: .normal, count: max(0, frei.count - arten.count))
        // Fisher–Yates with the game's seed.
        for index in stride(from: arten.count - 1, to: 0, by: -1) {
            arten.swapAt(index, Int(zufall.naechste() % UInt64(index + 1)))
        }
        for (zelle, art) in zip(frei, arten) { plan[zelle] = art }
        return plan
    }

    mutating func aufbauen(zufall: inout PlingyZufall, stufe: Int) {
        let schlaegerX = x
        self = Self()
        x = schlaegerX
        // Three rows on every level (user 8.11.): levels make the wall harder through its kinds, not more rows.
        let feldBreite = PlingySpiel.feldBreite - 12
        let breite = (feldBreite - Self.luecke * Double(Self.spalten - 1)) / Double(Self.spalten)
        let plan = Self.wandPlan(stufe: stufe, zufall: &zufall)
        for (zelle, art) in plan.enumerated() {
            let reihe = zelle / Self.spalten
            let spalte = zelle % Self.spalten
            ziegel.append(PlingySpiel.Ziegel(x: 6 + Double(spalte) * (breite + Self.luecke),
                                             y: Self.wandOben + Double(reihe) * Self.reihenAbstand,
                                             breite: breite, hoehe: Self.ziegelHoehe,
                                             treffer: art.startTreffer(stufe: stufe), art: art))
        }
        if stufe >= 3 {
            let laufBreite = PlingySpiel.feldBreite - 12 - breite
            ziegel.append(PlingySpiel.Ziegel(x: 6 + laufBreite * zufall.doppel(), y: Self.laeuferY,
                                             breite: breite, hoehe: Self.ziegelHoehe,
                                             treffer: PlingySpiel.Ziegelart.laeufer.startTreffer(stufe: stufe), art: .laeufer))
            laeuferRichtung = zufall.doppel() < 0.5 ? -1 : 1
        }
        for index in ziegel.indices { ziegel[index].id = index }
        ziegelGesamt = ziegel.count
        // The Werfer's first throw comes at a seeded moment, so walls of one level differ in rhythm.
        werferIn = Self.werferTakt * (0.6 + 0.8 * zufall.doppel())
        bereit = true
    }

    // MARK: Läufer and Werfer

    /// The Läufer walks its lane and turns at the field's edges.
    mutating func laeuferBewegen(dt: Double) {
        for index in ziegel.indices where ziegel[index].art == .laeufer {
            var neu = ziegel[index].x + laeuferRichtung * Self.laeuferTempo * dt
            if neu < 3 { neu = 3; laeuferRichtung = 1 }
            if neu + ziegel[index].breite > PlingySpiel.feldBreite - 3 {
                neu = PlingySpiel.feldBreite - 3 - ziegel[index].breite
                laeuferRichtung = -1
            }
            ziegel[index].x = neu
        }
    }

    /// True while the Werfer is about to throw: the view blinks its mouth.
    public var werferWarnt: Bool { werferIn <= Self.werferWarnung && ziegel.contains { $0.art == .werfer } }

    /// The Werfer throws on its beat; a packet the paddle catches narrows it for a while, a missed one falls away.
    mutating func werferSchritt(dt: Double, effekte: inout PlingyEffekte, ereignisse: inout [PlingyEreignis]) {
        if let werfer = ziegel.first(where: { $0.art == .werfer }) {
            werferIn -= dt
            if werferIn <= 0 {
                werferIn += Self.werferTakt
                if pakete.count < 8 {
                    pakete.append(PlingySpiel.Paket(x: werfer.x + werfer.breite / 2, y: werfer.y + werfer.hoehe + 2))
                    ereignisse.append(.sonderGegner)
                }
            }
        }
        var offen: [PlingySpiel.Paket] = []
        let schlaeger = PlingyKollision.Rechteck(x: x - wirkBreite / 2, y: 150, breite: wirkBreite, hoehe: 10)
        for paket in pakete {
            var fallend = paket
            let weg = Self.paketTempo * dt
            if PlingyKollision.sweep(x: fallend.x, y: fallend.y, radius: 2, dx: 0, dy: weg, gegen: schlaeger) != nil {
                schmalRest = Self.schmalDauer
                ereignisse.append(.harterZiegel)
                effekte.trefferBlitz(x: x, y: 155, breite: wirkBreite, hoehe: 3, magenta: true)
                continue
            }
            fallend.y += weg
            if fallend.y <= PlingySpiel.feldHoehe { offen.append(fallend) }
        }
        pakete = offen
    }

    // MARK: Hits

    /// The neighbours of a brick: the up to eight bricks touching it; the core's shield row has none.
    func nachbarn(von index: Int) -> [Int] {
        let mitte = ziegel[index]
        guard mitte.art != .kernschild else { return [] }
        let rand = 1.8
        return ziegel.indices.filter { anderer in
            let z = ziegel[anderer]
            return anderer != index && z.art != .kernschild
                && z.x < mitte.x + mitte.breite + rand && z.x + z.breite > mitte.x - rand
                && z.y < mitte.y + mitte.hoehe + rand && z.y + z.hoehe > mitte.y - rand
        }
        .sorted { abs(ziegel[$0].x - mitte.x) + abs(ziegel[$0].y - mitte.y)
            < abs(ziegel[$1].x - mitte.x) + abs(ziegel[$1].y - mitte.y) }
        .prefix(8).map { $0 }
    }

    /// A Sperrziegel cannot be broken while a neighbour stands; the Läufer passing below on its own lane does not count.
    public func istGesperrt(_ index: Int) -> Bool {
        ziegel[index].art == .sperr && nachbarn(von: index).contains { ziegel[$0].art != .laeufer }
    }

    /// One ball contact with a brick. Returns false when the brick turned the ball away unharmed (a sheltered
    /// Sperrziegel), so „Durchschlag“ cannot pass it.
    mutating func trefferZiegel(index: Int, stufe: Int, zeit: Double, zufall: inout PlingyZufall,
                                effekte: inout PlingyEffekte, ereignisse: inout [PlingyEreignis],
                                gewonnen: inout Int, ruhig: Bool) -> Bool {
        guard ziegel.indices.contains(index) else { return true }
        let getroffener = ziegel[index]
        if istGesperrt(index) {
            effekte.trefferBlitz(x: getroffener.x + getroffener.breite / 2, y: getroffener.y + getroffener.hoehe / 2,
                                             breite: getroffener.breite, hoehe: getroffener.hoehe, magenta: false)
            ereignisse.append(.harterZiegel)
            return false
        }
        trefferGesamt += 1
        // In the core fight only a hit on the core counts as progress: the shield row grows back.
        if kern == nil { leerlauf = 0 }
        effekte.trefferBlitz(x: getroffener.x + getroffener.breite / 2,
                             y: getroffener.y + getroffener.hoehe / 2,
                             breite: getroffener.breite, hoehe: getroffener.hoehe,
                             magenta: getroffener.art == .normal)
        ereignisse.append(.ziegel)
        let vorher = stehend
        // C.3 „Glutball“: jeder Treffer zählt doppelt (2 Schaden).
        let menge = glutRest > 0 ? Self.glutSchaden : 1
        schaden(an: [getroffener.id], treffer: menge, stufe: stufe, zufall: &zufall, effekte: &effekte,
                ereignisse: &ereignisse, gewonnen: &gewonnen, ruhig: ruhig)
        if stehend < vorher, kombo > 0, kombo % Self.komboStufe == 0 {
            ereignisse.append(.kombo)
            effekte.popup(x: 50, y: 84, wert: Self.ziegelPunkte(kombo), text: "KOMBO")
        }
        kernPruefen(vorher: vorher, stufe: stufe, zufall: &zufall, ereignisse: &ereignisse)
        if ziegel.isEmpty, kern == nil {
            zeitlupeRest = 0.55
            effekte.regen(starten: 0.9)
            if !ruhig { effekte.wackle(staerke: 0.8) }
        }
        return true
    }

    /// One hit of damage to each brick in the list; a breaking Sprengziegel adds its neighbours.
    mutating func schaden(an ids: [Int], treffer menge: Int = 1, stufe: Int, zufall: inout PlingyZufall,
                          effekte: inout PlingyEffekte, ereignisse: inout [PlingyEreignis],
                          gewonnen: inout Int, ruhig: Bool) {
        var offen = ids
        var runden = 0
        while let id = offen.popLast(), runden < 64 {
            runden += 1
            guard let index = ziegel.firstIndex(where: { $0.id == id }), !istGesperrt(index) else { continue }
            let z = ziegel[index]
            let mitteX = z.x + z.breite / 2
            let mitteY = z.y + z.hoehe / 2
            if z.treffer > menge {
                ziegel[index].treffer -= menge
                ereignisse.append(.harterZiegel)
                effekte.splitter(x: mitteX, y: mitteY, anzahl: 3, zufall: &zufall, gross: false)
                continue
            }
            if z.art == .glitch {
                funken.append(PlingySpiel.Funke(x: mitteX, y: z.y + 2))
                powerUpFallen(x: mitteX, y: mitteY, stufe: stufe)
            } else if zusatzItemChance > 0, zufall.doppel() < zusatzItemChance {
                // „Sammler“ und „Item-Glück“: auch ein anderer Ziegel lässt dann ein Item fallen.
                powerUpFallen(x: mitteX, y: mitteY, stufe: stufe)
            }
            if z.art == .spreng {
                offen += nachbarn(von: index).map { ziegel[$0].id }
                effekte.trefferBlitz(x: mitteX, y: mitteY, breite: z.breite * 3, hoehe: z.hoehe * 3, magenta: false)
                effekte.regen(starten: 0.4)
                if !ruhig { effekte.wackle(staerke: 0.7) }
            }
            effekte.splitter(x: mitteX, y: mitteY, anzahl: 7, zufall: &zufall,
                             gross: z.art == .hart || z.art == .spreng)
            ziegel.remove(at: index)
            // D.1 „Kombo zählt“: je drei Ziegel ohne Schlägerkontakt steigt der Wert je Ziegel um 1, höchstens auf 4.
            gewonnen += Self.ziegelPunkte(kombo)
            kombo += 1
            bestKombo = max(bestKombo, kombo)
            ereignisse.append(.ziegelZerbricht)
            effekte.popup(x: mitteX, y: z.y, wert: Self.ziegelPunkte(kombo - 1))
        }
    }

    /// Der Wert eines Ziegels nach D.1: 1 Punkt, je drei Ziegel ohne Schlägerkontakt einer mehr, höchstens 4.
    static func ziegelPunkte(_ kombo: Int) -> Int { 1 + min(3, max(0, kombo) / komboStufe) }

    /// Ziegel je Stufe der Kombo (D.1: „je 3 Ziegel“).
    static let komboStufe = 3
    /// Punkte für ein aufgenommenes Item (B.3: Items heben die Punkte je Durchgang).
    static let itemPunkte = 4
    /// Punkte für einen Treffer am Kernziegel. Der Rettungswurf an die Flanke lässt die Schildreihe öfter stehen; der
    /// Kern selbst zählt deshalb mehr, damit Stufe 1 im Mittel bei 60 bis 100 Punkten bleibt (B.3).
    static let kernPunkte = 3
}
