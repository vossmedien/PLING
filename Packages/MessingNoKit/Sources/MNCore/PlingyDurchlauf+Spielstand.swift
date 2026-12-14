import Foundation

extension PlingyDurchlauf {
    // MARK: Pause und Spielstand

    /// Pausiert den Durchlauf und gibt den Stand zum Speichern und Synchronisieren zurück.
    public mutating func pausieren(geraet: PlingySpielstand.Geraet = .mac) -> PlingySpielstand {
        zustand = .pausiert
        return spielstand(geraet: geraet)
    }

    public func spielstand(geraet: PlingySpielstand.Geraet, jetzt: Date = Date()) -> PlingySpielstand {
        // In der ersten Hälfte des Wechsels ist der alte Modus schon abgerechnet: der Stand nennt den Zielmodus ohne
        // Simulation, das Fortsetzen baut ihn frisch auf (kein doppeltes Abrechnen des alten Modus).
        // Unter der offenen Rundenbilanz ist die ganze Runde abgerechnet. Der Stand nennt deshalb wie im Wechsel den
        // ersten Modus der nächsten Runde ohne Simulation und merkt sich die Bilanz. Diese Fassung öffnet sie beim
        // Fortsetzen wieder; eine Fassung vor X1 beginnt die nächste Runde, statt den letzten Modus doppelt zu werten.
        var zielRunde = runde
        var zielModus = modus
        var abgerechnet = false
        if let wechsel, !wechsel.umgeschaltet {
            (zielRunde, zielModus, abgerechnet) = (wechsel.zielRunde, wechsel.ziel, true)
        } else if bilanz != nil {
            zielRunde = runde + 1
            zielModus = PlingyReihenfolge.runde(zielRunde, saat: saat).first ?? modus
            abgerechnet = true
        }
        var stand = PlingySpielstand(kennung: kennung, saat: saat, runde: zielRunde, modus: zielModus,
                         punkte: punkte, leben: abgerechnet ? 0 : modus.regeln.lebenImModus(self),
                         durchlaufLeben: leben,
                         verdienteSterne: sterne.verdient, sterneStufen: sterne.stufen,
                         perks: perks, deck: deck, waffen: waffen,
                         spiel: abgerechnet ? nil : spiel, schwarm: abgerechnet ? nil : schwarm,
                         duell: abgerechnet ? nil : duell, gewoelbe: abgerechnet ? nil : gewoelbe,
                         geraet: geraet, stand: Int64(jetzt.timeIntervalSince1970 * 1000),
                         zustand: zustand == .pausiert ? .pausiert : .laeuft,
                         waffe: aktuelleWaffe, staerkungen: staerkungen,
                         herzSplitter: herzSplitter, rundeOhneVerlust: rundeOhneVerlust)
        stand.turmwacht = abgerechnet ? nil : turmwacht
        stand.kartenzug = abgerechnet ? nil : kartenzug
        stand.kartenzugDeck = kartenzugDeck.isEmpty ? nil : kartenzugDeck.map(\.rawValue)
        rundeEintragen(&stand, runde: bilanz != nil ? runde : zielRunde)
        if bilanz != nil { stand.bilanzOffen = true }
        return stand
    }

    /// Die Felder der Runde aus X1 (Konzept D.2): Rundengaben, die gespielten Modi der Runde für die Bilanz, die
    /// Verluste des laufenden Modus und die verbrauchte Reserve.
    private func rundeEintragen(_ stand: inout PlingySpielstand, runde standRunde: Int) {
        stand.rundengaben = rundengaben.map(\.rawValue)
        stand.rundenverlauf = verlauf.filter { $0.runde == standRunde }
        stand.modusVerloren = modusVerloren
        stand.reserveBenutzt = reserveBenutzt
    }

    /// Nimmt einen Stand auf. Die Kennung bleibt, damit dasselbe Gerät seinen eigenen Stand erkennt. `sterne` ist das
    /// Sternekonto dieses Geräts: ein Kauf in der Pause steht dort und noch nicht im Stand (Review P3), er kommt
    /// deshalb vor dem Modusstart in den Lauf und damit auch in jeden folgenden Stand.
    @discardableResult
    public mutating func fortsetzen(_ stand: PlingySpielstand, sterne geraet: PlingySterne? = nil) -> Bool {
        guard stand.istPlausibel else { return false }
        // Ein Stand mit offener Rundenbilanz nennt die nächste Runde und trägt die Zeilen der gespielten.
        let offeneBilanz = stand.bilanzOffen == true && stand.runde > 1
            && stand.rundenverlauf?.contains { $0.runde == stand.runde - 1 } == true
            && stand.spiel == nil && stand.schwarm == nil && stand.duell == nil && stand.gewoelbe == nil
            && stand.turmwacht == nil && stand.kartenzug == nil
        kennung = stand.kennung
        saat = stand.saat
        runde = offeneBilanz ? stand.runde - 1 : stand.runde
        reihenfolge = PlingyReihenfolge.runde(runde, saat: saat)
        index = offeneBilanz ? reihenfolge.count - 1 : max(0, reihenfolge.firstIndex(of: stand.modus) ?? 0)
        // Eine andere Fassung kann dieselbe Runde anders gereiht haben (drei statt fünf Modi): Die schon gespielten
        // Modi stehen vorn, dann der laufende, dann der Rest. So wird keiner doppelt gespielt oder übersprungen.
        if !offeneBilanz {
            let gespielt = (stand.rundenverlauf ?? []).filter { $0.runde == runde && $0.modus != stand.modus }
                .map(\.modus).filter(reihenfolge.contains)
            if !gespielt.isEmpty, Array(reihenfolge.prefix(index)) != gespielt,
               Set(gespielt).count == gespielt.count, gespielt.count < reihenfolge.count {
                let laufend = reihenfolge.filter { $0 == stand.modus }
                reihenfolge = gespielt + laufend + reihenfolge.filter { !gespielt.contains($0) && $0 != stand.modus }
                index = gespielt.count
            }
        }
        punkte = stand.punkte
        perks = stand.perks
        deck = stand.deck
        waffen = stand.waffen
        aktuelleWaffe = stand.waffe
        staerkungen = stand.staerkungen
        sterne.uebernehmen(PlingySterne(verdient: stand.verdienteSterne,
                                        ausgegeben: PlingySterne.summe(stand.sterneStufen),
                                        stufen: stand.sterneStufen))
        if let geraet { sterne.uebernehmen(geraet) }
        // Ein Stand von vor der Rundenregel trägt keine Durchlaufleben: dann gelten die Startleben. Ältere Stände
        // mit mehr Leben deckelt die Grenze (#25).
        leben = min(Self.lebenGrenze, stand.durchlaufLeben.map { max(1, $0) } ?? Self.startLeben(sterne))
        herzSplitter = stand.herzSplitter ?? 0
        // Ohne Angabe (älterer Stand) zählt die Runde nicht als perfekt: ein Bonus muss erspielt sein.
        rundeOhneVerlust = stand.rundeOhneVerlust ?? false
        // Die Felder der Runde (X1); ein Stand ohne sie setzt ohne Rundengaben fort (auch der einer Fassung vor X1,
        // die den Lauf weitergespielt hat). Unbekannte Gaben einer neueren Fassung fallen weg, doppelte ebenso.
        rundengaben = []
        for gabe in (stand.rundengaben ?? []).compactMap(PlingyRundengabe.init(rawValue:))
        where !rundengaben.contains(gabe) && rundengaben.count < PlingyRundengabe.hoechstens {
            rundengaben.append(gabe)
        }
        if let gespielt = stand.rundenverlauf {
            verlauf = verlauf.filter { $0.runde < runde } + gespielt.filter { $0.runde == runde }
        }
        modusVerloren = stand.modusVerloren ?? 0
        reserveBenutzt = stand.reserveBenutzt ?? false
        startSchildOffen = false
        bilanz = nil
        spiel = stand.spiel
        schwarm = stand.schwarm
        duell = stand.duell
        gewoelbe = stand.gewoelbe
        turmwacht = stand.turmwacht
        kartenzug = stand.kartenzug
        kartenzugDeck = Self.gelesenesKartenzugDeck(aus: stand)
        // Ein Stand mitten in einem Modus, der nicht mehr im Spielfluss ist (seit 26.11.2026 Durchbruch, Duell,
        // Gewölbe), setzt mit dem ersten Modus der Runde frisch fort; Punkte, Leben und Werte bleiben. Sonst trüge
        // der Lauf die Simulation eines Modus, den `modus` nicht mehr nennt.
        if !offeneBilanz, !reihenfolge.contains(stand.modus) {
            spiel = nil
            schwarm = nil
            duell = nil
            gewoelbe = nil
            turmwacht = nil
            kartenzug = nil
        }
        // Ein Modus aus einer älteren Fassung kann mehr Leben tragen als der Durchlauf heute (#25).
        if let alt = spiel?.leben { spiel?.leben = min(alt, Self.lebenGrenze) }
        if let alt = schwarm {
            schwarm?.maxLeben = min(alt.maxLeben, Self.lebenGrenze)
            schwarm?.leben = min(alt.leben, Self.lebenGrenze)
        }
        if let alt = gewoelbe {
            gewoelbe?.maxLeben = min(alt.maxLeben, Self.lebenGrenze)
            gewoelbe?.leben = min(alt.leben, Self.lebenGrenze)
        }
        wechsel = nil
        effekte = PlingyEffekte()
        zustand = .laeuft
        spiel?.setzeRuhig(ruhig)
        // Ein Stand aus dem Moduswechsel bringt keine Simulation mit; dann beginnt der aktuelle Modus frisch,
        // statt dass der Durchlauf ohne Spielzustand festhängt. Ein Stand mit offener Rundenbilanz öffnet sie wieder.
        if spiel == nil, schwarm == nil, duell == nil, gewoelbe == nil, turmwacht == nil, kartenzug == nil {
            if offeneBilanz { bilanzOeffnen() } else { modusStarten() }
        }
        return true
    }

    /// Das Kartenzug-Deck eines Stands; unbekannte Karten einer neueren Fassung fallen weg, die Grenze gilt.
    static func gelesenesKartenzugDeck(aus stand: PlingySpielstand) -> [PlingyKartenzug.Karte] {
        Array((stand.kartenzugDeck ?? []).compactMap(PlingyKartenzug.Karte.init(rawValue:))
            .prefix(PlingyKartenzug.deckGrenze))
    }

    /// Was ein Lauf bis zu seinem Ende eingebracht hat: Punkte für den Bestwert, Sterne für das Gerätekonto.
    public nonisolated struct Abrechnung: Sendable, Equatable {
        public var punkte: Int
        public var sterne: PlingySterne

        public init(punkte: Int, sterne: PlingySterne) {
            self.punkte = punkte
            self.sterne = sterne
        }
    }

    /// „Anderswo fortgesetzt“: ein neuerer fremder Stand beendet den lokalen Durchlauf, statt ihn doppelt zu spielen.
    /// Zurück kommt die Abrechnung des lokalen Laufs vor der Übernahme, damit Bestwert und verdiente Sterne nicht mit
    /// ihm verloren gehen (Review P2).
    @discardableResult
    public mutating func alsAnderswoFortgesetztUebernehmen(_ stand: PlingySpielstand) -> Abrechnung {
        let abrechnung = Abrechnung(punkte: punkte, sterne: sterne)
        kennung = stand.kennung
        saat = stand.saat
        runde = stand.runde
        reihenfolge = PlingyReihenfolge.runde(runde, saat: saat)
        index = max(0, reihenfolge.firstIndex(of: stand.modus) ?? 0)
        punkte = stand.punkte
        perks = stand.perks
        deck = stand.deck
        kartenzugDeck = Self.gelesenesKartenzugDeck(aus: stand)
        waffen = stand.waffen
        aktuelleWaffe = stand.waffe
        staerkungen = stand.staerkungen
        sterne.uebernehmen(PlingySterne(verdient: stand.verdienteSterne,
                                        ausgegeben: PlingySterne.summe(stand.sterneStufen),
                                        stufen: stand.sterneStufen))
        spiel = nil
        schwarm = nil
        duell = nil
        gewoelbe = nil
        turmwacht = nil
        kartenzug = nil
        bilanz = nil
        zustand = .pausiert
        wechsel = nil
        return abrechnung
    }
}
