import Foundation

/// Die acht Gegnerarten des Gewölbes: ihre Werte, ihr Schritt und was bei ihrem Ende geschieht. Neu in Bahn G1
/// (Konzept C.6) sind Hüpfer, Turm, Minenleger, Teiler und Beschwörer.
extension PlingyGewoelbe.Gegnerart {
    var grundLeben: Int {
        switch self {
        case .krabbler: 3
        case .speier: 2
        case .waechter: 6
        case .huepfer: 2
        case .turm: 5
        case .minenleger: 3
        case .teiler: 4
        case .beschwoerer: 5
        }
    }

    var halbmesser: Double {
        switch self {
        case .krabbler: 4.0
        case .speier: 3.5
        case .waechter: 6.0
        case .huepfer: 3.5
        case .turm: 4.5
        case .minenleger: 3.5
        case .teiler: 5.0
        case .beschwoerer: 4.5
        }
    }

    var grundTempo: Double {
        switch self {
        case .krabbler: 17
        case .speier: 11
        case .waechter: 13
        case .huepfer, .turm: 0
        case .minenleger: 30
        case .teiler: 13
        case .beschwoerer: 14
        }
    }

    var punkte: Int {
        switch self {
        case .krabbler: 2
        case .speier, .huepfer: 3
        case .minenleger, .teiler: 4
        case .waechter, .turm: 5
        case .beschwoerer: 6
        }
    }

    /// Ab dieser Stufe und diesem Raum (0 ist der erste) kommt die Art vor.
    public var abStufe: Int {
        switch self {
        case .krabbler, .speier, .waechter, .huepfer: 1
        case .turm, .minenleger: 3
        case .teiler: 4
        case .beschwoerer: 6
        }
    }

    var abRaum: Int {
        switch self {
        case .krabbler, .huepfer: 0
        case .speier, .turm, .minenleger, .teiler: 1
        case .waechter, .beschwoerer: 2
        }
    }

    /// So viele dieser Art stehen höchstens in einem frischen Raum.
    var hoechstens: Int {
        switch self {
        case .krabbler: 6
        case .speier: 3
        case .waechter, .huepfer, .turm, .teiler: 2
        case .minenleger, .beschwoerer: 1
        }
    }

    /// Was die Art vom Budget eines Raums kostet: ihr Anteil an der Gefahr.
    var kosten: Double {
        switch self {
        case .krabbler: 1.0
        case .huepfer: 1.1
        case .speier: 1.2
        case .minenleger: 1.3
        case .turm: 1.5
        case .waechter: 1.6
        case .teiler: 1.7
        case .beschwoerer: 2.2
        }
    }

    /// Die fünf Arten der Bahn G1.
    public var istNeu: Bool {
        switch self {
        case .krabbler, .speier, .waechter: false
        case .huepfer, .turm, .minenleger, .teiler, .beschwoerer: true
        }
    }
}

extension PlingyGewoelbe {
    // MARK: Regeln der neuen Arten

    /// Hüpfer: alle `huepferTakt` Sekunden ein Satz über `huepferWeite`; so lange vorher liegt der Landeschatten.
    public static let huepferTakt = 1.4
    public static let huepferWeite = 22.0
    public static let huepferSchatten = 0.35
    /// Turm: Schusstakt und Geschosstempo; so lange vor dem Schuss blinkt die Mündung.
    public static let turmTakt = 1.8
    public static let turmSchussTempo = 50.0
    public static let turmWarnung = 0.5
    /// Minenleger: Takt, Auslöseradius, Zeit bis scharf, Lebensdauer und Höchstzahl seiner Minen.
    public static let minenTakt = 2.5
    public static let minenRadius = 8.0
    public static let minenScharfNach = 0.6
    public static let minenDauer = 6.0
    public static let minenHoechstens = 3
    /// Beschwörer: Takt des Rufens und Höchstzahl seiner lebenden Krabbler.
    public static let beschwoererTakt = 4.0
    public static let beschwoererHoechstens = 3
    /// In so viele Krabbler mit je einem Leben zerfällt ein Teiler.
    public static let teilerStuecke = 2

    /// Ein frischer Gegner mit den Werten seiner Art auf dem Schwierigkeitsfaktor.
    static func neuerGegner(_ art: Gegnerart, x: Double, y: Double, faktor: Double, kennung: Int,
                            takt: Double) -> Gegner {
        let leben = max(1, Int((Double(art.grundLeben) * (0.75 + 0.25 * faktor)).rounded()))
        return Gegner(kennung: kennung, art: art, x: x, y: y, leben: leben, maxLeben: leben,
                      halbmesser: art.halbmesser, tempo: art.grundTempo * min(1.4, 0.9 + 0.17 * faktor),
                      schussBis: takt, punkte: art.punkte)
    }

    // MARK: Schritt

    mutating func gegnerSchritt(dt: Double) {
        guard raeume.indices.contains(raum) else { return }
        var aktuell = raeume[raum]
        let bloecke = Self.kaesten(aktuell.saeulen)
        var gerufen: [Int: Int] = [:]
        for gegner in aktuell.gegner { if let herr = gegner.herr { gerufen[herr, default: 0] += 1 } }
        var neue: [Gegner] = []

        for index in aktuell.gegner.indices {
            var gegner = aktuell.gegner[index]
            switch gegner.art {
            case .krabbler, .waechter, .teiler: laufe(&gegner, dt: dt, bloecke: bloecke)
            case .speier:
                laufe(&gegner, dt: dt, bloecke: bloecke)
                gegner.schussBis -= dt
                if gegner.schussBis <= 0, hypot(spieler.x - gegner.x, spieler.y - gegner.y) < 90 {
                    schiesse(von: gegner, tempo: 46)
                    gegner.schussBis = max(1.0, 2.6 - 0.25 * (faktor - 1))
                }
            case .huepfer: huepfe(&gegner, dt: dt, bloecke: bloecke)
            case .turm:
                gegner.schussBis -= dt
                if gegner.schussBis <= 0 {
                    schiesse(von: gegner, tempo: Self.turmSchussTempo)
                    gegner.schussBis = Self.turmTakt
                }
            case .minenleger:
                weiche(&gegner, dt: dt, nah: 50, fern: 200, bloecke: bloecke)
                gegner.schussBis -= dt
                if gegner.schussBis <= 0 {
                    gegner.schussBis = Self.minenTakt
                    if minen.filter({ $0.leger == gegner.kennung }).count < Self.minenHoechstens {
                        // Ein an die Mauer gedrückter Leger legt seine Mine im Raum, nicht dahinter.
                        minen.append(Mine(x: min(max(gegner.x, Self.rand), Self.raumBreite - Self.rand),
                                          y: min(max(gegner.y, Self.rand), Self.raumHoehe - Self.rand),
                                          leger: gegner.kennung))
                    }
                }
            case .beschwoerer:
                weiche(&gegner, dt: dt, nah: 40, fern: 56, bloecke: bloecke)
                gegner.schussBis -= dt
                if gegner.schussBis <= 0 {
                    gegner.schussBis = Self.beschwoererTakt
                    if gerufen[gegner.kennung, default: 0] + neue.filter({ $0.herr == gegner.kennung }).count
                        < Self.beschwoererHoechstens {
                        neue.append(rufe(fuer: gegner, bloecke: bloecke))
                    }
                }
            }
            aktuell.gegner[index] = gegner
        }
        aktuell.gegner += neue

        // Berührung kostet ein Leben; danach wird der Gegner aus Plingy herausgeschoben.
        if verwundbar, aktuell.gegner.contains(where: {
            hypot($0.x - spieler.x, $0.y - spieler.y) < $0.halbmesser + Self.spielerHalb
        }) {
            verletzen()
        }
        // Kein Gegner steht in Plingy: er wird auf den Kontaktabstand geschoben, damit die nächste Berührung
        // erst nach der Schonzeit wieder zählt. Ein springender Hüpfer landet, wo sein Schatten liegt, und der Turm
        // steht fest.
        for index in aktuell.gegner.indices where aktuell.gegner[index].zielX == nil {
            var gegner = aktuell.gegner[index]
            guard gegner.art != .turm else { continue }
            let dx = gegner.x - spieler.x
            let dy = gegner.y - spieler.y
            let abstand = max(0.001, hypot(dx, dy))
            let mindest = gegner.halbmesser + Self.spielerHalb
            guard abstand < mindest else { continue }
            gegner.x = spieler.x + dx / abstand * mindest
            gegner.y = spieler.y + dy / abstand * mindest
            Self.schiebeHeraus(x: &gegner.x, y: &gegner.y, halb: gegner.halbmesser, aus: bloecke)
            aktuell.gegner[index] = gegner
        }

        minenSchritt(dt: dt)
        stachelSchritt()
        if var boss = aktuell.boss {
            bossSchritt(&boss, dt: dt)
            aktuell.boss = boss
        }
        feindschussSchritt(dt: dt, bloecke: bloecke)
        raeume[raum] = aktuell
    }

    /// Läuft auf Plingy zu, um Säulen herum.
    private func laufe(_ gegner: inout Gegner, dt: Double, bloecke: [Kasten]) {
        gehe(&gegner, zuX: spieler.x, zuY: spieler.y, weite: gegner.tempo * dt, bloecke: bloecke)
    }

    private func gehe(_ gegner: inout Gegner, zuX: Double, zuY: Double, weite: Double, bloecke: [Kasten]) {
        let punkt = Self.wegpunkt(vonX: gegner.x, vonY: gegner.y, nachX: zuX, nachY: zuY,
                                  halb: gegner.halbmesser, kaesten: bloecke)
        let dx = punkt.x - gegner.x
        let dy = punkt.y - gegner.y
        let abstand = hypot(dx, dy)
        guard abstand > 0.001 else { return }
        let schritt = min(abstand, weite)
        gegner.x += dx / abstand * schritt
        gegner.y += dy / abstand * schritt
        Self.schiebeHeraus(x: &gegner.x, y: &gegner.y, halb: gegner.halbmesser, aus: bloecke)
    }

    /// Hält Abstand: näher als `nah` weicht er von Plingy weg, weiter als `fern` rückt er nach.
    private func weiche(_ gegner: inout Gegner, dt: Double, nah: Double, fern: Double, bloecke: [Kasten]) {
        let dx = gegner.x - spieler.x
        let dy = gegner.y - spieler.y
        let abstand = max(0.001, hypot(dx, dy))
        if abstand < nah {
            let grenze = Self.rand + 1 + gegner.halbmesser
            let zuX = min(max(gegner.x + dx / abstand * 20, grenze), Self.raumBreite - grenze)
            let zuY = min(max(gegner.y + dy / abstand * 20, grenze), Self.raumHoehe - grenze)
            gehe(&gegner, zuX: zuX, zuY: zuY, weite: gegner.tempo * dt, bloecke: bloecke)
        } else if abstand > fern {
            laufe(&gegner, dt: dt, bloecke: bloecke)
        }
    }

    /// Der Hüpfer steht, legt `huepferSchatten` vor der Landung seinen Schatten fest und springt dorthin.
    private func huepfe(_ gegner: inout Gegner, dt: Double, bloecke: [Kasten]) {
        gegner.schussBis -= dt
        if gegner.zielX == nil, gegner.schussBis <= Self.huepferSchatten {
            let dx = spieler.x - gegner.x
            let dy = spieler.y - gegner.y
            let abstand = max(0.001, hypot(dx, dy))
            let weite = min(Self.huepferWeite, abstand)
            let grenze = Self.rand + 1 + gegner.halbmesser
            var zielX = min(max(gegner.x + dx / abstand * weite, grenze), Self.raumBreite - grenze)
            var zielY = min(max(gegner.y + dy / abstand * weite, grenze), Self.raumHoehe - grenze)
            Self.schiebeHeraus(x: &zielX, y: &zielY, halb: gegner.halbmesser, aus: bloecke)
            gegner.zielX = zielX
            gegner.zielY = zielY
        }
        guard let zielX = gegner.zielX, let zielY = gegner.zielY else { return }
        if gegner.schussBis <= 0 {
            gegner.x = zielX
            gegner.y = zielY
            gegner.zielX = nil
            gegner.zielY = nil
            gegner.schussBis = Self.huepferTakt
            return
        }
        // Im Flug: gleichmäßig auf den Schatten zu, über Säulen hinweg.
        let anteil = min(1, dt / max(dt, gegner.schussBis + dt))
        gegner.x += (zielX - gegner.x) * anteil
        gegner.y += (zielY - gegner.y) * anteil
    }

    private mutating func schiesse(von gegner: Gegner, tempo: Double) {
        let dx = spieler.x - gegner.x
        let dy = spieler.y - gegner.y
        let abstand = max(0.001, hypot(dx, dy))
        feindschuesse.append(Feindschuss(x: gegner.x, y: gegner.y,
                                         vx: dx / abstand * tempo, vy: dy / abstand * tempo))
    }

    /// Ein gerufener Krabbler neben seinem Beschwörer, auf der Seite zu Plingy. Er bringt keine Punkte.
    private mutating func rufe(fuer herr: Gegner, bloecke: [Kasten]) -> Gegner {
        let dx = spieler.x - herr.x
        let dy = spieler.y - herr.y
        let abstand = max(0.001, hypot(dx, dy))
        var krabbler = Self.neuerGegner(.krabbler, x: herr.x + dx / abstand * 9, y: herr.y + dy / abstand * 9,
                                        faktor: faktor, kennung: naechsteKennung, takt: 0)
        naechsteKennung += 1
        krabbler.punkte = 0
        krabbler.herr = herr.kennung
        Self.schiebeHeraus(x: &krabbler.x, y: &krabbler.y, halb: krabbler.halbmesser, aus: bloecke)
        return krabbler
    }

    // MARK: Minen

    /// Minen altern, vergehen nach `minenDauer` und zünden, sobald Plingy einer scharfen zu nahe kommt.
    mutating func minenSchritt(dt: Double) {
        guard !minen.isEmpty else { return }
        for index in minen.indices { minen[index].alter += dt }
        minen.removeAll { $0.alter >= Self.minenDauer }
        guard let index = minen.firstIndex(where: {
            $0.scharf && hypot($0.x - spieler.x, $0.y - spieler.y) < Self.minenRadius
        }) else { return }
        minen.remove(at: index)
        if verwundbar { verletzen() }
    }

    // MARK: Ende eines Gegners

    /// Was ein gefallener Gegner hinterlässt: Der Teiler zerfällt in Krabbler mit je einem Leben, und mit dem
    /// Beschwörer vergehen seine Krabbler.
    mutating func nachlass(von gefallen: [Gegner], in raum: inout Raum) {
        let bloecke = Self.kaesten(raum.saeulen)
        for gegner in gefallen {
            switch gegner.art {
            case .teiler:
                for stueck in 0 ..< Self.teilerStuecke {
                    let seite = Double(stueck) - Double(Self.teilerStuecke - 1) / 2
                    var krabbler = Self.neuerGegner(.krabbler, x: gegner.x + seite * 9, y: gegner.y, faktor: faktor,
                                                    kennung: naechsteKennung, takt: 0)
                    naechsteKennung += 1
                    krabbler.leben = 1
                    krabbler.maxLeben = 1
                    krabbler.punkte = 1
                    let grenze = Self.rand + 1 + krabbler.halbmesser
                    krabbler.x = min(max(krabbler.x, grenze), Self.raumBreite - grenze)
                    Self.schiebeHeraus(x: &krabbler.x, y: &krabbler.y, halb: krabbler.halbmesser, aus: bloecke)
                    raum.gegner.append(krabbler)
                }
            case .beschwoerer:
                raum.gegner.removeAll { $0.herr == gegner.kennung }
            case .krabbler, .speier, .waechter, .huepfer, .turm, .minenleger:
                break
            }
        }
    }
}
