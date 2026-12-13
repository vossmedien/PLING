import Foundation

/// Turmwacht im Durchlauf.
///
/// Lebensregel (Board: „Jeder durchgelassene Pixel kostet ein Drittel Leben“): Ein Leben des Durchlaufs ist drei
/// Herz-Splitter wert (`splitterJeLeben`). Ein durchgelassener Pixel kostet deshalb einen Herz-Splitter; ist keiner
/// da, bricht ein Leben in Splitter auf (ein Leben weniger, zwei Splitter dazu). Der Rauschkönig kostet ein ganzes
/// Leben. Jeder Durchlass macht die Runde unperfekt; ist das letzte Leben weg, endet der Durchlauf. Die Welle läuft
/// immer zu Ende, danach folgt der nächste Modus; gewonnen ist sie, wenn der König fällt.
extension PlingyDurchlauf {
    /// Wählt die Turmart für den nächsten Platz.
    public mutating func turmwachtArt(_ art: PlingyTurmwacht.Turmart) {
        guard zustand == .laeuft, wechsel == nil else { return }
        turmwacht?.waehleArt(art)
    }

    /// Setzt einen Turm der gewählten Art auf einen freien Platz.
    @discardableResult
    public mutating func turmwachtSetzen(_ platz: Int) -> Bool {
        guard zustand == .laeuft, wechsel == nil, var laufend = turmwacht, laufend.setze(platz: platz)
        else { return false }
        turmwacht = laufend
        let ort = laufend.plaetze[platz]
        effekte.trefferBlitz(x: ort.x, y: ort.y, breite: 8, hoehe: 8, magenta: false)
        ereignisse.append(.schlaeger)
        return true
    }

    /// „LOS“: die Welle beginnt vor dem Ende des Aufbaus.
    public mutating func turmwachtLos() {
        guard zustand == .laeuft, wechsel == nil, turmwacht?.phase == .aufbau else { return }
        turmwacht?.los()
    }

    /// Nur Labor und Tests: ändert die laufende Turmwacht.
    public mutating func laborTurmwacht(_ aenderung: (inout PlingyTurmwacht) -> Void) {
        guard var laufend = turmwacht else { return }
        aenderung(&laufend)
        turmwacht = laufend
    }

    mutating func turmwachtAufbauen() {
        turmwacht = PlingyTurmwacht(saat: saat, stufe: kurve.modusStufe, runde: runde)
    }

    mutating func turmwachtSchritt(dt: Double, zufall: inout PlingyZufall) {
        guard var laufend = turmwacht else { return }
        let vorher = laufend
        laufend.schritt(dt: min(dt, 0.05))
        turmwacht = laufend
        turmwachtEffekte(vorher: vorher, nachher: laufend, zufall: &zufall)
        // Ein Pixel, der am Schild abprallt, zählt nicht als durchgelassen.
        for _ in 0 ..< max(0, laufend.durchgelassen - vorher.durchgelassen) {
            turmwachtLeck()
            if leben == 0 { return durchlaufBeenden() }
        }
        if laufend.koenigDurch, !vorher.koenigDurch {
            rundeOhneVerlust = false
            if reserveBereit {
                reserveVerbrauchen()
            } else {
                leben = max(0, leben - 1)
                modusVerloren += 1
                effekte.einblenden("plingy.turmwacht.koenig", art: .niederlage, dauer: 1.6)
            }
            if !ruhig { effekte.wackle(staerke: 1.4) }
            if leben == 0 { return durchlaufBeenden() }
        }
        if laufend.istVorbei { modusAbschliessen() }
    }

    /// Ein durchgelassener Pixel: ein Herz-Splitter, sonst bricht ein Leben in Splitter auf.
    private mutating func turmwachtLeck() {
        rundeOhneVerlust = false
        if herzSplitter > 0 {
            herzSplitter -= 1
            ereignisse.append(.schildGebrochen)
        } else {
            leben = max(0, leben - 1)
            modusVerloren += 1
            if leben > 0 { herzSplitter = Self.splitterJeLeben - 1 }
        }
        if let ziel = turmwacht?.postfach {
            effekte.trefferBlitz(x: ziel.x, y: ziel.y, breite: 14, hoehe: 10, magenta: true)
            effekte.popup(x: ziel.x, y: ziel.y - 10, wert: 0, text: "−⅓")
        }
        if !ruhig { effekte.wackle(staerke: 0.6) }
    }

    private mutating func turmwachtEffekte(vorher: PlingyTurmwacht, nachher: PlingyTurmwacht,
                                           zufall: inout PlingyZufall) {
        if vorher.phase == .aufbau, nachher.phase == .welle {
            effekte.einblenden("plingy.turmwacht.welle", .wert("\(PlingyTurmwacht.pixelAnzahl)"), art: .info,
                               dauer: 1.4)
        }
        if nachher.schwenkAngekuendigt, !vorher.schwenkAngekuendigt {
            effekte.einblenden("plingy.turmwacht.schwenk.naht", art: .warnung, dauer: 2.6)
            ereignisse.append(.horde)
        }
        if nachher.geschwenkt, !vorher.geschwenkt {
            effekte.einblenden("plingy.turmwacht.schwenk.jetzt", art: .info, dauer: 1.4)
            if !ruhig { effekte.wackle(staerke: 0.8) }
            ereignisse.append(.sonderGegner)
        }
        if nachher.koenigGespawnt, !vorher.koenigGespawnt {
            effekte.einblenden("plingy.einblendung.naht", .schluessel("plingy.einblendung.rauschkoenig"),
                               art: .warnung, dauer: 1.8)
        }
        // Treffer: ein kurzer Blitz am König, Splitter und Punkte an jedem erledigten Pixel.
        if let koenig = nachher.pixel.first(where: \.koenig), let alt = vorher.pixel.first(where: { $0.id == koenig.id }),
           koenig.leben < alt.leben {
            effekte.trefferBlitz(x: koenig.x, y: koenig.y, breite: 9, hoehe: 7, magenta: true)
            ereignisse.append(.bossTreffer)
        }
        var getroffen = false
        for abgang in nachher.abgaenge where !abgang.durch {
            if abgang.koenig {
                PlingyEffektSchicht.bossBesiegt(x: abgang.x, y: abgang.y, name: "plingy.einblendung.rauschkoenig",
                                                effekte: &effekte, zufall: &zufall, ruhig: ruhig,
                                                ereignisse: &ereignisse)
            } else {
                effekte.splitter(x: abgang.x, y: abgang.y, anzahl: abgang.punkte > PlingyTurmwacht.punktePixel ? 8 : 4,
                                 zufall: &zufall, gross: false)
                effekte.popup(x: abgang.x, y: abgang.y - 4, wert: abgang.punkte)
                getroffen = true
            }
        }
        if getroffen { ereignisse.append(.ziegel) }
    }
}

/// Die Turmwacht als Modus im Durchlauf.
enum PlingyTurmwachtRegeln: PlingyDurchlaufRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) { lauf.turmwachtAufbauen() }

    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.turmwachtSchritt(dt: dt, zufall: &zufall)
    }

    /// Der Aufbau zählt nichts; danach jeder erledigte oder durchgelassene Gegner der Welle.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let t = lauf.turmwacht, t.phase != .aufbau else { return 0 }
        return Double(t.abgehandelt) / Double(PlingyTurmwacht.gegnerGesamt)
    }

    static var zielArgumente: [PlingyEffekte.Einblendung.Teil] { [.wert("\(PlingyTurmwacht.turmGrenze)")] }

    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.turmwacht else { return false }
        lauf.punkte += fertig.punkte
        // Das Labor schließt mitten im Modus ab; dann zählt es als gewonnen wie bei den anderen Modi.
        let gewonnen = fertig.gewonnen || (bestandGeschafft && !fertig.istVorbei)
        if gewonnen { lauf.sterne.verdienen(1) }
        return gewonnen
    }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) { lauf.punkte += lauf.turmwacht?.punkte ?? 0 }

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { lauf.turmwacht?.uhr }

    /// Die Turmwacht hat keine eigenen Leben: Durchlässe kosten sofort Leben und Splitter des Durchlaufs.
    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.leben }

    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt { .leer }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        guard let t = lauf.turmwacht else { return PlingyRundeText.fortschrittOhneModus(lauf) }
        if t.phase == .aufbau {
            return PlingyTurmwachtText.format("plingy.turmwacht.aufbau", "\(Int(t.aufbauRest.rounded(.up)))",
                                              "\(t.tuerme.count)", "\(PlingyTurmwacht.turmGrenze)")
        }
        return PlingyTurmwachtText.format("plingy.turmwacht.fortschritt", "\(t.abgehandelt)",
                                          "\(PlingyTurmwacht.gegnerGesamt)")
    }
}
