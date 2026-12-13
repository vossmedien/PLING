import Foundation

/// Ein einfacher, ehrlicher Spieler für den Beweis, dass Runde 20 noch schaffbar ist. Er reagiert perfekt, aber nur
/// mit den Mitteln, die auch ein Mensch hat: Klappe im Flug, Zielen in Abwehr und Durchbruch, Ausweichen und
/// Einsammeln in Schwarm und Gewölbe, die vorhandene Duell-KI für die Karten.
public nonisolated enum PlingyRundeBot {
    /// Spielt den Durchlauf bis zur angegebenen Runde und meldet, ob er sie vollständig erreicht hat.
    @discardableResult
    public static func spiele(_ lauf: inout PlingyDurchlauf,
                              bisRunde: Int = PlingyDurchlauf.schaffbareRunde,
                              maxSchritte: Int = 6_000_000) -> Bool {
        if lauf.zustand == .bereit { lauf.starten(ab: lauf.runde) }
        var schritte = 0
        var letzterFortschritt = 0
        var ohneFortschritt = 0
        while lauf.runde < bisRunde {
            schritte += 1
            guard schritte < maxSchritte else { return false }
            // Ein Modus, der nicht vorankommt, beendet den Bot statt ihn endlos laufen zu lassen.
            if lauf.verlauf.count != letzterFortschritt {
                letzterFortschritt = lauf.verlauf.count
                ohneFortschritt = 0
            } else {
                ohneFortschritt += 1
                if ohneFortschritt > 30_000 { return false }
            }
            switch lauf.zustand {
            case .bereit:
                lauf.starten(ab: lauf.runde)
            case .pausiert:
                return lauf.runde >= bisRunde
            case .vorbei:
                // Alle Leben weg: der Bot hat die Runde nicht erreicht.
                return false
            case .wechsel:
                lauf.schritt(dt: 1.0 / 60)
            case .bilanz:
                bilanz(&lauf)
            case .laeuft:
                switch lauf.modus {
                case .flug, .abwehr, .durchbruch:
                    lauf.schritt(dt: 1.0 / 60, eingabe: eingabe(fuer: lauf.spiel))
                case .schwarm:
                    if let schwarm = lauf.schwarm, schwarm.zustand == .aufstieg {
                        if schwarm.wahl.isEmpty { lauf.schwarmAufstiegUeberspringen() }
                        else { lauf.schwarmPerkWaehlen(bestePerkWahl(schwarm.wahl)) }
                    } else if let schwarm = lauf.schwarm {
                        let e = PlingySchwarm.Bot.eingabe(fuer: schwarm)
                        lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: e.zielX, zielY: e.zielY))
                    }
                case .gewoelbe:
                    if let gewoelbe = lauf.gewoelbe, let angebot = gewoelbe.waffenwahl {
                        lauf.gewoelbeWaffenwahl(nehmen: PlingyGewoelbeBot.nehmen(angebot, fuer: gewoelbe))
                    } else if let gewoelbe = lauf.gewoelbe {
                        let e = PlingyGewoelbeBot.eingabe(fuer: gewoelbe)
                        lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(zielX: e.zielX, zielY: e.zielY))
                    }
                case .duell:
                    lauf.duellBotZug()
                case .turmwacht:
                    turmwacht(&lauf)
                case .kartenzug:
                    kartenzug(&lauf)
                }
            }
        }
        return lauf.runde >= bisRunde
    }

    /// Ein einzelner Bot-Schritt von 1/60 s im laufenden Durchlauf (Labor und Tests): Duell-Zug, Perk-Wahl oder
    /// Bewegung im jeweiligen Modus. Im Wechsel läuft nur die Zeit.
    public static func schritt(_ lauf: inout PlingyDurchlauf) {
        if lauf.zustand == .bilanz {
            bilanz(&lauf)
            return
        }
        guard lauf.zustand == .laeuft else {
            lauf.schritt(dt: 1.0 / 60)
            return
        }
        switch lauf.modus {
        case .duell:
            lauf.duellBotZug()
        case .turmwacht:
            turmwacht(&lauf)
        case .kartenzug:
            kartenzug(&lauf)
        case .schwarm:
            if let schwarm = lauf.schwarm, schwarm.zustand == .aufstieg {
                if schwarm.wahl.isEmpty { lauf.schwarmAufstiegUeberspringen() }
                else { lauf.schwarmPerkWaehlen(bestePerkWahl(schwarm.wahl)) }
                return
            }
            lauf.schritt(dt: 1.0 / 60, eingabe: eingabe(fuer: lauf))
        case .flug, .abwehr, .durchbruch, .gewoelbe:
            if lauf.modus == .gewoelbe, Self.gewoelbeWahl(&lauf) { return }
            lauf.schritt(dt: 1.0 / 60, eingabe: eingabe(fuer: lauf))
        }
    }

    /// Die Reihenfolge, in der der Bot Rundengaben nimmt: zuerst, was Leben schützt.
    static let gabenReihenfolge: [PlingyRundengabe] = [.starkerStart, .reserve, .sammler, .zaehler]

    /// Schließt die offene Rundenbilanz: nimmt die beste angebotene Rundengabe oder geht ohne Angebot weiter.
    public static func bilanz(_ lauf: inout PlingyDurchlauf) {
        guard let offen = lauf.bilanz else { return }
        let rang = { (gabe: PlingyRundengabe) in gabenReihenfolge.firstIndex(of: gabe) ?? gabenReihenfolge.count }
        guard let wahl = offen.angebot.indices.min(by: { rang(offen.angebot[$0]) < rang(offen.angebot[$1]) })
        else {
            lauf.bilanzWeiter()
            return
        }
        lauf.rundengabeWaehlen(wahl)
    }

    /// Beantwortet eine offene Waffenwahl im Gewölbe, bevor der nächste Schritt läuft.
    @discardableResult
    public static func gewoelbeWahl(_ lauf: inout PlingyDurchlauf) -> Bool {
        guard let gewoelbe = lauf.gewoelbe, let angebot = gewoelbe.waffenwahl else { return false }
        lauf.gewoelbeWaffenwahl(nehmen: PlingyGewoelbeBot.nehmen(angebot, fuer: gewoelbe))
        return true
    }

    /// Die Eingabe für den laufenden Modus, mit dem jeweiligen Bot.
    public static func eingabe(fuer lauf: PlingyDurchlauf) -> PlingyEingabe {
        switch lauf.modus {
        case .flug, .abwehr, .durchbruch:
            return eingabe(fuer: lauf.spiel)
        case .schwarm:
            guard let schwarm = lauf.schwarm else { return PlingyEingabe() }
            let e = PlingySchwarm.Bot.eingabe(fuer: schwarm)
            return PlingyEingabe(zielX: e.zielX, zielY: e.zielY)
        case .gewoelbe:
            guard let gewoelbe = lauf.gewoelbe else { return PlingyEingabe() }
            // Der Gewölbe-Bot denkt in Raumkoordinaten (120 × 120); der Durchlauf erwartet Feldkoordinaten.
            let e = PlingyGewoelbeBot.eingabe(fuer: gewoelbe)
            return PlingyEingabe(
                zielX: e.zielX.map(PlingyGewoelbe.Feld.feldX),
                zielY: e.zielY.map(PlingyGewoelbe.Feld.feldY))
        case .duell, .turmwacht, .kartenzug:
            return PlingyEingabe()
        }
    }

    /// Turmwacht: im Aufbau einen Turm nach dem anderen setzen, dann „LOS“; in der Welle läuft nur die Zeit.
    public static func turmwacht(_ lauf: inout PlingyDurchlauf) {
        guard let t = lauf.turmwacht else { return lauf.schritt(dt: 1.0 / 60) }
        if let wahl = PlingyTurmwacht.Bot.setzen(t) {
            lauf.turmwachtArt(wahl.art)
            lauf.turmwachtSetzen(wahl.platz)
        } else if t.phase == .aufbau {
            lauf.turmwachtLos()
        } else {
            lauf.schritt(dt: 1.0 / 60)
        }
    }

    /// Kartenzug: eine Karte nach der anderen, dann „ZUG BEENDEN“; nach dem Kampf die Kartenwahl.
    public static func kartenzug(_ lauf: inout PlingyDurchlauf) {
        guard let k = lauf.kartenzug else { return lauf.schritt(dt: 1.0 / 60) }
        switch k.phase {
        case .zug:
            if let karte = PlingyKartenzug.Bot.karte(k) { lauf.kartenzugSpielen(karte) } else { lauf.kartenzugZugBeenden() }
        case .wahl:
            if k.tauschOffen {
                if let platz = PlingyKartenzug.Bot.tausch(k) { lauf.kartenzugTauschen(platz) } else { lauf.kartenzugAuslassen() }
            } else {
                lauf.kartenzugWaehlen(PlingyKartenzug.Bot.wahl(k))
            }
        case .gegner, .vorbei:
            lauf.schritt(dt: 1.0 / 60)
        }
    }

    /// Die Eingabe für einen der drei bestehenden Modi.
    public static func eingabe(fuer spiel: PlingySpiel?) -> PlingyEingabe {
        guard let spiel else { return PlingyEingabe() }
        switch spiel.modus {
        case .flug: return flugEingabe(spiel)
        case .abwehr: return abwehrEingabe(spiel)
        case .durchbruch: return durchbruchEingabe(spiel)
        }
    }

    /// Die beste angebotene Gabe nach der Reihenfolge des Schwarm-Bots.
    public static func bestePerkWahl(_ wahl: [PlingySchwarm.Perk]) -> Int {
        let rang = PlingySchwarm.Bot.perkReihenfolge
        return wahl.indices.max { links, rechts in
            let l = rang.firstIndex(of: wahl[links]) ?? rang.count
            let r = rang.firstIndex(of: wahl[rechts]) ?? rang.count
            return l > r
        } ?? 0
    }
}
