import Foundation

extension PlingySpiel {
    // MARK: Flug: Schwelle und Regeln

    /// Schwelle A: the scored signals that call the Rauschfalke; beating him opens the defence. It grows with the
    /// flight level so that every flight lasts about as long as the other modes (B.1).
    public static func schwelleFlug(stufe: Int) -> Int {
        let stufe = min(max(stufe, 1), flugStufeMax)
        return schwelleStart + Int((schwelleProStufe * Double(stufe - 1)).rounded())
    }
    static let schwelleStart = 25
    static let schwelleProStufe = 3.0

    /// Checkpoints at a third and two thirds of the threshold: a lost life sets the counter back only to the last
    /// one reached.
    public static func sicherungsPunkte(schwelle: Int) -> [Int] { [schwelle / 3, schwelle * 2 / 3] }
    // Flight
    public static let vogelX = 26.0
    public static let halbBreite = 5.0
    public static let halbHoehe = 3.0
    static let schwerkraft = 200.0
    static let auftrieb = 66.0
    static let maxFall = 150.0
    static let saeulenBreite = 16.0
    static let lueckeStart = 62.0
    /// The narrowest gap still fits the figure (two half-heights) with room to steer: the level never closes it further.
    static let lueckeSpielbar = 20.0
    static let lueckeProZehnPunkte = 2.0
    /// X1: gap 1,6 and tempo 3,4 per level (before 1,0 and 3,0), so the highest level reaches B.2's 0,60 lost lives.
    static let lueckeProStufe = 1.6
    static let tempoStart = 34.0
    static let tempoProZehnPunkte = 3.0
    static let tempoMax = 64.0
    static let tempoProStufe = 3.4
    static let abstand = 52.0
    /// How far beyond the right edge columns already exist (not drawn there).
    static let saeulenVorlauf = 100.0
    static let mittenSprung = 46.0
    static let klappeDauer = 0.16
    static let stoerungDauer = 0.5
    /// The flight's own level: it counts 1 … 6.
    static let flugStufeMax = 6

    // MARK: Derived rules

    /// The gap narrows with the level and with the signals scored in this flight, never below the playable minimum.
    public var luecke: Double {
        max(Self.lueckeSpielbar,
            Self.lueckeStart - Self.lueckeProZehnPunkte * Double(stufenSignale / 10)
                - Self.lueckeProStufe * Double(flugStufe - 1))
    }

    /// The columns move faster with every ten signals, up to a cap, plus the level.
    public var tempo: Double {
        min(Self.tempoMax,
            Self.tempoStart + Self.tempoProZehnPunkte * Double(stufenSignale / 10)
                + Self.tempoProStufe * Double(flugStufe - 1))
    }

    /// The signals that tighten gap and tempo: only the first twenty, so a longer flight on a high level does not
    /// end in an unplayable gap.
    private var stufenSignale: Int { min(flug.fortschritt, 20) }

    public var klappeOffen: Bool { flug.klappeOffen(zeit: zeit) }

    /// The flight level 1 … 6 that picks the obstacles and the Rauschfalke's strength.
    var flugStufe: Int { min(max(stufe, 1), Self.flugStufeMax) }

    /// The checkpoint a lost life falls back to: the highest one reached, else zero.
    public static func sicherung(_ fortschritt: Int, schwelle: Int) -> Int {
        sicherungsPunkte(schwelle: schwelle).last { $0 <= fortschritt } ?? 0
    }

    /// This flight's threshold.
    public var flugSchwelle: Int { Self.schwelleFlug(stufe: flugStufe) }

    /// Where the checkpoints sit on the goal bar (0 … 1), for the marks the bar shows.
    public var flugZielMarken: [Double] {
        Self.sicherungsPunkte(schwelle: flugSchwelle).map {
            Double($0) / Double(flugSchwelle) * PlingyFlugRegeln.falkeAnteilVor
        }
    }

    /// The checkpoint this flight has reached.
    public var flugSicherung: Int { Self.sicherung(flug.fortschritt, schwelle: flugSchwelle) }

    // MARK: Lab

    /// Lab and tests only: the Rauschfalke with his last hit and a spark on Plingy — the next step starts the cut.
    public mutating func labKurzVorDemWechsel() {
        guard zustand == .laeuft else { return }
        modus = .flug
        wechsel = nil
        restzeit = 0
        flugStarten()
        flug.fortschritt = flugSchwelle
        flug.hoehe = 90
        flug.saeulen = []
        var falke = Falke(stufe: flugStufe)
        falke.alter = Falke.auftritt
        falke.y = 90
        falke.treffer = 1
        falke.funken = [FalkenFunke(x: Self.vogelX, y: 90)]
        flug.falke = falke
    }

    // MARK: Flight

    mutating func flugStarten() {
        flug = Flug()
        flug.starten(luecke: luecke, stufe: flugStufe, zufall: &zufall)
    }

    fileprivate mutating func flugSchritt(dt: Double, eingabe: PlingyEingabe) {
        if eingabe.tipp { ereignisse.append(.fluegel) }
        flug.schritt(dt: dt, tipp: eingabe.tipp, zeit: zeit, tempo: flugTempo, luecke: luecke, stufe: flugStufe,
                     zufall: &zufall, effekte: &effekte, ruhig: ruhig)
        ereignisse += flug.neueEreignisse
        flug.neueEreignisse.removeAll(keepingCapacity: true)
        if flug.drohneNeu {
            flug.drohneNeu = false
            ereignisse.append(.sonderGegner)
        }
        if flug.abgestuerzt {
            flug.abgestuerzt = false
            flug.abgestuerztGrund = nil
            // Die Schildfunke fängt den Treffer ab: kein Leben, kein Rücksetzen.
            if flug.schild {
                flug.schild = false
                flug.unverwundbar = max(flug.unverwundbar, FlugItem.schildSchutz)
                ereignisse.append(.schildGebrochen)
                if !ruhig { effekte.pause(0.04) }
                return
            }
            if !ruhig { effekte.pause(0.08) }
            lebenVerlust()
            return
        }
        if flug.punktZuwachs > 0 {
            punkte += flug.punktZuwachs
            // The counter stops at the threshold: from there on the Rauschfalke counts.
            flug.fortschritt = min(flugSchwelle, flug.fortschritt + flug.punktZuwachs)
            flug.punktZuwachs = 0
            ereignisse.append(.funke)
        }
        if flug.punkteZuwachs > 0 {
            punkte += flug.punkteZuwachs
            flug.punkteZuwachs = 0
        }
        if flug.falkeTrefferNeu > 0, let falke = flug.falke {
            punkte += Falke.punkteJeTreffer * flug.falkeTrefferNeu
            flug.falkeTrefferNeu = 0
            PlingyEffektSchicht.bossTreffer(x: Falke.x, y: falke.y, breite: 11, schaden: Falke.punkteJeTreffer,
                                            effekte: &effekte, ruhig: ruhig, ereignisse: &ereignisse)
            if falke.treffer <= 0 { falkeBesiegt(falke) }
            return
        }
        if flug.fortschritt >= flugSchwelle, flug.falke == nil, !flug.falkeBesiegt {
            flug.falkeStarten(stufe: flugStufe)
            if !ruhig { effekte.wackle(staerke: 0.8) }
            ereignisse.append(.bossPhase)
        }
    }

    private mutating func falkeBesiegt(_ falke: Falke) {
        punkte += Falke.punkteSieg
        flug.falke = nil
        flug.falkeBesiegt = true
        effekte.trefferBlitz(x: Falke.x, y: falke.y, breite: 22, hoehe: 16, magenta: true)
        effekte.splitter(x: Falke.x, y: falke.y, anzahl: 16, zufall: &zufall, gross: true)
        effekte.popup(x: Falke.x, y: falke.y - 10, wert: Falke.punkteSieg, text: "+\(Falke.punkteSieg)")
        if !ruhig {
            effekte.pause(0.15)
            effekte.wackle(staerke: 2)
        }
        beginneWechsel(zu: .abwehr)
    }

    /// A lost life: before the Rauschfalke the flight restarts at the last checkpoint; in his fight he stays with
    /// his remaining hits and only the thrown blocks and sparks are cleared.
    mutating func flugNachLebensverlust() {
        // Die Itemwirkungen enden mit dem Leben; der Schild war ohnehin verbraucht.
        flug.schild = false
        flug.magnet = 0
        flug.doppelfunken = 0
        flug.ruhepuls = 0
        flug.unverwundbar = 0
        flug.funkenkette = flug.kettenStart
        if var falke = flug.falke {
            falke.bloecke = []
            falke.funken = []
            falke.wurfUhr = falke.intervall + 0.6
            falke.funkeUhr = 0.8
            flug.hoehe = PlingySpiel.feldHoehe / 2
            flug.fall = 0
            flug.saeulen = []
            flug.drohne = nil
            flug.falke = falke
            return
        }
        let punkt = flugSicherung
        flugStarten()
        flug.fortschritt = punkt
    }
}

/// Der Flug als Modus: was der Spielrahmen und der Durchlauf von ihm wissen.
enum PlingyFlugRegeln: PlingySpielRegeln, PlingyDurchlaufRegeln {
    static let schluessel: [String] = [
        "plingy.modus.flug",
        "plingy.fortschritt.flug",
        "plingy.fortschritt.flug.falke",
        "plingy.einblendung.rauschfalke",
        "plingy.einblendung.sicherung",
        "plingy.einblendung.knapp",
        "plingy.gabe.sicherung",
        "plingy.gabe.schildfunke",
        "plingy.gabe.magnet",
        "plingy.gabe.doppelfunke",
        "plingy.gabe.ruhepuls",
        "plingy.gabe.funkenkette",
    ]

    static func modusStarten(_ spiel: inout PlingySpiel) { spiel.flugStarten() }

    /// Back to the start after the wall: one level harder.
    static func nachWechselStarten(_ spiel: inout PlingySpiel) {
        spiel.stufe += 1
        spiel.flugStarten()
    }

    static func nachLebensverlust(_ spiel: inout PlingySpiel) { spiel.flugNachLebensverlust() }

    static func schritt(_ spiel: inout PlingySpiel, dt: Double, eingabe: PlingyEingabe) {
        spiel.flugSchritt(dt: dt, eingabe: eingabe)
    }

    /// The signals fill the bar up to the threshold; the Rauschfalke's hits close the last part of the bar.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let spiel = lauf.spiel else { return 0 }
        return zielAnteil(spiel)
    }

    static func zielAnteil(_ spiel: PlingySpiel) -> Double {
        let flug = spiel.flug
        let signale = Double(min(flug.fortschritt, spiel.flugSchwelle)) / Double(spiel.flugSchwelle)
        guard let falke = flug.falke else { return flug.falkeBesiegt ? 1 : signale * falkeAnteilVor }
        let geschafft = Double(falke.gesamt - falke.treffer) / Double(max(1, falke.gesamt))
        return falkeAnteilVor + (1 - falkeAnteilVor) * geschafft
    }

    /// The part of the goal bar the signals fill; the rest belongs to the Rauschfalke.
    static let falkeAnteilVor = 0.85

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        // Ohne Simulation (hinter einer fortgesetzten Bilanz) kein Platzhalter „0/15“, sondern das Rundenergebnis.
        guard let spiel = lauf.spiel else { return PlingyRundeText.fortschrittOhneModus(lauf) }
        if let falke = spiel.flug.falke {
            return PlingyText.format("plingy.fortschritt.flug.falke", "\(falke.treffer)")
        }
        return PlingyText.format("plingy.fortschritt.flug", "\(spiel.flug.fortschritt)", "\(spiel.flugSchwelle)")
    }
}

extension PlingyFlugRegeln {
    /// Die Gabenleiste zeigt den Sicherungspunkt und die gehaltenen Items; die Wirkzeiten laufen als Balken (F2).
    static func hudInhalt(_ spiel: PlingySpiel) -> PlingyHUDInhalt {
        let flug = spiel.flug
        var wirkzeiten: [PlingyHUDInhalt.Wirkzeit] = []
        if flug.magnet > 0 {
            wirkzeiten.append(.init(kurz: "MAG", name: PlingyText.wert("plingy.gabe.magnet"),
                                    rest: flug.magnet, dauer: FlugItem.magnetDauer))
        }
        if flug.ruhepuls > 0 {
            wirkzeiten.append(.init(kurz: "RUH", name: PlingyText.wert("plingy.gabe.ruhepuls"),
                                    rest: flug.ruhepuls, dauer: FlugItem.ruhepulsDauer))
        }
        var gaben: [PlingyHUDInhalt.Gabe] = []
        let punkt = spiel.flugSicherung
        if punkt > 0 {
            gaben.append(.init(kurz: "S\(punkt)", name: PlingyText.format("plingy.gabe.sicherung", "\(punkt)"),
                               stapel: PlingySpiel.sicherungsPunkte(schwelle: spiel.flugSchwelle)
                                   .filter { $0 <= punkt }.count))
        }
        if flug.schild {
            gaben.append(.init(kurz: "SCH", name: PlingyText.wert("plingy.gabe.schildfunke"), stapel: 1))
        }
        if flug.doppelfunken > 0 {
            gaben.append(.init(kurz: "DF", name: PlingyText.wert("plingy.gabe.doppelfunke"),
                               stapel: flug.doppelfunken))
        }
        if flug.funkenkette >= 3 {
            gaben.append(.init(kurz: "×2", name: PlingyText.wert("plingy.gabe.funkenkette"), stapel: flug.funkenkette))
        }
        return PlingyHUDInhalt(wirkzeiten: wirkzeiten, gaben: gaben)
    }

    /// Der Tipp wirkt hier und beendet deshalb die Trefferpause.
    static let tippWirkt = true
}

// MARK: - Flug

extension PlingySpiel {
    public nonisolated struct Flug: Sendable, Equatable, Codable {
        public internal(set) var hoehe = PlingySpiel.feldHoehe / 2
        public internal(set) var fall = 0.0
        public internal(set) var saeulen: [Saeule] = []
        public internal(set) var klappeBis = 0.0
        public internal(set) var stoerung = 0.0
        public internal(set) var fortschritt = 0
        var punktZuwachs = 0
        var abgestuerzt = false
        var abgestuerztGrund: String?
        public internal(set) var drohne: Drohne?
        var drohnePause = Flug.drohneStartPause
        var drohneNeu = false
        /// Columns since the last pendulum, double gate and lull.
        var seitPendel = 0
        var seitTor = 0
        var seitFlaute = 0
        public internal(set) var falke: Falke?
        public internal(set) var falkeBesiegt = false
        var falkeTrefferNeu = 0

        // MARK: Items (C.1)

        public internal(set) var schild = false
        public internal(set) var magnet = 0.0
        public internal(set) var doppelfunken = 0
        public internal(set) var ruhepuls = 0.0
        public internal(set) var unverwundbar = 0.0
        public internal(set) var funkenkette = 0
        public internal(set) var knapp = 0
        public internal(set) var schildVerbraucht = 0
        public internal(set) var itemAufgenommen = 0
        /// Punkte, die nicht als Signal zählen (Kette, Knappflug, Doppelfunke, Item).
        var punkteZuwachs = 0
        /// Ereignisse eines Schritts, die der Rahmen einmal übernimmt (Item, Schild).
        var neueEreignisse: [PlingyEreignis] = []
        var rundenwerte: PlingyRundenwerte?

        static let drohneStartPause = 3.0

        init() {}

        private enum CodingKeys: String, CodingKey {
            case hoehe, fall, saeulen, klappeBis, stoerung, fortschritt, punktZuwachs, abgestuerzt, abgestuerztGrund
            case drohne, drohnePause, drohneNeu, seitPendel, seitTor, seitFlaute, falke, falkeBesiegt, falkeTrefferNeu
            case schild, magnet, doppelfunken, ruhepuls, unverwundbar, funkenkette, knapp, schildVerbraucht
            case itemAufgenommen, punkteZuwachs, rundenwerte
        }

        /// Flights saved before the obstacles, the Rauschfalke and the items existed still load without them.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hoehe = try c.decode(Double.self, forKey: .hoehe)
            fall = try c.decode(Double.self, forKey: .fall)
            saeulen = try c.decode([Saeule].self, forKey: .saeulen)
            klappeBis = try c.decode(Double.self, forKey: .klappeBis)
            stoerung = try c.decode(Double.self, forKey: .stoerung)
            fortschritt = try c.decode(Int.self, forKey: .fortschritt)
            punktZuwachs = try c.decode(Int.self, forKey: .punktZuwachs)
            abgestuerzt = try c.decode(Bool.self, forKey: .abgestuerzt)
            abgestuerztGrund = try c.decodeIfPresent(String.self, forKey: .abgestuerztGrund)
            drohne = try c.decodeIfPresent(Drohne.self, forKey: .drohne)
            drohnePause = try c.decodeIfPresent(Double.self, forKey: .drohnePause) ?? Flug.drohneStartPause
            drohneNeu = try c.decodeIfPresent(Bool.self, forKey: .drohneNeu) ?? false
            seitPendel = try c.decodeIfPresent(Int.self, forKey: .seitPendel) ?? 0
            seitTor = try c.decodeIfPresent(Int.self, forKey: .seitTor) ?? 0
            seitFlaute = try c.decodeIfPresent(Int.self, forKey: .seitFlaute) ?? 0
            falke = try c.decodeIfPresent(Falke.self, forKey: .falke)
            falkeBesiegt = try c.decodeIfPresent(Bool.self, forKey: .falkeBesiegt) ?? false
            falkeTrefferNeu = try c.decodeIfPresent(Int.self, forKey: .falkeTrefferNeu) ?? 0
            schild = try c.decodeIfPresent(Bool.self, forKey: .schild) ?? false
            magnet = try c.decodeIfPresent(Double.self, forKey: .magnet) ?? 0
            doppelfunken = try c.decodeIfPresent(Int.self, forKey: .doppelfunken) ?? 0
            ruhepuls = try c.decodeIfPresent(Double.self, forKey: .ruhepuls) ?? 0
            unverwundbar = try c.decodeIfPresent(Double.self, forKey: .unverwundbar) ?? 0
            funkenkette = try c.decodeIfPresent(Int.self, forKey: .funkenkette) ?? 0
            knapp = try c.decodeIfPresent(Int.self, forKey: .knapp) ?? 0
            schildVerbraucht = try c.decodeIfPresent(Int.self, forKey: .schildVerbraucht) ?? 0
            itemAufgenommen = try c.decodeIfPresent(Int.self, forKey: .itemAufgenommen) ?? 0
            punkteZuwachs = try c.decodeIfPresent(Int.self, forKey: .punkteZuwachs) ?? 0
            rundenwerte = try c.decodeIfPresent(PlingyRundenwerte.self, forKey: .rundenwerte)
        }

        func klappeOffen(zeit: Double) -> Bool { zeit < klappeBis }

        /// True while Plingy sits in a Flaute field.
        public var inFlaute: Bool {
            saeulen.contains { $0.inFlaute(x: PlingySpiel.vogelX, y: hoehe) }
        }

        mutating func starten(luecke: Double, stufe: Int = 1, zufall: inout PlingyZufall) {
            self = Flug()
            saeulen.append(neueSaeule(bei: PlingySpiel.feldBreite, luecke: luecke, stufe: stufe, zufall: &zufall))
        }

        mutating func falkeStarten(stufe: Int) {
            falke = Falke(stufe: stufe)
            saeulen.removeAll { $0.x >= PlingySpiel.feldBreite }
            drohne = nil
        }

        /// Die Schildfunke fängt den nächsten Treffer ab: kein Leben, kein Rücksetzen (C.1).
        mutating func schildFaengtAb() -> Bool {
            guard schild else { return false }
            schild = false
            schildVerbraucht += 1
            unverwundbar = max(unverwundbar, FlugItem.schildSchutz)
            funkenkette = kettenStart
            neueEreignisse.append(.schildGebrochen)
            return true
        }

        mutating func schritt(dt: Double, tipp: Bool, zeit: Double, tempo: Double, luecke: Double, stufe: Int,
                              zufall: inout PlingyZufall, effekte: inout PlingyEffekte, ruhig: Bool) {
            // Wirkzeiten der Items laufen mit dem Flug.
            if unverwundbar > 0 { unverwundbar = max(0, unverwundbar - dt) }
            if magnet > 0 { magnet = max(0, magnet - dt) }
            if ruhepuls > 0 { ruhepuls = max(0, ruhepuls - dt) }
            let laufTempo = tempo * (ruhepuls > 0 ? FlugItem.ruhepulsFaktor : 1)

            if tipp {
                fall = -(inFlaute ? Hindernis.flauteAuftrieb : PlingySpiel.auftrieb)
                klappeBis = zeit + PlingySpiel.klappeDauer
            }
            fall = min(fall + PlingySpiel.schwerkraft * dt, PlingySpiel.maxFall)
            if stoerung > 0 { stoerung = max(0, stoerung - dt) }
            for index in saeulen.indices { saeulen[index].alter += dt }

            // Relative frame: the bird moves right through the static columns. A swept circle cannot skip a pillar.
            var koerper: [PlingyKollision.Rechteck] = []
            for saeule in saeulen {
                let lueckeOben = saeule.mitte - saeule.luecke / 2
                let lueckeUnten = saeule.mitte + saeule.luecke / 2
                koerper.append(PlingyKollision.Rechteck(x: saeule.x, y: 0,
                                                        breite: saeule.breite, hoehe: max(0, lueckeOben)))
                koerper.append(PlingyKollision.Rechteck(x: saeule.x, y: lueckeUnten,
                                                        breite: saeule.breite,
                                                        hoehe: max(0, PlingySpiel.feldHoehe - lueckeUnten)))
            }
            let dx = laufTempo * dt
            let dy = fall * dt
            if let (index, treffer) = PlingyKollision.ersterTreffer(x: PlingySpiel.vogelX, y: hoehe,
                                                                     radius: PlingySpiel.halbHoehe,
                                                                     dx: dx, dy: dy, gegen: koerper) {
                if unverwundbar > 0 {
                    // Der Schild hat gerade abgefangen: Plingy fliegt für einen Wimpernschlag hindurch.
                } else if schildFaengtAb() {
                    // Kein Leben, kein Rücksetzen: er gleitet in die Lücke der getroffenen Säule.
                    let saeule = index / 2
                    if saeule < saeulen.count { hoehe = saeulen[saeule].mitte }
                    fall = 0
                } else {
                    hoehe = treffer.y
                    abstuerzen("saeule", effekte: &effekte, ruhig: ruhig)
                    return
                }
            }
            hoehe += dy
            if hoehe < PlingySpiel.halbHoehe {
                hoehe = PlingySpiel.halbHoehe
                fall = max(fall, 0)
            }

            for index in saeulen.indices { saeulen[index].x -= laufTempo * dt }

            // Funken: der Magnet zieht sie aus bis zu 30 Einheiten Entfernung an.
            for index in saeulen.indices where saeulen[index].funke && !saeulen[index].funkeGenommen {
                let funkeX = saeulen[index].x + saeulen[index].breite / 2
                let reichweite = magnet > 0 ? FlugItem.magnetReichweite : 0
                if abs(funkeX - PlingySpiel.vogelX) < PlingySpiel.halbBreite + 3 + reichweite,
                   abs(saeulen[index].mitte - hoehe) < PlingySpiel.halbHoehe + 3 + reichweite {
                    saeulen[index].funkeGenommen = true
                    punktZuwachs += 1
                    funkenkette += 1
                    if doppelfunken > 0 {
                        doppelfunken -= 1
                        punkteZuwachs += 1
                    }
                    if funkenkette >= 3 { punkteZuwachs += 1 }
                    effekte.popup(x: funkeX, y: saeulen[index].mitte, wert: 1)
                }
            }

            // Items: sie liegen in der Lücke an der Stelle des Funkens.
            for index in saeulen.indices where saeulen[index].item != nil && !saeulen[index].itemGenommen {
                guard let art = saeulen[index].item else { continue }
                let itemX = saeulen[index].x + saeulen[index].breite / 2
                if abs(itemX - PlingySpiel.vogelX) < PlingySpiel.halbBreite + 4,
                   abs(saeulen[index].mitte - hoehe) < PlingySpiel.halbHoehe + 4 {
                    saeulen[index].itemGenommen = true
                    itemAufgenommen += 1
                    punkteZuwachs += FlugItem.punkte
                    switch art {
                    case .schildfunke: schild = true
                    case .magnet: magnet = FlugItem.magnetDauer
                    case .doppelfunke: doppelfunken = FlugItem.doppelfunkeFunken
                    case .ruhepuls: ruhepuls = FlugItem.ruhepulsDauer
                    }
                    neueEreignisse.append(.itemGenommen)
                    effekte.popup(x: itemX, y: saeulen[index].mitte, wert: FlugItem.punkte)
                }
            }

            for index in saeulen.indices where !saeulen[index].passiert {
                guard saeulen[index].x + saeulen[index].breite < PlingySpiel.vogelX - PlingySpiel.halbBreite
                else { continue }
                saeulen[index].passiert = true
                punktZuwachs += 1
                let saeule = saeulen[index]
                // Knappflug: weniger als 3 Einheiten zwischen Körper und Lückenrand.
                let oben = saeule.mitte - saeule.luecke / 2
                let unten = saeule.mitte + saeule.luecke / 2
                let abstand = min(hoehe - oben, unten - hoehe) - PlingySpiel.halbHoehe
                if abstand >= 0, abstand < FlugItem.knappGrenze {
                    knapp += 1
                    punkteZuwachs += 1
                    effekte.popup(x: PlingySpiel.vogelX + 8, y: hoehe, wert: 1)
                }
                // Ein ausgelassener Funke beendet die Kette.
                if saeule.funke && !saeule.funkeGenommen { funkenkette = kettenStart }
            }
            if punktZuwachs > 0, (fortschritt + punktZuwachs) % 10 == 0 {
                stoerung = PlingySpiel.stoerungDauer
            }

            if hoehe + PlingySpiel.halbHoehe > PlingySpiel.feldHoehe {
                if unverwundbar > 0 {
                    hoehe = PlingySpiel.feldHoehe - PlingySpiel.halbHoehe
                    fall = -40
                } else if schildFaengtAb() {
                    hoehe = PlingySpiel.feldHoehe - PlingySpiel.halbHoehe - 1
                    fall = -80
                } else {
                    abgestuerzt = true
                    abgestuerztGrund = "boden"
                    return
                }
            }
            if drohneSchritt(dt: dt, tempo: tempo, stufe: stufe, zufall: &zufall) {
                if unverwundbar > 0 {
                    // abgefangen
                } else if schildFaengtAb() {
                    drohne = nil
                } else {
                    abstuerzen("drohne", effekte: &effekte, ruhig: ruhig)
                    return
                }
            }
            if falkeSchritt(dt: dt, tempo: tempo, zufall: &zufall, effekte: &effekte) {
                if unverwundbar > 0 {
                    // abgefangen
                } else if schildFaengtAb() {
                    // Der Block ist verpufft; die Unverwundbarkeit trägt ihn hinaus.
                } else {
                    abstuerzen("falke", effekte: &effekte, ruhig: ruhig)
                    return
                }
            }

            saeulen.removeAll { $0.x + $0.breite < -20 }
            // Columns are made one stretch ahead of the right edge, so the drone knows the pair it will meet Plingy
            // between. The Rauschfalke pauses them: the ones in view fly out, no new ones come.
            if falke == nil, let letzte = saeulen.last,
               letzte.x < PlingySpiel.feldBreite + PlingySpiel.saeulenVorlauf - PlingySpiel.abstand {
                saeulenAnhaengen(luecke: luecke, stufe: stufe, zufall: &zufall)
            }
        }

        private mutating func abstuerzen(_ grund: String, effekte: inout PlingyEffekte, ruhig: Bool) {
            abgestuerzt = true
            abgestuerztGrund = grund
            if !ruhig { effekte.wackle(staerke: 1.0) }
        }

        // MARK: Columns and obstacles

        /// Appends the next column, now and then as a pendulum column, a double gate or with a lull.
        private mutating func saeulenAnhaengen(luecke: Double, stufe: Int, zufall: inout PlingyZufall) {
            seitPendel += 1
            seitTor += 1
            seitFlaute += 1
            let x = max(PlingySpiel.feldBreite, (saeulen.last?.x ?? 0) + PlingySpiel.abstand)
            var neu = neueSaeule(bei: x, luecke: luecke, stufe: stufe, zufall: &zufall)
            let wurf = zufall.doppel()
            let vorher = saeulen.last
            if stufe >= Hindernis.torAb, seitTor >= Hindernis.torJede, vorher?.pendel == 0, wurf < 0.35 {
                seitTor = 0
                neu.tor = 1
                let rand = luecke / 2 + 14
                let versatz = (zufall.doppel() * 2 - 1) * Hindernis.torVersatz
                let mitte = min(max(neu.lueckeMitte + versatz, rand), PlingySpiel.feldHoehe - rand)
                var zweite = Saeule(x: neu.x + Hindernis.torAbstand, lueckeMitte: mitte, luecke: luecke,
                                    breite: PlingySpiel.saeulenBreite, funke: zufall.doppel() < 0.34,
                                    funkeGenommen: false, passiert: false, tor: 2)
                if !zweite.funke { zweite.item = FlugItem.wurf(stufe: stufe, faktor: itemFaktor, zufall: &zufall) }
                saeulen.append(neu)
                saeulen.append(zweite)
                return
            }
            if stufe >= Hindernis.flauteAb, seitFlaute >= Hindernis.flauteJede, wurf < 0.6 {
                seitFlaute = 0
                neu.flaute = true
            } else if stufe >= Hindernis.pendelAb, seitPendel >= Hindernis.pendelJede, vorher?.tor != 2, wurf < 0.8 {
                seitPendel = 0
                let amplitude = Hindernis.stufenWert(stufe, von: Hindernis.pendelAmplitude.eins,
                                                     bis: Hindernis.pendelAmplitude.sechs)
                neu.pendel = amplitude
                neu.periode = Hindernis.stufenWert(stufe, von: Hindernis.pendelPeriode.eins,
                                                   bis: Hindernis.pendelPeriode.sechs)
                // The swing must stay in the field and within the reach from the previous gap.
                let rand = luecke / 2 + 14 + amplitude
                var mitte = neu.lueckeMitte
                if let vorher {
                    let sprung = PlingySpiel.mittenSprung - amplitude
                    mitte = min(max(mitte, vorher.mitte - sprung), vorher.mitte + sprung)
                }
                neu.lueckeMitte = min(max(mitte, rand), PlingySpiel.feldHoehe - rand)
            }
            saeulen.append(neu)
        }

        private func neueSaeule(bei x: Double, luecke: Double, stufe: Int = 1,
                                zufall: inout PlingyZufall) -> Saeule {
            let rand = luecke / 2 + 14
            var mitte = rand + (PlingySpiel.feldHoehe - 2 * rand) * zufall.doppel()
            if let vorherige = saeulen.last {
                // After a pendulum column the jump is shorter by its swing.
                let sprung = PlingySpiel.mittenSprung - vorherige.pendel
                mitte = min(max(mitte, vorherige.lueckeMitte - sprung), vorherige.lueckeMitte + sprung)
                mitte = min(max(mitte, rand), PlingySpiel.feldHoehe - rand)
            }
            let funke = zufall.doppel() < 0.34
            // Eine Säule trägt höchstens eines von beidem: Funke oder Item.
            let item = funke ? nil : FlugItem.wurf(stufe: stufe, faktor: itemFaktor, zufall: &zufall)
            return Saeule(x: x, lueckeMitte: mitte, luecke: luecke, breite: PlingySpiel.saeulenBreite,
                          funke: funke, funkeGenommen: false, passiert: false, item: item)
        }

        /// The Stördrohne: it shows its mark first, then flies against Plingy. It starts so that it meets Plingy
        /// between two columns, never inside a gate. Returns true when it touches Plingy.
        private mutating func drohneSchritt(dt: Double, tempo: Double, stufe: Int,
                                            zufall: inout PlingyZufall) -> Bool {
            drohnePause = max(0, drohnePause - dt)
            if var flieger = drohne {
                if flieger.warnung > 0 {
                    flieger.warnung = max(0, flieger.warnung - dt)
                } else {
                    flieger.x -= Hindernis.drohneTempo * tempo * dt
                }
                drohne = flieger.x < -8 ? nil : flieger
                return flieger.warnung == 0
                    && abs(flieger.x - PlingySpiel.vogelX) < Hindernis.drohneHalbBreite + PlingySpiel.halbHoehe
                    && abs(flieger.y - hoehe) < Hindernis.drohneHalbHoehe + PlingySpiel.halbHoehe
            }
            guard stufe >= Hindernis.drohneAb, falke == nil, drohnePause == 0 else { return false }
            // It appears at the right edge, waits out its warning and then flies at 1.3 times the column tempo: by
            // the time it reaches Plingy the columns have moved `vorlauf` further. It starts when the middle between
            // two columns (never the two columns of a gate) will be at Plingy then.
            let ankunft = PlingySpiel.feldBreite + 4
            let vorlauf = (ankunft - PlingySpiel.vogelX) / Hindernis.drohneTempo + Hindernis.drohneWarnung * tempo
            let paar = zip(saeulen, saeulen.dropFirst()).first { vorne, hinten in
                let mitte = (vorne.x + vorne.breite + hinten.x) / 2 - vorlauf
                return vorne.tor != 1 && mitte <= PlingySpiel.vogelX && mitte > PlingySpiel.vogelX - tempo * dt - 1e-9
            }
            guard let (vorne, hinten) = paar else { return false }
            // Plingy changes from one gap to the next where they meet: the drone keeps clear of that path, swing
            // included.
            let weg = min(vorne.lueckeMitte - vorne.pendel, hinten.lueckeMitte - hinten.pendel)
                ... max(vorne.lueckeMitte + vorne.pendel, hinten.lueckeMitte + hinten.pendel)
            let frei = Hindernis.drohneHoehen.filter {
                max(weg.lowerBound - $0, $0 - weg.upperBound, 0) >= Hindernis.drohneWegAbstand
            }
            guard !frei.isEmpty else { return false }
            let y = frei[min(frei.count - 1, Int(zufall.doppel() * Double(frei.count)))]
            drohne = Drohne(x: ankunft, y: y, warnung: Hindernis.drohneWarnung)
            let abstand = Hindernis.stufenWert(stufe, von: Hindernis.drohneAbstand.drei,
                                               bis: Hindernis.drohneAbstand.sechs, ab: Hindernis.drohneAb)
            drohnePause = abstand + 1.5 * zufall.doppel()
            drohneNeu = true
            return false
        }
    }
}
