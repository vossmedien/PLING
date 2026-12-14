import Foundation

/// Ein Durchlauf: alle Modi des Spielflusses als eine Runde, danach die nächste Runde in neuer Reihenfolge. Perks, Waffen und
/// Deck bleiben im Durchlauf erhalten, Sterne wandern über Durchläufe. Er lässt sich jederzeit pausieren, verlassen
/// und auf einem anderen Gerät fortsetzen.
///
/// Rundenregel (Vertrag A7): Nur ein erreichtes Modusziel führt in den nächsten Modus. Ein Fehler kostet ein Leben des
/// Durchlaufs, der Modus geht weiter oder setzt kurz zurück. Sind alle Leben weg, endet der Durchlauf (`vorbei`) mit
/// seinem Punktestand für den Bestwert; es folgt kein Wechsel. Die Leben wandern von Modus zu Modus mit.
public nonisolated struct PlingyDurchlauf: Sendable, Equatable, Codable {
    public nonisolated enum Zustand: String, Sendable, Codable, Equatable {
        /// `bilanz`: die Runde ist gespielt, die Rundenbilanz wartet auf die Wahl der Rundengabe (Konzept D.2).
        case bereit, laeuft, wechsel, bilanz, pausiert, vorbei
    }

    /// Der Moduswechsel des Durchlaufs. Es gibt genau einen Weg für alle Modi, den der bestehenden Modi aus
    /// `PlingySpiel`: Die Eingabe ist gesperrt, die Kamera (`blick`) blendet weich vom alten zum neuen Modus, in der
    /// Mitte wird der Zielmodus aufgebaut, und die Ansicht blendet das alte Bild aus, während das neue aufblendet.
    public nonisolated struct Wechsel: Sendable, Equatable, Codable {
        public var von: PlingyModus
        public var ziel: PlingyModus
        /// Runde und Platz des Zielmodus; am Ende einer Runde beginnt mit dem Wechsel die nächste.
        public var zielRunde: Int
        public var zielIndex: Int
        public var rest: Double
        public var umgeschaltet: Bool

        public var fortschritt: Double {
            min(1, max(0, 1 - rest / PlingyDurchlauf.wechselDauer))
        }
    }

    /// Gleich lang wie der Schnitt der bestehenden Modi.
    public static let wechselDauer = PlingySpiel.wechselDauer
    /// Ein Durchlauf, in dem der Bot die Runde 20 erreicht (A3).
    public static let schaffbareRunde = 20
    /// Die Leben eines Durchlaufs (vor den Sternen). Sie gelten für alle Modi zusammen (#25).
    public static let lebenStart = 3
    /// Mehr Leben trägt kein Durchlauf (#25): gekaufte Startleben, Heilungen der Modi und Rundenboni deckeln darauf.
    public static let lebenGrenze = 5
    /// Stände älterer Fassungen durften bis 13 Leben tragen (Gewölbe mit allen Stärkungen und Sternleben). Sie bleiben
    /// plausibel, damit ein pausierter Lauf beim Update nicht verworfen wird; das Fortsetzen deckelt sie auf die Grenze.
    public static let standLebenGrenze = PlingyGewoelbe.lebenStart + PlingyGewoelbe.staerkeMax
        + PlingySterne.Vorteil.startLeben.hoechsteStufe
    /// Ganze Runden mit Lebensverlust ergeben Herz-Splitter; so viele ergeben ein Leben.
    public static let splitterJeLeben = 3
    /// Ein Bonusleben über der Grenze wird zu Punkten (vor dem Kurvenfaktor der geschafften Runde).
    public static let ueberschussPunkte = 250

    /// Die Startleben eines Durchlaufs mit den gekauften Sternleben, nie über der Grenze.
    public static func startLeben(_ sterne: PlingySterne) -> Int {
        min(lebenGrenze, lebenStart + sterne.startLeben)
    }

    public internal(set) var saat: UInt64
    public internal(set) var runde = 1
    public internal(set) var reihenfolge: [PlingyModus]
    public internal(set) var index = 0
    public internal(set) var zustand: Zustand = .bereit

    public internal(set) var punkte = 0
    /// Die Leben des Durchlaufs. Während ein Modus läuft, zählt dessen Simulation sie mit; am Modusende gehen sie weiter.
    public internal(set) var leben = PlingyDurchlauf.lebenStart
    /// Herz-Splitter aus Runden mit Lebensverlust (0 … `splitterJeLeben` − 1).
    public internal(set) var herzSplitter = 0
    /// Ob in der laufenden Runde noch kein Leben verloren ging; am Rundenende gibt das „Perfekte Runde“.
    public internal(set) var rundeOhneVerlust = true
    public internal(set) var sterne: PlingySterne
    /// Die Perks des Durchlaufs (Schwarm).
    public internal(set) var perks: [PlingySchwarm.PerkStufe] = []
    /// Das Deck des Durchlaufs (Duell).
    public internal(set) var deck: [PlingyDuell.Kartenart] = []
    /// Waffen und Stärkungen des Durchlaufs (Gewölbe).
    public internal(set) var waffen: [PlingyGewoelbe.Waffe] = [.stakkato]
    public internal(set) var aktuelleWaffe: PlingyGewoelbe.Waffe = .stakkato
    public internal(set) var staerkungen: [PlingyGewoelbe.Staerkung: Int] = [:]

    public internal(set) var spiel: PlingySpiel?
    public internal(set) var schwarm: PlingySchwarm?
    public internal(set) var duell: PlingyDuell?
    public internal(set) var gewoelbe: PlingyGewoelbe?
    public internal(set) var turmwacht: PlingyTurmwacht?
    public internal(set) var kartenzug: PlingyKartenzug?
    /// Das Deck des Kartenzugs; es wächst über den Durchlauf (leer: Startdeck).
    public internal(set) var kartenzugDeck: [PlingyKartenzug.Karte] = []

    /// Nicht nil, solange der Moduswechsel läuft.
    public internal(set) var wechsel: Wechsel?
    /// Die Effekte des Wechsels (Funkenregen, Wackeln). Sie laufen mit dem Durchlauf und unabhängig vom Modus, damit
    /// auch ein Wechsel zwischen zwei neuen Modi den gleichen Übergang bekommt.
    public internal(set) var effekte = PlingyEffekte()
    public internal(set) var effektZeit = 0.0
    /// „Bewegung reduzieren“/„Ruhige Darstellung“: kein Wackeln, die Bestandsmodi dämpfen ihre Effekte.
    public internal(set) var ruhig = false
    /// Ereignisse seit dem letzten `nimmEreignisse()`: die der Bestandsmodi und der eigene Moduswechsel.
    public internal(set) var ereignisse: [PlingyEreignis] = []
    /// Wie viele Runden in diesem Durchlauf vollständig gespielt wurden.
    public internal(set) var rundenFertig = 0
    /// Ein Perk-Neuwurf je Aufstieg, wenn der Sternvorteil gekauft ist.
    public internal(set) var neuwurfBenutzt = false
    /// Was in diesem Durchlauf je Modus herauskam: Runde, Modus, gewonnen, Punkte.
    public internal(set) var verlauf: [Modusergebnis] = []
    /// Die Rundengaben des Durchlaufs (Konzept D.2), höchstens `PlingyRundengabe.hoechstens`.
    public internal(set) var rundengaben: [PlingyRundengabe] = []
    /// Nicht nil, solange die Rundenbilanz offen ist.
    public internal(set) var bilanz: PlingyRundenbilanz?
    /// Lebensverluste im laufenden Modus, für die Bilanz.
    public internal(set) var modusVerloren = 0
    /// „Reserve“ hat in dieser Runde schon einen Lebensverlust abgefangen.
    public internal(set) var reserveBenutzt = false
    /// Das „Startschild“ der Sterne wartet noch auf den ersten Modus des Durchlaufs.
    var startSchildOffen = false

    public init(saat: UInt64 = UInt64.random(in: 1 ... .max), sterne: PlingySterne = PlingySterne()) {
        self.saat = saat
        self.sterne = sterne
        self.reihenfolge = PlingyReihenfolge.runde(1, saat: saat)
    }

    // MARK: Abgeleitete Werte

    public var modus: PlingyModus { reihenfolge[min(max(0, index), reihenfolge.count - 1)] }
    public var kurve: PlingyKurve { PlingyKurve.parameter(runde) }
    /// Die drei bestehenden Modi bleiben unter ihrer eigenen, niedrigeren Obergrenze: dort sind die Szenen enger.
    public var bestandsStufe: Int { min(6, kurve.modusStufe) }
    /// Auch das Duell bleibt unter einer gedeckelten Stufe; darüber ist es für den definierten Bot nicht mehr
    /// verlässlich gewinnbar, und die Kurve soll Runde 20 schaffbar halten.
    public var duellStufe: Int { min(3, kurve.modusStufe) }
    public var wechselZiel: PlingyModus? { wechsel?.ziel }
    /// Der Name im HUD: während des Wechsels schon der Zielmodus.
    public var modusName: String { wechsel?.ziel.name ?? modus.name }

    /// Wie weit das Ziel des laufenden Modus erreicht ist (0 … 1), für die Zielanzeige im HUD (Vertrag A7).
    public var zielAnteil: Double {
        min(1, max(0, modus.regeln.zielAnteil(self)))
    }

    /// Die Zähler des laufenden Modus für das HUD.
    public var fortschrittText: String { modus.regeln.fortschrittText(self) }

    /// Die Kamera des Augenblicks: im Wechsel weich vom alten zum neuen Modus gemischt, sonst die des Modus.
    public var blick: PlingySpiel.Blick {
        guard let wechsel else { return modus.blick }
        return PlingySpiel.Blick.mischen(wechsel.von.blick, wechsel.ziel.blick,
                                         PlingySpiel.Uebergang.sanft(wechsel.fortschritt))
    }

    /// The clock of the running mode's simulation. It stands still in a frame without a fixed step and during a hit
    /// stop, so the view can tell a figure held by a wall from one whose world simply did not move this frame.
    public var simulationsZeit: Double? { modus.regeln.simulationsZeit(self) }

    /// Die Ansicht setzt das aus der Umgebung; es gilt auch für jeden später aufgebauten Bestandsmodus.
    public mutating func setzeRuhig(_ an: Bool) {
        ruhig = an
        spiel?.setzeRuhig(an)
    }

    /// Gibt die gesammelten Ereignisse genau einmal an die Ansicht und leert die Liste.
    public mutating func nimmEreignisse() -> [PlingyEreignis] {
        let gesammelt = ereignisse
        ereignisse.removeAll(keepingCapacity: true)
        return gesammelt
    }

    // MARK: Übergänge

    public mutating func starten(ab startRunde: Int = 1) {
        runde = max(1, startRunde)
        reihenfolge = PlingyReihenfolge.runde(runde, saat: saat)
        index = 0
        punkte = 0
        leben = Self.startLeben(sterne)
        herzSplitter = 0
        rundeOhneVerlust = true
        rundenFertig = 0
        verlauf = []
        rundengaben = []
        bilanz = nil
        modusVerloren = 0
        reserveBenutzt = false
        startSchildOffen = sterne.startSchild
        perks = []
        deck = []
        kartenzugDeck = []
        waffen = [.stakkato]
        aktuelleWaffe = .stakkato
        staerkungen = [:]
        wechsel = nil
        effekte = PlingyEffekte()
        zustand = .laeuft
        modusStarten()
        ereignisse = [.start]
    }

    /// Baut die Simulation des aktuellen Modus mit den Werten des Durchlaufs auf.
    public mutating func modusStarten() { modusStarten(saat: saat) }

    /// `startSaat` ist die Saat dieses Starts: sonst die des Durchlaufs, für einen neuen Duellversuch eine abgeleitete.
    mutating func modusStarten(saat startSaat: UInt64) {
        spiel = nil
        schwarm = nil
        duell = nil
        gewoelbe = nil
        turmwacht = nil
        kartenzug = nil
        neuwurfBenutzt = false
        // Mitten im Wechsel bleibt der Durchlauf im Wechsel; der neue Modus blendet erst auf.
        if wechsel == nil { zustand = .laeuft }
        modus.regeln.modusStarten(&self, saat: startSaat)
        rundenwerteAnwenden()
        // Das Ziel des Modus, kurz eingeblendet, damit klar ist, was zu tun ist (Vertrag A7). Der Rundenbonus vom Ende
        // der vorigen Runde bleibt stehen; die Ziele kennt man ab der zweiten Runde.
        if let laufend = effekte.einblendung, laufend.rest > 0,
           Self.rundenEinblendungen.contains(laufend.schluessel) { return }
        let ziel = PlingyEffektSchicht.zielEinblendung(modus)
        effekte.einblendung = PlingyEffekte.Einblendung(schluessel: ziel.schluessel, argumente: ziel.argumente,
                                                        art: .info, rest: 1.9, dauer: 1.9)
    }

    /// Ein Schritt mit echter vergangener Zeit. Die Bestandsmodi teilen sie selbst in feste Schritte
    /// (`PlingySpiel.festerSchritt`); Schwarm und Gewölbe bekommen höchstens 1/20 s je Aufruf. Während des Wechsels
    /// ist die Eingabe gesperrt, und nur die Effekte laufen weiter.
    public mutating func schritt(dt: Double, eingabe: PlingyEingabe = PlingyEingabe()) {
        // Nach dem Ende steht alles: der Endbildschirm liegt über einem stillen Bild und nennt die Niederlage selbst.
        guard zustand == .laeuft || zustand == .wechsel || zustand == .bilanz else { return }
        let dt = min(max(dt, 0), PlingyBildtakt.groessterSchritt)
        guard dt > 0 else { return }
        effektZeit += dt
        effekte.fortschreiben(dt: dt)
        // Unter der Rundenbilanz steht das Bild des letzten Modus; nur die Effekte laufen aus.
        if zustand == .bilanz {
            spiel?.effekteFortschreiben(dt: dt)
            return
        }

        if var laufenderWechsel = wechsel {
            laufenderWechsel.rest -= dt
            if !laufenderWechsel.umgeschaltet {
                // Bis zur Mitte steht das alte Bild still, seine Effekte (Splitter, Pop-ups) laufen aus.
                spiel?.effekteFortschreiben(dt: dt)
            }
            wechsel = laufenderWechsel
            if !laufenderWechsel.umgeschaltet, laufenderWechsel.fortschritt >= 0.5 {
                wechsel?.umgeschaltet = true
                umschalten()
            }
            if laufenderWechsel.rest <= 0 {
                wechsel = nil
                zustand = .laeuft
            }
            return
        }

        // Hit-stop: the action holds for a few frames, the effects run on. A tap ends it at once, so no flap and no
        // shot is ever swallowed.
        if eingabe.tipp, modus.regeln.tippWirkt { effekte.pauseBeenden() }
        if effekte.trefferPause > 0 {
            effekte.pauseVerbrauchen(dt)
            spiel?.effekteFortschreiben(dt: dt)
            return
        }
        // Splinter directions only; derived from the run's clock, so the run stays deterministic without new state.
        var zufall = PlingyZufall(saat: saat ^ UInt64(effektZeit * 1000))

        modus.regeln.schritt(&self, dt: dt, eingabe: eingabe, zufall: &zufall)
    }


    /// Nur Labor und Tests: springt direkt in einen Modus, ohne die Runde davor zu spielen. Danach folgen die übrigen
    /// Modi in ihrer festen Reihenfolge, damit ein Laborwechsel wiederholbar ist.
    public mutating func laborSpringe(zu modus: PlingyModus) {
        reihenfolge = [modus] + PlingyModus.spielbar.filter { $0 != modus }
        index = 0
        wechsel = nil
        bilanz = nil
        zustand = .laeuft
        modusStarten()
    }

    /// Nur Labor und Tests: beendet den laufenden Modus wie ein gewonnener Abschluss und beginnt den Wechsel.
    public mutating func laborModusAbschliessen() {
        guard zustand == .laeuft, wechsel == nil else { return }
        modusAbschliessen(bestandGeschafft: true)
    }

    /// Nur Labor und Tests: ändert die laufende Bestandssimulation (etwa für ein Laborbild).
    public mutating func laborSpiel(_ aenderung: (inout PlingySpiel) -> Void) {
        guard var laufend = spiel else { return }
        aenderung(&laufend)
        spiel = laufend
    }

    /// Nur Labor und Tests: ändert die Effekte des Durchlaufs (eine Trefferpause, ein Banner für ein Laborbild).
    public mutating func laborEffekte(_ aenderung: (inout PlingyEffekte) -> Void) {
        aenderung(&effekte)
    }


    /// Nur Labor und Tests: setzt Leben und Herz-Splitter des Durchlaufs und des laufenden Modus für ein Bild.
    public mutating func laborSetzeLeben(_ wert: Int, splitter: Int = 0) {
        leben = min(Self.lebenGrenze, max(0, wert))
        herzSplitter = min(Self.splitterJeLeben - 1, max(0, splitter))
        spiel?.leben = leben
        reserveNachfuehren()
        if let alt = schwarm {
            schwarm?.maxLeben = max(alt.maxLeben, leben)
            schwarm?.leben = leben
        }
        if let alt = gewoelbe {
            gewoelbe?.maxLeben = max(alt.maxLeben, leben)
            gewoelbe?.leben = leben
        }
    }

    /// Nur Labor und Tests: setzt den Punktestand für ein Bild.
    public mutating func laborSetzePunkte(_ wert: Int) {
        punkte = max(0, wert)
    }

    // MARK: Abschluss eines Modus

    /// Alle Leben sind weg: Der Durchlauf endet mit seinem Punktestand, ohne Wechsel. Die Punkte des laufenden Modus
    /// zählen mit, sie sind erspielt.
    mutating func durchlaufBeenden() {
        let punkteVorher = punkte
        modus.regeln.punkteBeimEnde(&self)
        let moduspunkte = Int((Double(punkte - punkteVorher) * modusPunkteFaktor).rounded())
        punkte = min(PlingySpielstand.punkteGrenze, punkteVorher + moduspunkte)
        verlauf.append(Modusergebnis(runde: runde, modus: modus, gewonnen: false, punkte: moduspunkte,
                                     verloren: modusVerloren))
        leben = 0
        wechsel = nil
        zustand = .vorbei
        ereignisse.append(.spielende)
        effekte.einblenden("plingy.einblendung.niederlage", art: .niederlage, dauer: 2.4)
        if !ruhig { effekte.wackle(staerke: 1.6) }
    }

    mutating func modusAbschliessen(bestandGeschafft: Bool = false) {
        let punkteVorher = punkte
        let gewonnen = modus.regeln.abschliessen(&self, bestandGeschafft: bestandGeschafft)
        // Die Punkteskala gleicht die Modi an (B.3), der Kurvenfaktor macht spätere Runden wertvoller, die Sturmrunde
        // zählt × 1,5; der Verlauf hält die Punkte und die verlorenen Leben dieses Modus.
        let moduspunkte = Int((Double(punkte - punkteVorher) * modusPunkteFaktor).rounded())
        punkte = min(PlingySpielstand.punkteGrenze, punkteVorher + moduspunkte)
        verlauf.append(Modusergebnis(runde: runde, modus: modus, gewonnen: gewonnen, punkte: moduspunkte,
                                     verloren: modusVerloren))
        modusVerloren = 0
        // Nach dem letzten Modus der Runde kommt die Bilanz; erst sie führt in die nächste Runde.
        if index + 1 >= reihenfolge.count { bilanzOeffnen() } else { beginneWechsel() }
    }

    // MARK: Lebensregel (#25)

    /// Die Einblendungen des Rundenbonus; der Modusstart überschreibt sie nicht mit dem Modusziel.
    static let rundenEinblendungen: Set<String> = [
        "plingy.einblendung.perfekt", "plingy.einblendung.herzvoll",
        "plingy.einblendung.splitter", "plingy.einblendung.lebenvoll", "plingy.einblendung.sturm",
    ]

    /// Übernimmt die Leben des laufenden Modus. Ein Rückgang zählt als Verlust der Runde, auch wenn der Modus ihn
    /// später wieder heilt.
    mutating func uebernimmLeben(_ wert: Int) {
        reserveAbrechnen()
        let neu = min(Self.lebenGrenze, wert)
        if neu < leben {
            rundeOhneVerlust = false
            modusVerloren += leben - neu
        }
        leben = neu
    }

    /// Am Ende einer ganzen Runde: ohne Lebensverlust gibt es ein Leben („Perfekte Runde“), sonst einen
    /// Herz-Splitter, und volle Splitter ergeben ein Leben. Über der Grenze wird das Leben zu Punkten.
    mutating func rundeAbrechnen() {
        let perfekt = rundeOhneVerlust
        rundeOhneVerlust = true
        if !perfekt {
            herzSplitter += 1
            guard herzSplitter >= Self.splitterJeLeben else {
                ereignisse.append(.herzSplitter)
                effekte.einblenden("plingy.einblendung.splitter", .wert("\(herzSplitter)"),
                                   .wert("\(Self.splitterJeLeben)"), art: .info, dauer: Self.rundenBannerDauer)
                return
            }
            herzSplitter = 0
        }
        if leben < Self.lebenGrenze {
            leben += 1
            ereignisse.append(.bonusLeben)
            effekte.einblenden(perfekt ? "plingy.einblendung.perfekt" : "plingy.einblendung.herzvoll",
                               art: .belohnung, dauer: Self.rundenBannerDauer)
        } else {
            let bonus = Int((Double(Self.ueberschussPunkte) * kurve.punkteFaktor).rounded())
            punkte = min(PlingySpielstand.punkteGrenze, punkte + bonus)
            ereignisse.append(.bonusPunkte)
            effekte.einblenden("plingy.einblendung.lebenvoll", .wert("\(bonus)"), art: .belohnung,
                               dauer: Self.rundenBannerDauer)
        }
    }

    /// Über den Wechsel hinaus noch kurz im neuen Modus zu lesen.
    static let rundenBannerDauer = PlingyDurchlauf.wechselDauer + 1.4

    /// Beginnt den Wechsel zum nächsten Modus. Der alte Modus bleibt bis zur Mitte stehen (die Ansicht zeichnet ihn
    /// und blendet ihn danach aus); die nächste Runde beginnt erst mit dem Umschalten.
    mutating func beginneWechsel() {
        var zielIndex = index + 1
        var zielRunde = runde
        var zielReihe = reihenfolge
        if zielIndex >= reihenfolge.count {
            zielRunde += 1
            zielReihe = PlingyReihenfolge.runde(zielRunde, saat: saat)
            zielIndex = 0
            rundeAbrechnen()
            // Die Sturmrunde sagt sich an (Konzept D.2 Nr. 3); den Bonus der Runde hat die Bilanz schon gezeigt.
            if Self.istSturmrunde(zielRunde) {
                effekte.einblenden("plingy.einblendung.sturm", art: .warnung, dauer: Self.rundenBannerDauer)
            }
        }
        wechsel = Wechsel(von: modus, ziel: zielReihe[zielIndex], zielRunde: zielRunde, zielIndex: zielIndex,
                          rest: Self.wechselDauer, umgeschaltet: false)
        zustand = .wechsel
        neuwurfBenutzt = false
        effekte.regen(starten: Self.wechselDauer)
        if !ruhig { effekte.wackle(staerke: 0.5) }
        ereignisse.append(.modusWechsel)
    }

    /// Die Mitte des Wechsels: Runde und Platz rücken weiter, der Zielmodus wird aufgebaut.
    /// The target mode of a running cut, already built: the same deterministic state the run reaches at the cut's
    /// midpoint (during a cut no mode steps). The view draws it from the first frame of the camera move, so the new
    /// board is there before the switch and nothing pops in. Nil outside a cut and after its midpoint.
    public func wechselVorschau() -> PlingyDurchlauf? {
        guard let wechsel, !wechsel.umgeschaltet else { return nil }
        var vorschau = self
        vorschau.umschalten()
        vorschau.wechsel = nil
        vorschau.zustand = .laeuft
        vorschau.ereignisse = []
        return vorschau
    }

    private mutating func umschalten() {
        guard let laufenderWechsel = wechsel else { return }
        if laufenderWechsel.zielRunde != runde {
            rundenFertig += 1
            runde = laufenderWechsel.zielRunde
            reihenfolge = PlingyReihenfolge.runde(runde, saat: saat)
        }
        index = laufenderWechsel.zielIndex
        modusStarten()
    }

    /// Kennzeichnet den Durchlauf; ein Stand eines anderen Geräts ersetzt ihn nicht versehentlich.
    public internal(set) var kennung = UUID()
}

// MARK: - Die Regeln eines Modus im Durchlauf

/// Was der Durchlauf von einem Modus wissen muss. Jeder Modus antwortet in seiner eigenen Datei; die drei Bestandsmodi
/// teilen Start, Schritt und Ende (`PlingySpiel.swift`). Neuer Inhalt ändert so nur die Datei seines Modus.
protocol PlingyDurchlaufRegeln {
    /// Baut die Simulation des Modus mit den Werten des Durchlaufs auf.
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64)
    /// Ein Schritt des laufenden Modus (Eingabe frei, kein Wechsel, keine Trefferpause).
    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe, zufall: inout PlingyZufall)
    /// Wie weit das Ziel erreicht ist, vor der Begrenzung auf 0 … 1.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double
    /// Die Werte im Text der Zieleinblendung.
    static var zielArgumente: [PlingyEffekte.Einblendung.Teil] { get }
    /// Rechnet den abgeschlossenen Modus ab (Punkte, Sterne, Werte des Durchlaufs) und sagt, ob er gewonnen ist.
    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool
    /// Die erspielten Punkte des laufenden Modus, wenn der Durchlauf endet.
    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf)
    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double?
    /// Die Leben, die der Modus gerade zählt (für den Spielstand).
    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int
    /// Die Zähler des Modus im HUD.
    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String
    /// Laufende Wirkzeiten und Gabenleiste des Modus im HUD (U5); leer, solange der Modus nichts davon hat.
    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt
    /// Ob ein Tipp im Modus wirkt (Flügelschlag, Extraschuss). Nur dann beendet er die Trefferpause, damit kein
    /// Flügelschlag und kein Schuss verschluckt wird; die Eingabe bekommt der Modus immer ganz.
    static var tippWirkt: Bool { get }
}

extension PlingyDurchlaufRegeln {
    static var zielArgumente: [PlingyEffekte.Einblendung.Teil] { [] }
    static var tippWirkt: Bool { false }
}

extension PlingyModus {
    /// Die einzige Stelle, die einem Modus seine Regeln zuordnet.
    var regeln: any PlingyDurchlaufRegeln.Type {
        switch self {
        case .flug: PlingyFlugRegeln.self
        case .abwehr: PlingyAbwehrRegeln.self
        case .durchbruch: PlingyDurchbruchRegeln.self
        case .schwarm: PlingySchwarmRegeln.self
        case .duell: PlingyDuellRegeln.self
        case .gewoelbe: PlingyGewoelbeRegeln.self
        case .turmwacht: PlingyTurmwachtRegeln.self
        case .kartenzug: PlingyKartenzugRegeln.self
        }
    }
}

/// Ein abgeschlossener Modus im Durchlauf: was er war, ob er gewonnen wurde, wie viele Punkte er brachte und wie
/// viele Leben er kostete.
public nonisolated struct Modusergebnis: Sendable, Equatable, Codable {
    public var runde: Int
    public var modus: PlingyModus
    public var gewonnen: Bool
    public var punkte: Int
    public var verloren: Int

    public init(runde: Int, modus: PlingyModus, gewonnen: Bool, punkte: Int, verloren: Int = 0) {
        self.runde = runde
        self.modus = modus
        self.gewonnen = gewonnen
        self.punkte = punkte
        self.verloren = verloren
    }
}