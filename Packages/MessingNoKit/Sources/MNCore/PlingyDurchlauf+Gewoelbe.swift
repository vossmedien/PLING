import Foundation

extension PlingyDurchlauf {
    /// Nur Labor und Tests: ändert das laufende Gewölbe (etwa ein Leben für den Niederlagentest).
    public mutating func laborGewoelbe(_ aenderung: (inout PlingyGewoelbe) -> Void) {
        guard var laufend = gewoelbe else { return }
        aenderung(&laufend)
        gewoelbe = laufend
    }

    /// Nur Labor und Tests: nimmt eine Stärkung im laufenden Gewölbe auf.
    public mutating func laborGewoelbeStaerkung(_ staerkung: PlingyGewoelbe.Staerkung) {
        guard var laufend = gewoelbe else { return }
        laufend.aufnehmen(.staerkung(staerkung))
        gewoelbe = laufend
    }

    /// Nur Labor: stellt einen Laborzustand her und nimmt die Zieleinblendung vom Bild, damit es den Raum darunter
    /// zeigt.
    public mutating func laborGewoelbeBild(_ aenderung: (inout PlingyGewoelbe) -> Void) {
        laborGewoelbe(aenderung)
        effekte.einblendung = nil
    }

    /// Nur Oberfläche: „NEHMEN“ oder „BEHALTEN“ für eine gefundene Waffe (Konzept D.1). Ohne offene Wahl bleibt
    /// der Aufruf folgenlos.
    public mutating func gewoelbeWaffenwahl(nehmen: Bool) {
        guard var laufend = gewoelbe, laufend.waffenwahl != nil else { return }
        laufend.waehleWaffe(nehmen: nehmen)
        gewoelbe = laufend
    }

    // MARK: Gewölbe im Durchlauf

    mutating func gewoelbeAufbauen() {
        var neu = PlingyGewoelbe(saat: saat, stufe: kurve.modusStufe)
        neu.starten()
        neu.uebernimm(PlingyGewoelbe.Durchlaufwerte(waffen: waffen, waffe: aktuelleWaffe,
                                                    staerkungen: staerkungen, punkte: 0, raum: 0,
                                                    stufe: kurve.modusStufe))
        neu.setzeStartLebenBonus(sterne.startLeben)
        neu.durchlaufLebenUebernehmen(leben)
        gewoelbe = neu
    }

    mutating func gewoelbeSchritt(dt: Double, eingabe: PlingyEingabe, zufall: inout PlingyZufall) {
        guard var laufend = gewoelbe else { return }
        // Das Spielfeld ist 100 × 180, der Gewölberaum 120 × 120 sitzt quadratisch darin: die Eingabe wird über
        // dieselbe Abbildung umgerechnet, mit der die Ansicht den Raum zeichnet.
        let raumX = eingabe.zielX.map(PlingyGewoelbe.Feld.raumX)
        let raumY = eingabe.zielY.map(PlingyGewoelbe.Feld.raumY)
        let vorher = laufend
        laufend.schritt(dt: min(dt, 0.05), eingabe: GewoelbeEingabe(zielX: raumX, zielY: raumY))
        ereignisse += PlingyEffektSchicht.gewoelbe(vorher: vorher, nachher: laufend, effekte: &effekte,
                                                   zufall: &zufall, ruhig: ruhig)
        gewoelbe = laufend
        uebernimmLeben(laufend.leben)
        if laufend.zustand == .vorbei {
            if laufend.ergebnis == .gewonnen { modusAbschliessen() } else { durchlaufBeenden() }
        }
    }
}

/// Das Gewölbe als Modus im Durchlauf.
enum PlingyGewoelbeRegeln: PlingyDurchlaufRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) { lauf.gewoelbeAufbauen() }

    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.gewoelbeSchritt(dt: dt, eingabe: eingabe, zufall: &zufall)
    }

    /// Jeder Raum trägt seinen Teil, im Bossraum zählt der Boss.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let g = lauf.gewoelbe, !g.raeume.isEmpty else { return 0 }
        if let boss = g.aktuellerRaum?.boss {
            let vor = Double(g.raeume.count - 1) / Double(g.raeume.count)
            return vor + (1 - vor) * (1 - Double(boss.leben) / Double(max(1, boss.maxLeben)))
        }
        return Double(g.raum) / Double(g.raeume.count)
    }

    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.gewoelbe else { return false }
        lauf.punkte += fertig.punkte
        let werte = fertig.durchlaufwerte
        lauf.waffen = werte.waffen
        lauf.aktuelleWaffe = werte.waffe
        lauf.staerkungen = werte.staerkungen
        let gewonnen = fertig.ergebnis == .gewonnen
        if gewonnen { lauf.sterne.verdienen(1) }
        return gewonnen
    }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) { lauf.punkte += lauf.gewoelbe?.punkte ?? 0 }

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { lauf.gewoelbe?.zeit }

    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.gewoelbe?.leben ?? 0 }

    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt { lauf.gewoelbe?.hudInhalt ?? .leer }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        if let gewoelbe = lauf.gewoelbe {
            let typ = gewoelbe.aktuellerRaum?.typ ?? .kampf
            return String(format: PlingyGewoelbeText.wert("plingy.gewoelbe.raum.typ"),
                          "\(gewoelbe.raum + 1)", "\(gewoelbe.raeume.count)",
                          PlingyGewoelbeText.raumtypName(typ))
        }
        return PlingyRundeText.fortschrittOhneModus(lauf)
    }
}
