import Foundation

extension PlingySchwarm {
    // MARK: Gegnerarten (Konzept C.4)

    /// Ab welcher Stufe und Welle eine Art kommt. Kriecher, Sprinter und Brocken folgen der alten Regel.
    static let freigabe: [Gegnerart: (stufe: Int, welle: Int)] = [
        .spucker: (1, 3), .jaeger: (3, 2), .spalter: (3, 3), .sprengling: (4, 2), .schirmer: (5, 4),
    ]
    /// Anteil der neuen Arten am Nachschub, sobald eine freigegeben ist.
    static let neuAnteil = 0.3

    /// Grundtempo der Gegner auf Stufe 1 und sein Zuwachs je Punkt Stufenfaktor. X1 hob den Zuwachs von 1,5 auf 5,5:
    /// Der fehlbare Spieler verlor auf Stufe 5 und 10 nur 0,15 und 0,21 Leben (Soll 0,40 und 0,60), jetzt 0,31 und 0,60.
    static let gegnerTempo = 16.0
    static let gegnerTempoJeFaktor = 5.5
    static let gegnerTempoJeWelle = 1.0
    /// Ab Stufe 6 werden die Gegner je Stufe 4 % schneller (der Stufenfaktor flacht dort ab).
    /// Je Stufe über 3 schnellere Gegner (Schwarm 2.0: früher als die 4 % ab Stufe 6), ab Stufe 8 nur noch halb so viel.
    static let tempoJeHoheStufe = 0.03

    /// Der Tempozuschlag der Stufe: +3 % je Stufe von 4 bis 7, danach +1,5 % je Stufe.
    static func stufenTempo(_ stufe: Int) -> Double {
        1 + tempoJeHoheStufe * Double(min(4, max(0, stufe - 3))) + tempoJeHoheStufe / 2 * Double(max(0, stufe - 7))
    }
    static let sprinterTempo = 1.45
    /// Die letzte Welle vor dem Boss (32 s, Wellen zu 6 s).
    static let letzteWelle = Int(bossAb / wellenDauer)
    static let spuckerAbstand = 38.0
    static let jaegerTempo = 62.0
    static let jaegerSprint = 1.2
    static let jaegerPause = 0.8
    static let jaegerBlinken = 0.3
    static let sprengAufblaehen = 0.6
    public static let sprengRadius = 12.0
    static let sprengAusloeser = 14.0
    static let sprengSchaden = 2
    public static let schirmRadius = 16.0
    static let eliteLeben = 5.0
    static let eliteGroesse = 1.25

    /// Schusstakt und Geschosstempo des Spuckers: 2,2 s und 42 auf Stufe 1, 1,6 s und 55 auf Stufe 10.
    static func spuckerSchuss(stufe: Int) -> (takt: Double, tempo: Double) {
        let anteil = min(1, Double(max(0, stufe - 1)) / 9)
        return (2.2 - 0.6 * anteil, 42 + 13 * anteil)
    }

    func istFrei(_ art: Gegnerart) -> Bool {
        guard let ab = Self.freigabe[art] else { return true }
        return stufe >= ab.stufe && welle >= ab.welle
    }

    /// Der Jäger blinkt die letzten 0,3 s seiner Pause, bevor er losspringt.
    public func jaegerBlinkt(_ gegner: Gegner) -> Bool {
        guard gegner.art == .jaeger, let uhr = gegner.uhr else { return false }
        let zyklus = uhr.truncatingRemainder(dividingBy: Self.jaegerPause + Self.jaegerSprint)
        return zyklus >= Self.jaegerPause - Self.jaegerBlinken && zyklus < Self.jaegerPause
    }

    /// Der Spucker lädt die letzten 0,5 s vor dem Schuss (die Mündung leuchtet).
    public func spuckerLaedt(_ gegner: Gegner) -> Bool {
        gegner.art == .spucker && (gegner.uhr ?? 9) < 0.5
    }

    // MARK: Horde

    /// Die Horde beginnt bei 60 % der Zeit bis zum Boss: 1 s Warnung, 3 s dreifacher Nachschub, 2 s Ruhe, dann ein
    /// sicherer Fund. Sie folgt allein der Uhr, ein Spielstand braucht dafür kein Feld.
    public static let hordeAb = 0.6 * bossAb
    static let hordeWarnung = 1.0
    static let hordeAnsturm = 3.0
    static let hordeRuhe = 2.0
    static let hordeFaktor = 3.0

    public nonisolated enum Hordephase: String, Sendable, Equatable {
        case warnung, ansturm, ruhe
    }

    public var hordephase: Hordephase? {
        guard boss == nil, ergebnis == nil else { return nil }
        let t = zeit - Self.hordeAb
        if t < 0 { return nil }
        if t < Self.hordeWarnung { return .warnung }
        if t < Self.hordeWarnung + Self.hordeAnsturm { return .ansturm }
        if t < Self.hordeWarnung + Self.hordeAnsturm + Self.hordeRuhe { return .ruhe }
        return nil
    }

    static var hordeFundZeit: Double { hordeAb + hordeWarnung + hordeAnsturm + hordeRuhe }

    // MARK: Wellen

    mutating func wellenSchritt(dt: Double) {
        if zeit >= wellenBis {
            welle += 1
            wellenBis += Self.wellenDauer
        }
        if boss != nil { return }
        if zeit - dt < Self.hordeFundZeit, zeit >= Self.hordeFundZeit {
            // Nach der Ruhe ein sicherer Fund in der Mitte des Felds.
            funde.append(Fund(art: .schild, x: Self.feldBreite / 2, y: Self.feldHoehe / 2 + 20, menge: 1))
        }
        let phase = hordephase
        if phase == .ruhe { return }
        // Einkreisen (Schwarm 2.0): der Ring ist der Nachschub; solange er wirkt, kommt sonst keiner.
        if aktivesEreignis?.art == .einkreisen { return }
        spawnBis -= dt
        guard spawnBis <= 0 else { return }
        spawne()
        if welle >= 6, zufall.doppel() < 0.3 { spawne() }
        spawnBis = max(0.3, 0.70 - 0.04 * Double(welle)) / druck
        if phase == .ansturm { spawnBis /= Self.hordeFaktor }
        // Schwarm 2.0: Spurt macht den Nachschub dichter, Splitter und Dunkel machen ihn dünner.
        spawnBis *= ereignisNachschub
    }

    /// Wählt die Art des nächsten Gegners: die alten drei nach ihrer Regel, dazu ein Anteil der freigegebenen neuen.
    mutating func naechsteArt(nurAlte: Bool = false) -> Gegnerart {
        if !nurAlte, aktivesEreignis?.art == .spurt { return .sprinter }
        let neue = nurAlte ? [] : Gegnerart.allCases.filter { Self.freigabe[$0] != nil && istFrei($0) }
        let wurf = zufall.doppel()
        if !neue.isEmpty, wurf < Self.neuAnteil {
            let art = neue[min(neue.count - 1, Int(zufall.doppel() * Double(neue.count)))]
            // Höchstens ein Schirmer zugleich.
            if art == .schirmer, gegner.contains(where: { $0.art == .schirmer }) { return .kriecher }
            return art
        }
        let rest = neue.isEmpty ? wurf : (wurf - Self.neuAnteil) / (1 - Self.neuAnteil)
        if welle >= 2, rest < 0.18 { return .brocken }
        if welle >= 1, rest < 0.5 { return .sprinter }
        return .kriecher
    }

    /// Ein Gegner vom Rand. Je dritte Welle ist der erste Gegner der Welle verstärkt (Elite).
    mutating func spawne() {
        let art = naechsteArt()
        let rand = zufall.doppel()
        let x: Double
        let y: Double
        if rand < 0.5 {
            x = 6 + 88 * zufall.doppel()
            y = -6
        } else if rand < 0.75 {
            x = -6
            y = 10 + 160 * zufall.doppel()
        } else if rand < 0.94 {
            x = Self.feldBreite + 6
            y = 10 + 160 * zufall.doppel()
        } else {
            x = 6 + 88 * zufall.doppel()
            y = Self.feldHoehe + 6
        }
        let elite = welle % 3 == 2 && eliteWelle != welle && boss == nil
        if elite { eliteWelle = welle }
        // An elite must leave its sure find; a bomblet that blows up at Plingy leaves nothing, so it is never elite.
        spawne(art: elite && art == .sprengling ? .kriecher : art, x: x, y: y, elite: elite)
    }

    /// Ein Gegner dieser Art an diesem Ort, mit den Werten der aktuellen Welle und Stufe.
    mutating func spawne(art: Gegnerart, x: Double, y: Double, elite: Bool = false, brut: Bool = false) {
        let faktor = Self.stufenFaktor(stufe)
        // In a long boss fight the waves keep counting; brood stays at the strength of the last wave.
        let welle = Double(min(welle, Self.letzteWelle))
        let grundLeben = max(1, Int((1.2 + 0.2 * welle) * pow(faktor, 0.1)))
        var leben = grundLeben
        let grundTempo = (Self.gegnerTempo + Self.gegnerTempoJeWelle * welle + Self.gegnerTempoJeFaktor * (faktor - 1))
            * druck * Self.stufenTempo(stufe)
            * gegnertempoHaken
        var tempo = grundTempo
        var halbmesser = 5.0
        var punkte = 1
        var uhr: Double?
        switch art {
        case .kriecher:
            break
        case .sprinter:
            tempo *= Self.sprinterTempo
            leben = max(1, Int(Double(leben) * 0.6))
            halbmesser = 4
            punkte = 2
        case .brocken:
            tempo *= 0.62
            leben = max(2, Int(Double(leben) * 2.2))
            halbmesser = 8
            punkte = 3
        case .spucker:
            tempo *= 0.8
            leben = 2 * grundLeben
            punkte = 3
            uhr = Self.spuckerSchuss(stufe: stufe).takt
        case .jaeger:
            tempo = 0
            halbmesser = 4
            punkte = 3
            uhr = 0
        case .spalter:
            tempo *= 0.62
            leben = max(2, Int(Double(leben) * 2.2))
            halbmesser = 8
            punkte = 3
        case .sprengling:
            tempo *= 1.3
            halbmesser = 4
            punkte = 2
        case .schirmer:
            tempo *= 0.7
            leben = 3 * grundLeben
            halbmesser = 7
            punkte = 4
        }
        leben = max(leben, Int((Double(leben) * gegnerLebenFaktor).rounded()))
        if elite {
            leben = Int((Double(leben) * Self.eliteLeben).rounded())
            halbmesser *= Self.eliteGroesse
            punkte *= 3
        }
        gegner.append(Gegner(kennung: naechsteKennung, art: art, x: x, y: y, leben: leben, maxLeben: leben,
                             halbmesser: halbmesser, tempo: tempo, punkte: punkte,
                             elite: elite ? true : nil, brut: brut ? true : nil, uhr: uhr))
        naechsteKennung += 1
    }

    /// Drei Kriecher, wo der Spalter fiel; sie tragen die Werte der aktuellen Welle.
    mutating func spalterKinder(von spalter: Gegner) -> [Gegner] {
        let vorher = gegner
        for index in 0 ..< 3 {
            let winkel = Double(index) * 2 * .pi / 3
            spawne(art: .kriecher, x: spalter.x + cos(winkel) * 5, y: spalter.y + sin(winkel) * 5)
        }
        let kinder = Array(gegner.dropFirst(vorher.count))
        gegner = vorher
        return kinder
    }

    // MARK: Bewegung

    mutating func gegnerSchritt(dt: Double) {
        var explodiert = Set<Int>()
        for index in gegner.indices {
            let dx = spieler.x - gegner[index].x
            let dy = spieler.y - gegner[index].y
            let abstand = hypot(dx, dy)
            let richtung = max(0.001, abstand)
            var zug = (dx / richtung, dy / richtung)
            switch gegner[index].art {
            case .spucker:
                spuckerSchritt(index, dt: dt, abstand: abstand, zug: &zug)
            case .jaeger:
                jaegerSchritt(index, dt: dt, zug: &zug)
            case .sprengling:
                if sprenglingSchritt(index, dt: dt, abstand: abstand) { explodiert.insert(gegner[index].kennung) }
                // While it swells, only the blast hurts: the 0.6 s are the warning.
                if gegner[index].zuendet ?? false { continue }
            default:
                break
            }
            gegner[index].x += zug.0 * gegner[index].tempo * dt
            gegner[index].y += zug.1 * gegner[index].tempo * dt
            wandAusweichen(index, dt: dt)
            if abstand < Self.kontaktRadius + gegner[index].halbmesser { spielerGetroffen() }
        }
        // Ein Sprengling, der bei Plingy explodiert, lässt nichts fallen.
        gegner.removeAll { explodiert.contains($0.kennung) }
    }

    /// Der Spucker hält Abstand und schießt gezielt; zu nah weicht er zurück.
    private mutating func spuckerSchritt(_ index: Int, dt: Double, abstand: Double, zug: inout (Double, Double)) {
        if abstand < Self.spuckerAbstand - 4 {
            zug = (-zug.0 * 0.6, -zug.1 * 0.6)
        } else if abstand <= Self.spuckerAbstand {
            zug = (0, 0)
        }
        let uhr = (gegner[index].uhr ?? 0) - dt
        guard uhr <= 0 else {
            gegner[index].uhr = uhr
            return
        }
        let schuss = Self.spuckerSchuss(stufe: stufe)
        gegner[index].uhr = schuss.takt
        let g = gegner[index]
        let laenge = max(0.001, abstand)
        feindschuesse.append(Feindschuss(x: g.x, y: g.y, vx: (spieler.x - g.x) / laenge * schuss.tempo,
                                         vy: (spieler.y - g.y) / laenge * schuss.tempo))
    }

    /// Der Jäger: 0,8 s Pause (die letzten 0,3 s blinkt er), dann 1,2 s Sprint in fester Richtung, schneller als
    /// Plingy. `tempo` trägt das aktuelle Tempo, damit die Vorausschau des Bots stimmt.
    private mutating func jaegerSchritt(_ index: Int, dt: Double, zug: inout (Double, Double)) {
        let zyklusLaenge = Self.jaegerPause + Self.jaegerSprint
        let vorher = gegner[index].uhr ?? 0
        let zyklus = (vorher + dt).truncatingRemainder(dividingBy: zyklusLaenge)
        gegner[index].uhr = zyklus
        if zyklus < Self.jaegerPause {
            gegner[index].tempo = 0
            return
        }
        if vorher < Self.jaegerPause || gegner[index].richtung == nil {
            gegner[index].richtung = atan2(zug.1, zug.0)
        }
        let winkel = gegner[index].richtung ?? 0
        zug = (cos(winkel), sin(winkel))
        gegner[index].tempo = Self.jaegerTempo * druck
    }

    /// Der Sprengling läuft an, bläht sich 0,6 s auf und explodiert. Liefert `true`, wenn er explodiert ist.
    private mutating func sprenglingSchritt(_ index: Int, dt: Double, abstand: Double) -> Bool {
        if gegner[index].zuendet ?? false {
            let uhr = (gegner[index].uhr ?? 0) + dt
            gegner[index].uhr = uhr
            gegner[index].tempo = 0
            gegner[index].halbmesser = 4 + (Self.sprengRadius - Self.kontaktRadius - 4)
                * min(1, uhr / Self.sprengAufblaehen)
            guard uhr >= Self.sprengAufblaehen else { return false }
            if abstand < Self.sprengRadius { spielerGetroffen() }
            return true
        }
        if abstand < Self.sprengAusloeser {
            gegner[index].zuendet = true
            gegner[index].uhr = 0
            gegner[index].tempo = 0
        }
        return false
    }
}
