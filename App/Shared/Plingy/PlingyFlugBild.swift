import MNCore
import SwiftUI

// MARK: Labor

extension PlingyLabor {
    /// Flug: the flight stays live for its frame series, steered by the autopilot; each obstacle and the
    /// Rauschfalke stand still for their pictures.
    static let flugVarianten: [PlingyLabor] = [
        PlingyLabor("flug", takt: .autopilot) { v in
            v.laborModus(.flug)
            for _ in 0 ..< 240 { v.lauf.schritt(dt: 1.0 / 60, eingabe: PlingyEingabe(tipp: v.autopilotFlug(v.spiel))) }
        },
    ] + PlingySpiel.FlugHindernis.allCases.map { art in
        PlingyLabor("flug-\(art.rawValue)") { v in
            v.laborModus(.flug)
            v.lauf.laborSpiel { $0.labFlugHindernis(art) }
        }
    } + [
        PlingyLabor("flug-falke") { v in
            v.laborModus(.flug)
            v.lauf.laborSpiel { $0.labFalkenKampf() }
        },
    ]
}

// MARK: Muster

/// The flight's cell patterns (characters as in `PlingyMuster`): the Stördrohne and the Rauschfalke in two frames.
enum PlingyFlugMuster {
    static let drohne = ["..MMM..", ".MMMMM.", "MWWMMMM", ".MMMMM.", "M.M.M.M"]
    static let falkeOben = [
        "M.........M", "MM.......MM", ".MMM...MMM.", "..MMMMMMM..", ".MWMMMMM...", "..MMMMM....", "....M......",
    ]
    static let falkeUnten = [
        "...........", "...MMMMM...", "..MWMMMMM..", ".MMMMMMMMM.", "MM.MMMMM.MM", "M...MMM...M", "....M......",
    ]
    static let block = ["MMMM", "MmMM", "MMmM", "MMMM"]
    static let warnung = ["..M", ".MM", "MMM", ".MM", "..M"]
    // F2: die vier Items als Zellmuster (Cyan, Weiß).
    static let schild = [".CCC.", "C...C", "C...C", "C...C", ".CCC."]
    static let magnet = ["C...C", "CC.CC", "C.C.C", "CC.CC", "C...C"]
    static let doppelfunke = ["..W..", ".WCW.", "WCCCW", ".WCW.", "..W.."]
    static let ruhepuls = ["C....", ".C...", "..C..", "...C.", "....C"]
    static let schildring = [".CCC.", "C...C", "C...C", "C...C", ".CCC."]
}

// MARK: Bild, HUD, Eingabe

extension PlingySpielView {
    func flugZeichnen(_ m: Maler, dunkel: Bool, deckung: CGFloat, spiel: PlingySpiel) {
        let stoerung = spiel.flug.stoerung > 0 && !ruhig
        let ruck = stoerung ? (Int(spiel.effektZeit * 24) % 3 == 0 ? 1.5 : -1.5) : 0
        let blinkt = ruhig || Int(spiel.effektZeit * 5) % 2 == 0

        if !ruhig {
            for y in stride(from: 12.0, to: PlingySpiel.feldHoehe, by: 30.0) {
                m.fuellen(0, y, PlingySpiel.feldBreite, 0.25, farben.linie, deckung: 0.35 * deckung)
            }
        }

        // Columns beyond the right edge already exist for the drone's planning; they show once they arrive.
        for (index, saeule) in spiel.flug.saeulen.enumerated() where saeule.x < PlingySpiel.feldBreite {
            let x = vorschau(saeule.x, -spiel.tempo) + ruck
            if saeule.tor == 1, index + 1 < spiel.flug.saeulen.count {
                torLinie(m, von: x + saeule.breite, bis: x + PlingySpiel.Hindernis.torAbstand, deckung: deckung)
            }
            saeuleZeichnen(m, saeule, x: x, stoerung: stoerung, blinkt: blinkt, dunkel: dunkel, spiel: spiel,
                           deckung: deckung)
        }

        if let drohne = spiel.flug.drohne { drohneZeichnen(m, drohne, dunkel: dunkel, blinkt: blinkt, spiel: spiel,
                                                           deckung: deckung) }
        if let falke = spiel.flug.falke { falkeZeichnen(m, falke, dunkel: dunkel, spiel: spiel, deckung: deckung) }

        let hoehe = vorschau(spiel.flug.hoehe, spiel.flug.fall)
        // A short trail follows the flap, calm mode draws none.
        if !ruhig {
            for index in 1 ... 3 {
                let versatz = Double(index) * 2.2
                m.fuellen(PlingySpiel.vogelX - 8 - versatz, hoehe - versatz * 0.4, 4, 1.2, farben.cyan,
                          deckung: deckung * (0.28 / Double(index)))
            }
        }
        brief(m, dunkel: dunkel, x: PlingySpiel.vogelX - 4.5 * 1.8, y: hoehe - 3.5 * 1.8,
              zelle: 1.8, offen: spiel.klappeOffen, deckung: deckung)
        // F2: gehaltener Schildfunke als Cyan-Ring um Plingy.
        if spiel.flug.schild {
            flugMuster(m, PlingyFlugMuster.schildring, PlingySpiel.vogelX, hoehe, zelle: 1.5, dunkel: dunkel,
                       deckung: deckung * (blinkt ? 0.9 : 0.5))
        }
        // Der Magnet zeigt seine Reichweite als feine Cyan-Punkte.
        if spiel.flug.magnet > 0, !ruhig {
            for schritt in 0 ..< 12 {
                let winkel = Double(schritt) / 12 * 2 * .pi + spiel.effektZeit
                m.fuellen(PlingySpiel.vogelX + cos(winkel) * FlugItem.magnetReichweite,
                          hoehe + sin(winkel) * FlugItem.magnetReichweite, 1.2, 1.2, farben.cyan,
                          deckung: deckung * 0.35)
            }
        }
    }

    private func saeuleZeichnen(_ m: Maler, _ saeule: PlingySpiel.Saeule, x: Double, stoerung: Bool, blinkt: Bool,
                                dunkel: Bool, spiel: PlingySpiel, deckung: CGFloat) {
        let lueckeOben = saeule.mitte - saeule.luecke / 2
        let lueckeUnten = saeule.mitte + saeule.luecke / 2
        let unten = PlingySpiel.feldHoehe - lueckeUnten
        if stoerung {
            m.fuellen(x - 1.6, 0, saeule.breite, lueckeOben, farben.cyan, deckung: 0.30 * deckung)
            m.fuellen(x + 1.6, 0, saeule.breite, lueckeOben, farben.magenta, deckung: 0.30 * deckung)
            m.fuellen(x - 1.6, lueckeUnten, saeule.breite, unten, farben.magenta, deckung: 0.30 * deckung)
            m.fuellen(x + 1.6, lueckeUnten, saeule.breite, unten, farben.cyan, deckung: 0.30 * deckung)
        }
        m.fuellen(x, 0, saeule.breite, lueckeOben, farben.flaeche, deckung: deckung)
        m.fuellen(x, lueckeUnten, saeule.breite, unten, farben.flaeche, deckung: deckung)
        m.fuellen(x, 0, 0.5, lueckeOben, farben.linie, deckung: deckung)
        m.fuellen(x + saeule.breite - 0.5, 0, 0.5, lueckeOben, farben.linie, deckung: deckung)
        m.fuellen(x, 0, saeule.breite, 0.5, farben.linie, deckung: deckung)
        m.fuellen(x, lueckeUnten, 0.5, unten, farben.linie, deckung: deckung)
        m.fuellen(x + saeule.breite - 0.5, lueckeUnten, 0.5, unten, farben.linie, deckung: deckung)
        m.fuellen(x, PlingySpiel.feldHoehe - 0.5, saeule.breite, 0.5, farben.linie, deckung: deckung)
        m.fuellen(x + 1, lueckeOben - 1.2, saeule.breite - 2, 1.2, farben.cyan, deckung: deckung)
        m.fuellen(x + 3, lueckeUnten, saeule.breite - 6, 1, farben.magenta, deckung: deckung)

        // Pendelsäule: the gap edges blink in magenta cells, from the moment the column comes into view.
        if saeule.pendel > 0 {
            let staerke: CGFloat = blinkt ? 1 : 0.35
            for spalte in stride(from: 0.0, to: saeule.breite, by: 4) {
                m.fuellen(x + spalte + 0.5, lueckeOben - 3.2, 2, 2, farben.magenta, deckung: deckung * staerke)
                m.fuellen(x + spalte + 0.5, lueckeUnten + 1.2, 2, 2, farben.magenta, deckung: deckung * staerke)
            }
        }
        // Flaute: glitch cells at half strength mark the field where a flap lifts less.
        if saeule.flaute {
            let breite = PlingySpiel.Hindernis.flauteBreite
            let hoehe = PlingySpiel.Hindernis.flauteHoehe
            let links = x + saeule.breite / 2 - breite / 2
            let oben = saeule.mitte - hoehe / 2
            let takt = ruhig ? 0 : Int(spiel.effektZeit * 8)
            for reihe in 0 ..< Int(hoehe / 2) {
                for spalte in 0 ..< Int(breite / 2)
                where (reihe * reihe * 7 + spalte * 13 + reihe * spalte * 5 + takt) % 5 == 0 {
                    let farbe = (reihe + spalte) % 2 == 0 ? farben.cyan : farben.magenta
                    m.fuellen(links + Double(spalte) * 2, oben + Double(reihe) * 2, 2, 2, farbe, deckung: deckung * 0.5)
                }
            }
        }
        if saeule.funke && !saeule.funkeGenommen {
            // Mit Magnet wandert der Funke aus der Lückenmitte zu Plingy.
            funkeZeichnen(m, x: x + saeule.breite / 2 + saeule.funkeVersatzX,
                          y: saeule.mitte + saeule.funkeVersatzY, spiel: spiel, deckung: deckung)
        }
        // F2: das Item liegt in der Lücke an der Stelle des Funkens.
        if let item = saeule.item, !saeule.itemGenommen {
            let muster = switch item {
            case .schildfunke: PlingyFlugMuster.schild
            case .magnet: PlingyFlugMuster.magnet
            case .doppelfunke: PlingyFlugMuster.doppelfunke
            case .ruhepuls: PlingyFlugMuster.ruhepuls
            }
            let puls = ruhig ? 0.0 : sin(spiel.effektZeit * 5 + saeule.mitte) * 0.4
            flugMuster(m, muster, x + saeule.breite / 2, saeule.mitte + puls, zelle: 1.2, dunkel: dunkel,
                       deckung: deckung)
        }
    }

    private func funkeZeichnen(_ m: Maler, x: Double, y: Double, spiel: PlingySpiel, deckung: CGFloat) {
        let puls = ruhig ? 0.0 : sin(spiel.effektZeit * 6 + y) * 0.8
        m.fuellen(x - 1.4, y - 1.4 + puls, 2.8, 2.8, farben.cyan, deckung: deckung)
        m.fuellen(x + 1.2, y + 0.8 - puls, 1.6, 1.6, farben.magenta, deckung: deckung)
    }

    /// Doppeltor: a line joins the two columns of a pair at the top and at the bottom.
    private func torLinie(_ m: Maler, von: Double, bis: Double, deckung: CGFloat) {
        m.fuellen(von, 2, bis - von, 0.6, farben.linie, deckung: deckung)
        m.fuellen(von, PlingySpiel.feldHoehe - 2.6, bis - von, 0.6, farben.linie, deckung: deckung)
    }

    /// The Stördrohne: first its blinking mark at the right edge, then the drone itself.
    private func drohneZeichnen(_ m: Maler, _ drohne: PlingySpiel.Drohne, dunkel: Bool, blinkt: Bool,
                                spiel: PlingySpiel, deckung: CGFloat) {
        if drohne.warnung > 0 {
            flugMuster(m, PlingyFlugMuster.warnung, PlingySpiel.feldBreite - 4, drohne.y, zelle: 1.4, dunkel: dunkel,
                       deckung: deckung * (blinkt ? 1 : 0.3))
            return
        }
        let x = vorschau(drohne.x, -spiel.tempo * 1.3)
        flugMuster(m, PlingyFlugMuster.drohne, x, drohne.y, zelle: 1.1, dunkel: dunkel, deckung: deckung)
    }

    /// The Rauschfalke on the right, his blocks and sparks, and his bar above the floor.
    private func falkeZeichnen(_ m: Maler, _ falke: PlingySpiel.Falke, dunkel: Bool, spiel: PlingySpiel,
                               deckung: CGFloat) {
        let fluegel = ruhig || Int(falke.alter * 4) % 2 == 0
        let muster = fluegel ? PlingyFlugMuster.falkeOben : PlingyFlugMuster.falkeUnten
        // Announcing a throw he flashes white, and a dotted line shows the height the block will fly at; calm mode
        // keeps only the line.
        let ansage = falke.wirftGleich && !ruhig && Int(spiel.effektZeit * 8) % 2 == 1
        flugMuster(m, muster, falke.xJetzt, falke.y, zelle: 1.6, dunkel: dunkel, deckung: deckung,
                   weiss: ansage)
        if falke.wirftGleich {
            for x in stride(from: PlingySpiel.vogelX - 6, to: falke.xJetzt - 10, by: 4) {
                m.fuellen(x, falke.y - 0.4, 1.6, 0.8, farben.magenta, deckung: deckung * 0.6)
            }
        }
        for block in falke.bloecke {
            flugMuster(m, PlingyFlugMuster.block, vorschau(block.x, -70), block.y, zelle: 1.5, dunkel: dunkel,
                       deckung: deckung)
        }
        for funke in falke.funken {
            funkeZeichnen(m, x: vorschau(funke.x, -spiel.tempo), y: funke.y, spiel: spiel, deckung: deckung)
        }
        let breite = 60.0
        let links = (PlingySpiel.feldBreite - breite) / 2
        let anteil = Double(falke.treffer) / Double(max(1, falke.gesamt))
        m.fuellen(links, PlingySpiel.feldHoehe - 14, breite, 2, farben.linie, deckung: deckung)
        m.fuellen(links, PlingySpiel.feldHoehe - 14, breite * anteil, 2, farben.magenta, deckung: deckung)
    }

    /// Paints one cell pattern centred on a point; `weiss` turns its magenta cells white (the announcement).
    private func flugMuster(_ m: Maler, _ zeilen: [String], _ x: Double, _ y: Double, zelle: Double, dunkel: Bool,
                            deckung: CGFloat, weiss: Bool = false) {
        let hoehe = Double(zeilen.count) * zelle
        let breite = Double(zeilen.first?.count ?? 0) * zelle
        let weissFarbe = farben.text
        for (reihe, zeile) in zeilen.enumerated() {
            for (spalte, zeichen) in zeile.enumerated() where zeichen != "." {
                let farbe: Color = switch zeichen.uppercased() {
                case "W": weissFarbe
                case "C": farben.cyan
                default: weiss ? weissFarbe : farben.magenta
                }
                m.fuellen(x - breite / 2 + Double(spalte) * zelle, y - hoehe / 2 + Double(reihe) * zelle, zelle, zelle,
                          farbe, deckung: deckung * (zeichen.isLowercase ? 0.25 : 1))
            }
        }
    }

    /// The brief as the flight figure, on the template's cell grid.
    func brief(_ m: Maler, dunkel: Bool, x: Double, y: Double, zelle: Double, offen: Bool,
               deckung: CGFloat = 1) {
        let rahmen = offen ? PlingRahmen(bild: .klappeAuf) : PlingRahmen.ruheA
        for zelleWert in rahmen.zellen where zelleWert.x >= 0 {
            m.fuellen(x + Double(zelleWert.x) * zelle, y + Double(zelleWert.y) * zelle, zelle, zelle,
                      Color(hex: zelleWert.farbe.hex(dunkel: dunkel)), deckung: deckung * rahmen.deckung(zelleWert))
        }
    }

    /// The lab's autopilot: the next gap, or in the Rauschfalke's fight the next spark.
    func autopilotFlug(_ spiel: PlingySpiel) -> Bool {
        let saeule = spiel.flug.saeulen
            .filter { $0.x + $0.breite > PlingySpiel.vogelX - PlingySpiel.halbBreite }
            .min { $0.x < $1.x }
        let funke = spiel.flug.falke?.funken.filter { $0.x > PlingySpiel.vogelX - 4 }.min { $0.x < $1.x }
        let ziel = saeule?.mitte ?? funke?.y ?? PlingySpiel.feldHoehe / 2
        return spiel.flug.hoehe > ziel + 1
    }

    /// The goal bar with a mark at each checkpoint; a reached one turns to the text colour.
    var flugZielLeiste: some View {
        let marken = lauf.spiel?.flugZielMarken ?? []
        let anteil = lauf.zielAnteil
        return zielBalken.overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                ForEach(Array(marken.enumerated()), id: \.offset) { _, marke in
                    Rectangle()
                        .fill(anteil >= marke ? farben.text : farben.magenta)
                        .frame(width: 2, height: 7)
                        .offset(x: 64 * marke - 1)
                }
            }
            .frame(width: 64, alignment: .leading)
            .accessibilityHidden(true)
        }
    }

    /// A tap flaps.
    var flugNimmtTipp: Bool { true }
}
