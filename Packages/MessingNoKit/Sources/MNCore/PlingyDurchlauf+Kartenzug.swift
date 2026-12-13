import Foundation

/// Kartenzug im Durchlauf. Lebensregel: Fällt der Held auf 0, kostet das ein Leben des Durchlaufs (bei „Reserve“
/// einen Herz-Splitter); ist der Gegner nach drei Zügen nicht besiegt, gibt es Punkte nach Schaden und keinen
/// Verlust. Gewonnen ist der Kartenzug, wenn der Gegner fällt. Das Deck reist im Durchlauf mit (höchstens 8 Karten).
extension PlingyDurchlauf {
    @discardableResult
    public mutating func kartenzugSpielen(_ index: Int) -> Bool {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug else { return false }
        var laufend = vorher
        guard laufend.spielen(index) else { return false }
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
        return true
    }

    public mutating func kartenzugZugBeenden() {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug, vorher.phase == .zug else { return }
        var laufend = vorher
        laufend.zugBeenden()
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
    }

    /// Ein Tipp während des Gegnerzugs springt weiter.
    public mutating func kartenzugUeberspringen() {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug, vorher.phase == .gegner else { return }
        var laufend = vorher
        laufend.gegnerUeberspringen()
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
    }

    @discardableResult
    public mutating func kartenzugWaehlen(_ index: Int) -> Bool {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug else { return false }
        var laufend = vorher
        guard laufend.waehle(index) else { return false }
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
        return true
    }

    @discardableResult
    public mutating func kartenzugTauschen(_ deckIndex: Int) -> Bool {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug else { return false }
        var laufend = vorher
        guard laufend.tauschen(deckIndex) else { return false }
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
        return true
    }

    public mutating func kartenzugAuslassen() {
        guard zustand == .laeuft, wechsel == nil, let vorher = kartenzug, vorher.phase == .wahl else { return }
        var laufend = vorher
        laufend.auslassen()
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
    }

    /// Nur Labor und Tests: ändert den laufenden Kartenzug.
    public mutating func laborKartenzug(_ aenderung: (inout PlingyKartenzug) -> Void) {
        guard var laufend = kartenzug else { return }
        aenderung(&laufend)
        kartenzug = laufend
    }

    /// Nur Labor und Tests: ein Kartenzug mit diesem Deck.
    public mutating func laborKartenzugDeck(_ karten: [PlingyKartenzug.Karte]) {
        kartenzugDeck = Array(karten.prefix(PlingyKartenzug.deckGrenze))
        laborSpringe(zu: .kartenzug)
    }

    mutating func kartenzugAufbauen() {
        kartenzug = PlingyKartenzug(saat: saat, stufe: kurve.modusStufe, runde: runde, deck: kartenzugDeck)
    }

    /// Nach dem Ziel des Modus (1,9 s) sagt ein Banner die Regel dieses Gegners an; danach steht sie über ihm.
    static let regelAnsage = 2.0

    mutating func kartenzugSchritt(dt: Double, tipp: Bool) {
        guard let vorher = kartenzug else { return }
        var laufend = vorher
        if tipp, laufend.phase == .gegner { laufend.gegnerUeberspringen() } else { laufend.schritt(dt: dt) }
        if vorher.uhr < Self.regelAnsage, laufend.uhr >= Self.regelAnsage, !laufend.istVorbei {
            effekte.einblenden("plingy.kartenzug.regel", .schluessel("plingy.kartenzug.regel.\(laufend.regel.rawValue)"),
                               art: .warnung, dauer: 2.2)
        }
        kartenzugUebernehmen(vorher: vorher, nachher: laufend)
    }

    /// Übernimmt einen neuen Stand: Effekte, Deck, Lebensverlust und Abschluss.
    private mutating func kartenzugUebernehmen(vorher: PlingyKartenzug, nachher: PlingyKartenzug) {
        kartenzug = nachher
        kartenzugEffekte(vorher: vorher, nachher: nachher)
        if nachher.heldBesiegt, !vorher.heldBesiegt {
            if reserveBereit {
                reserveVerbrauchen()
            } else {
                leben = max(0, leben - 1)
                modusVerloren += 1
                rundeOhneVerlust = false
                // Der Verlust fällt im Tastendruck, nicht im Schritt: Ton, Haptik und Ansage kommen über das Ereignis.
                ereignisse.append(.leben)
            }
            if leben == 0 { return durchlaufBeenden() }
        }
        if nachher.istVorbei {
            kartenzugDeck = nachher.deck
            modusAbschliessen()
        }
    }

    private mutating func kartenzugEffekte(vorher: PlingyKartenzug, nachher: PlingyKartenzug) {
        let gegnerOrt = PlingyKartenzug.Layout.gegner
        let heldOrt = PlingyKartenzug.Layout.held
        let schaden = vorher.gegnerLeben - nachher.gegnerLeben
        if schaden > 0 {
            effekte.trefferBlitz(x: gegnerOrt.x, y: gegnerOrt.y, breite: 22, hoehe: 18, magenta: true)
            effekte.popup(x: gegnerOrt.x + 12, y: gegnerOrt.y - 10, wert: schaden, text: "−\(schaden)")
            if !ruhig { effekte.wackle(staerke: 0.3) }
            ereignisse.append(.bossTreffer)
        }
        let verlust = vorher.heldLeben - nachher.heldLeben
        if verlust > 0 {
            PlingyEffektSchicht.spielerTreffer(x: heldOrt.x, y: heldOrt.y, effekte: &effekte, ruhig: ruhig)
            effekte.popup(x: heldOrt.x + 12, y: heldOrt.y - 8, wert: verlust, text: "−\(verlust)")
        }
        if nachher.heldBlock > vorher.heldBlock {
            effekte.popup(x: heldOrt.x - 12, y: heldOrt.y - 8, wert: 0, text: "+\(nachher.heldBlock - vorher.heldBlock)")
            ereignisse.append(.schlaeger)
        }
        if nachher.handkarten.count < vorher.handkarten.count, vorher.phase == .zug, nachher.phase != .gegner {
            ereignisse.append(.karteSchluesselwort)
        }
        if vorher.gegnerLeben > 0, nachher.gewonnen {
            var zufall = PlingyZufall(saat: saat ^ UInt64(effektZeit * 1000) ^ 0x4B5A)
            PlingyEffektSchicht.bossBesiegt(x: gegnerOrt.x, y: gegnerOrt.y, name: "plingy.duell.gegner.\(nachher.gegner.rawValue)",
                                            effekte: &effekte, zufall: &zufall, ruhig: ruhig, ereignisse: &ereignisse)
        } else if vorher.phase != .wahl, nachher.phase == .wahl, !nachher.gewonnen {
            effekte.einblenden("plingy.kartenzug.zeit", art: .info, dauer: 1.6)
        } else if nachher.heldBesiegt, !vorher.heldBesiegt {
            effekte.einblenden("plingy.kartenzug.niederlage", art: .niederlage, dauer: 1.6)
        }
    }
}

extension PlingyKartenzug {
    /// Wo Gegner und Held im Feld stehen (für Bild und Effekte).
    public nonisolated enum Layout {
        public static let gegner = PlingyTurmwacht.Punkt(50, 70)
        public static let held = PlingyTurmwacht.Punkt(50, 118)
    }
}

/// Der Kartenzug als Modus im Durchlauf.
enum PlingyKartenzugRegeln: PlingyDurchlaufRegeln {
    static func modusStarten(_ lauf: inout PlingyDurchlauf, saat: UInt64) { lauf.kartenzugAufbauen() }

    static func schritt(_ lauf: inout PlingyDurchlauf, dt: Double, eingabe: PlingyEingabe,
                        zufall: inout PlingyZufall) {
        lauf.kartenzugSchritt(dt: dt, tipp: eingabe.tipp)
    }

    static func zielAnteil(_ lauf: PlingyDurchlauf) -> Double {
        guard let k = lauf.kartenzug else { return 0 }
        return 1 - Double(k.gegnerLeben) / Double(max(1, k.gegnerMax))
    }

    static func abschliessen(_ lauf: inout PlingyDurchlauf, bestandGeschafft: Bool) -> Bool {
        guard let fertig = lauf.kartenzug else { return false }
        lauf.punkte += fertig.punkte
        lauf.kartenzugDeck = fertig.deck
        let gewonnen = fertig.gewonnen || (bestandGeschafft && !fertig.istVorbei)
        if gewonnen { lauf.sterne.verdienen(1) }
        return gewonnen
    }

    static func punkteBeimEnde(_ lauf: inout PlingyDurchlauf) {
        // Mitten im Kampf zählt der Schaden bisher, danach die Punkte des Kampfs.
        guard let k = lauf.kartenzug else { return }
        lauf.punkte += k.punkte > 0 ? k.punkte : 2 * k.schadenGesamt
    }

    static func simulationsZeit(_ lauf: PlingyDurchlauf) -> Double? { lauf.kartenzug?.uhr }

    /// Der Held hat eigene Leben im Kampf; die Leben des Durchlaufs stehen daneben.
    static func lebenImModus(_ lauf: PlingyDurchlauf) -> Int { lauf.leben }

    static func hudInhalt(_ lauf: PlingyDurchlauf) -> PlingyHUDInhalt { .leer }

    static func fortschrittText(_ lauf: PlingyDurchlauf) -> String {
        guard let k = lauf.kartenzug else { return PlingyRundeText.fortschrittOhneModus(lauf) }
        return PlingyKartenzugText.format("plingy.kartenzug.zug", "\(min(k.zug, PlingyKartenzug.zuege))",
                                          "\(PlingyKartenzug.zuege)")
    }

    static var tippWirkt: Bool { true }
}
