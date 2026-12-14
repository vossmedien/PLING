import Foundation

extension PlingyDurchlauf {
    // MARK: Schwarm-Perks

    @discardableResult
    public mutating func schwarmPerkWaehlen(_ index: Int) -> Bool {
        guard zustand == .laeuft, var laufend = schwarm, laufend.zustand == .aufstieg else { return false }
        if laufend.bietetBonus { return schwarmBonusWaehlen(index) }
        guard laufend.wahl.indices.contains(index) else { return false }
        laufend.waehlePerk(index)
        schwarm = laufend
        neuwurfBenutzt = false
        return true
    }

    /// Alle Gaben voll (Konzept D.3): 0 = „+1 Splitter“ für das Herz des Durchlaufs, 1 = „+50 Punkte“.
    @discardableResult
    public mutating func schwarmBonusWaehlen(_ index: Int) -> Bool {
        guard zustand == .laeuft, var laufend = schwarm, laufend.bietetBonus, (0 ... 1).contains(index)
        else { return false }
        let splitterVorher = laufend.splitterGewonnen ?? 0
        laufend.waehleBonus(index)
        if (laufend.splitterGewonnen ?? 0) > splitterVorher { splitterGutschreiben(&laufend) }
        else {
            effekte.popup(x: laufend.spieler.x, y: laufend.spieler.y - 8, wert: PlingySchwarm.bonusPunkte,
                          text: "+\(PlingySchwarm.bonusPunkte)")
            ereignisse.append(.bonusPunkte)
        }
        schwarm = laufend
        neuwurfBenutzt = false
        return true
    }

    /// Ein Splitter wie beim Rundenbonus (#25): Drei ergeben ein Leben, über der Grenze werden sie zu Punkten.
    private mutating func splitterGutschreiben(_ laufend: inout PlingySchwarm) {
        herzSplitter += 1
        // Die Reserve (Konzept D.2) hängt an den Splittern: sie folgt dem neuen Stand.
        defer { laufend.rundenwerte?.reserve = reserveBereit }
        guard herzSplitter >= Self.splitterJeLeben else {
            ereignisse.append(.herzSplitter)
            effekte.einblenden("plingy.einblendung.splitter", .wert("\(herzSplitter)"),
                               .wert("\(Self.splitterJeLeben)"), art: .info, dauer: 1.6)
            return
        }
        herzSplitter = 0
        if leben < Self.lebenGrenze {
            leben += 1
            laufend.maxLeben = min(Self.lebenGrenze, max(laufend.maxLeben, leben))
            laufend.leben = min(laufend.maxLeben, leben)
            ereignisse.append(.bonusLeben)
            effekte.einblenden("plingy.einblendung.herzvoll", art: .belohnung, dauer: 1.6)
        } else {
            let bonus = Int((Double(Self.ueberschussPunkte) * kurve.punkteFaktor).rounded())
            punkte = min(PlingySpielstand.punkteGrenze, punkte + bonus)
            ereignisse.append(.bonusPunkte)
            effekte.einblenden("plingy.einblendung.lebenvoll", .wert("\(bonus)"), art: .belohnung, dauer: 1.6)
        }
    }

    /// Nur Labor und Tests: ändert den laufenden Schwarm (etwa kurz vor den Boss für ein Laborbild).
    public mutating func laborSchwarm(_ aenderung: (inout PlingySchwarm) -> Void) {
        guard var laufend = schwarm else { return }
        aenderung(&laufend)
        schwarm = laufend
    }

    /// Nur Labor: zeigt die Ankündigung des gerade angekündigten Ereignisses, wie sie im Spiel beim Übergang erscheint
    /// (das Labor springt in der Zeit und sieht den Übergang nicht).
    public mutating func laborEreignisAnkuendigen() {
        guard let an = schwarm?.angekuendigtesEreignis else { return }
        effekte.einblenden(an.slot.art.textSchluessel, art: .warnung, dauer: PlingySchwarm.ereignisAnkuendigung)
    }

    /// Nur Labor und Tests: springt in einen Schwarm und gibt ihm diese Gaben, als wären sie in diesem Durchgang
    /// gewählt (Schwarm 2.0: Gaben reisen nicht mehr zwischen Runden).
    public mutating func laborSchwarmMitGaben(_ gaben: [PlingySchwarm.PerkStufe]) {
        laborSpringe(zu: .schwarm)
        laborSchwarm { $0.perks = gaben }
    }

    /// Ein Aufstieg ohne offene Wahl (etwa nach einem geladenen Stand) blockiert den Durchlauf nicht. Steht die
    /// Bonuswahl offen, nimmt er wie der Bot den Splitter.
    public mutating func schwarmAufstiegUeberspringen() {
        guard var laufend = schwarm, laufend.zustand == .aufstieg, laufend.wahl.isEmpty else { return }
        if laufend.bietetBonus {
            schwarmBonusWaehlen(0)
            return
        }
        laufend.zustand = .laeuft
        schwarm = laufend
    }

    /// Ein Neuwurf der Perk-Wahl, wenn der Sternvorteil gekauft ist — einmal je Aufstieg.
    @discardableResult
    public mutating func schwarmPerkNeuwurf() -> Bool {
        guard var laufend = schwarm, laufend.zustand == .aufstieg, !laufend.bietetBonus,
              sterne.perkNeuwurf, !neuwurfBenutzt else { return false }
        // Nur was der Aufstieg auch anbieten dürfte: keine volle Gabe, bei drei belegten Plätzen keine vierte.
        let rest = PlingySchwarm.Perk.allCases.filter { !laufend.wahl.contains($0) && laufend.istWaehlbar($0) }
        guard rest.count >= laufend.wahl.count else { return false }
        laufend.wahl = Array(rest.prefix(laufend.wahl.count))
        schwarm = laufend
        neuwurfBenutzt = true
        return true
    }

    // MARK: Schwarm im Durchlauf

    mutating func schwarmAufbauen() {
        // Schwarm 2.0: Jeder Durchgang beginnt ohne Gaben; Gaben aus älteren Ständen verfallen hier.
        perks = []
        var neu = PlingySchwarm(saat: saat, stufe: kurve.modusStufe, runde: runde)
        neu.starten()
        // Die Leben des Durchlaufs. Heilungen füllen nur auf, was in diesem Schwarm verloren ging oder was die Gabe
        // Panzer an Höchstleben dazugibt (Konzept C.4: Lebensgewinn höchstens 0,2 bis 0,5 je Durchgang).
        neu.maxLeben = min(Self.lebenGrenze, max(1, leben))
        neu.leben = min(leben, neu.maxLeben)
        schwarm = neu
    }

    mutating func schwarmSchritt(dt: Double, eingabe: PlingyEingabe, zufall: inout PlingyZufall) {
        guard var laufend = schwarm else { return }
        let vorher = laufend
        laufend.schritt(dt: min(dt, 0.05), eingabe: SchwarmEingabe(zielX: eingabe.zielX, zielY: eingabe.zielY))
        ereignisse += PlingyEffektSchicht.schwarm(vorher: vorher, nachher: laufend, effekte: &effekte,
                                                  zufall: &zufall, ruhig: ruhig)
        // Schwarm 2.0: Ein Ereignis kündigt sich 1,5 s vorher mit einer Einblendung an, ganz ohne Ton spielbar.
        if let neu = laufend.angekuendigtesEreignis, vorher.angekuendigtesEreignis == nil {
            effekte.einblenden(neu.slot.art.textSchluessel, art: .warnung, dauer: PlingySchwarm.ereignisAnkuendigung)
        }
        schwarm = laufend
        uebernimmLeben(laufend.leben)
        if laufend.zustand == .vorbei {
            if laufend.ergebnis == .gewonnen { modusAbschliessen() } else { durchlaufBeenden() }
        }
    }
}

/// Der Schwarm als Modus im Durchlauf.
enum PlingySchwarmRegeln: PlingyDurchlaufRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) { lauf.schwarmAufbauen() }

    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.schwarmSchritt(dt: dt, eingabe: eingabe, zufall: &zufall)
    }

    /// Die Wellen tragen vier Fünftel des Ziels, der Boss das letzte.
    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        if let boss = lauf.schwarm?.boss {
            return 0.8 + 0.2 * (1 - Double(boss.leben) / Double(max(1, boss.maxLeben)))
        }
        return 0.8 * (lauf.schwarm?.fortschritt ?? 0)
    }

    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.schwarm else { return false }
        lauf.punkte += fertig.punkte
        // Schwarm 2.0: Die Gaben gelten nur für diesen Durchgang.
        lauf.perks = []
        let gewonnen = fertig.ergebnis == .gewonnen
        if gewonnen { lauf.sterne.verdienen(1) }
        return gewonnen
    }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) {
        lauf.punkte += lauf.schwarm?.punkte ?? 0
        lauf.perks = []
    }

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { lauf.schwarm?.zeit }

    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.schwarm?.leben ?? 0 }

    /// Die Gabenleiste: die Gaben dieses Durchgangs mit ihren Stapeln.
    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt {
        lauf.schwarm?.hudInhalt ?? .leer
    }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        if let schwarm = lauf.schwarm {
            return String(format: PlingySchwarmText.wert("plingy.schwarm.welle"), "\(schwarm.welle)")
        }
        return PlingyRundeText.fortschrittOhneModus(lauf)
    }
}
