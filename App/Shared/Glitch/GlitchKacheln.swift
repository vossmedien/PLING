import CoreGraphics
import Foundation

/// One tile of a mass, in top-left coordinates of the mass.
nonisolated struct GlitchKachel: Sendable, Equatable {
    enum Ton: Sendable { case cyan, magenta, lime, weiss, dunkel, liste, flaeche }
    enum Muster: Sendable { case voll, karo, quer, laengs }

    var ton: Ton
    var muster: Muster
    var rahmen: CGRect
}

/// The four tile masses of the design. Same seeds as the prototype, so the layout matches it.
nonisolated enum GlitchMasse: Sendable, Hashable, CaseIterable {
    /// Foot of the service rail, anchored bottom-left.
    case leiste
    /// Top right of the chat header, anchored top-right.
    case kopf
    /// Fringe between chat list and chat, anchored top-left, runs down the window.
    case kante
    /// Encryption noise inside the „Wird entschlüsselt“ bubble.
    case rauschen

    /// Tiles per layer: 0 stands still, 1 and 2 drift, 3 fades. `rauschen` has a still and a blinking layer.
    /// The density is the design's density on every strength level; only the step widths grow.
    func gruppen() -> [[GlitchKachel]] {
        let staerke = Double(GlitchVorgaben.staerke)
        switch self {
        case .leiste: return GlitchKachelGenerator.gruppen(GlitchKachelGenerator.leiste(samen: 3917, staerke: staerke), samen: 11)
        case .kopf: return GlitchKachelGenerator.gruppen(GlitchKachelGenerator.kopf(samen: 8123, staerke: staerke), samen: 12)
        case .kante: return GlitchKachelGenerator.gruppen(GlitchKachelGenerator.kante(samen: 2441, staerke: staerke), samen: 13)
        case .rauschen:
            let alle = GlitchKachelGenerator.rauschen(samen: 5521)
            return [alle.enumerated().filter { ($0.offset + 1) % 4 != 0 }.map(\.element),
                    alle.enumerated().filter { ($0.offset + 1) % 4 == 0 }.map(\.element)]
        }
    }

    /// The continuous tracks of the mass. `staerke` widens their steps without changing their rhythm.
    func spuren(staerke: CGFloat = GlitchVorgaben.staerke) -> [GlitchSpur?] {
        guard self != .rauschen else { return [nil, GlitchVorgaben.rauschen] }
        let faktor = staerke / GlitchVorgaben.staerke
        return [nil, GlitchVorgaben.drift1.skaliert(faktor), GlitchVorgaben.drift2.skaliert(faktor), GlitchVorgaben.blenden]
    }

    var groesse: CGSize {
        switch self {
        case .leiste: CGSize(width: 96, height: 304)
        case .kopf: CGSize(width: 280, height: 112)
        case .kante: CGSize(width: 56, height: 1520)
        case .rauschen: CGSize(width: 146, height: 60)
        }
    }
}

/// Port of the prototype's tile functions. Pure: a seed always gives the same tiles.
nonisolated enum GlitchKachelGenerator {
    private static func runde(_ wert: Double) -> Int { Int(floor(wert + 0.5)) }

    private static func kachelArt(_ r: GlitchSamenZufall, dunkel: Double) -> (GlitchKachel.Ton, GlitchKachel.Muster) {
        let n = r.naechste()
        let rest = 1 - dunkel
        let ton: GlitchKachel.Ton
        if n < dunkel { ton = .dunkel } else if n < dunkel + rest * 0.3 { ton = .cyan } else if n < dunkel + rest * 0.58 { ton = .magenta } else if n < dunkel + rest * 0.78 { ton = .lime } else { ton = .weiss }
        let f = r.naechste()
        let muster: GlitchKachel.Muster
        if f < 0.3 { muster = .voll } else if f < 0.68 { muster = .karo } else if f < 0.88 { muster = .quer } else { muster = .laengs }
        return (ton, muster)
    }

    static func leiste(samen: UInt32, staerke: Double) -> [GlitchKachel] {
        let r = GlitchSamenZufall(samen)
        let hoechste = runde(38 * staerke), niedrigste = runde(22 * staerke)
        var hoehe = runde(32 * staerke)
        var belegt = Set<[Int]>()
        var roh: [(ton: GlitchKachel.Ton, muster: GlitchKachel.Muster, x: Int, boden: Int, kante: Int)] = []
        for spalte in 0 ..< 11 {
            if r.naechste() > 0.4 { hoehe += runde((r.naechste() - 0.5) * 12) }
            hoehe = max(niedrigste, min(hoechste, hoehe))
            let saeule = spalte < 9 ? hoehe : max(2, runde(Double(hoehe) * (spalte == 9 ? 0.5 : 0.22) * (0.4 + r.naechste())))
            for zeile in 0 ..< saeule {
                if belegt.contains([spalte, zeile]) { continue }
                let q = Double(zeile) / Double(saeule)
                if q > 0.5, r.naechste() < (q - 0.5) * 1.6 { continue }
                let gross = r.naechste() < 0.14 && spalte < 10 && zeile + 1 < saeule && !belegt.contains([spalte + 1, zeile])
                if gross {
                    belegt.insert([spalte + 1, zeile])
                    belegt.insert([spalte, zeile + 1])
                    belegt.insert([spalte + 1, zeile + 1])
                }
                let art = kachelArt(r, dunkel: 0.12 + 0.42 * (1 - q))
                roh.append((art.0, art.1, spalte * 8, zeile * 8, gross ? 16 : 8))
            }
        }
        let hoehePunkte = GlitchMasse.leiste.groesse.height
        return roh.map {
            GlitchKachel(ton: $0.ton, muster: $0.muster, rahmen: CGRect(x: $0.x, y: Int(hoehePunkte) - $0.boden - $0.kante, width: $0.kante, height: $0.kante))
        }
    }

    static func kopf(samen: UInt32, staerke: Double) -> [GlitchKachel] {
        let r = GlitchSamenZufall(samen)
        let spalten = runde(18 + 12 * min(1, staerke))
        var hoehe = runde(14 * min(1, staerke + 0.1))
        let breite = Int(GlitchMasse.kopf.groesse.width)
        var kacheln: [GlitchKachel] = []
        for spalte in 0 ..< spalten {
            if r.naechste() > 0.58 { hoehe -= Int((r.naechste() * 2.4).rounded(.up)) }
            if r.naechste() < 0.18 { hoehe += 2 }
            hoehe = max(1, min(14, hoehe))
            for zeile in 0 ..< hoehe {
                let q = Double(zeile) / Double(hoehe)
                if q > 0.55, r.naechste() < (q - 0.55) * 1.8 { continue }
                let art = kachelArt(r, dunkel: 0.1 + 0.3 * r.naechste())
                kacheln.append(GlitchKachel(ton: art.0, muster: art.1, rahmen: CGRect(x: breite - spalte * 8 - 8, y: zeile * 8, width: 8, height: 8)))
            }
        }
        var i = 0.0
        while i < 18 * staerke {
            let art = kachelArt(r, dunkel: 0.1)
            let x = (spalten + Int(floor(r.naechste() * 5))) * 8
            let y = Int(floor(r.naechste() * 9)) * 8
            kacheln.append(GlitchKachel(ton: art.0, muster: art.1, rahmen: CGRect(x: breite - x - 8, y: y, width: 8, height: 8)))
            i += 1
        }
        return kacheln
    }

    static func kante(samen: UInt32, staerke: Double) -> [GlitchKachel] {
        let r = GlitchSamenZufall(samen)
        var kacheln: [GlitchKachel] = []
        var y = 0
        while y < 190 {
            let lauf = 2 + Int(floor(r.naechste() * 6))
            let w = Int(floor(r.naechste() * Double(1 + runde(3.5 * staerke))))
            if w > 0 {
                kacheln.append(GlitchKachel(ton: .liste, muster: .voll, rahmen: CGRect(x: 16, y: y * 8, width: w * 8, height: lauf * 8)))
            }
            if r.naechste() < 0.35 {
                let b = 1 + Int(floor(r.naechste() * 2))
                let h = 1 + Int(floor(r.naechste() * Double(lauf)))
                kacheln.append(GlitchKachel(ton: .flaeche, muster: .voll, rahmen: CGRect(x: 16 - b * 8, y: y * 8, width: b * 8, height: h * 8)))
            }
            for k in 0 ..< lauf {
                for _ in 0 ..< 2 where r.naechste() < 0.72 * min(1.2, staerke) {
                    let x = 16 + (w + Int(floor(r.naechste() * 4)) - 2) * 8
                    let art = kachelArt(r, dunkel: 0.2)
                    kacheln.append(GlitchKachel(ton: art.0, muster: art.1, rahmen: CGRect(x: x, y: (y + k) * 8, width: 8, height: 8)))
                }
            }
            y += lauf
        }
        return kacheln
    }

    static func rauschen(samen: UInt32) -> [GlitchKachel] {
        let r = GlitchSamenZufall(samen)
        var kacheln: [GlitchKachel] = []
        for spalte in 0 ..< 18 {
            for zeile in 0 ..< 8 {
                if r.naechste() < 0.32 + Double(17 - spalte) * 0.03 { continue }
                let art = kachelArt(r, dunkel: 0.3)
                kacheln.append(GlitchKachel(ton: art.0, muster: art.1, rahmen: CGRect(x: spalte * 8, y: zeile * 8 - 2, width: 8, height: 8)))
            }
        }
        return kacheln
    }

    /// Spreads the tiles over the layers of a mass: most stand still; only few layers ever move.
    static func gruppen(_ kacheln: [GlitchKachel], samen: UInt32) -> [[GlitchKachel]] {
        let r = GlitchSamenZufall(samen)
        var gruppen: [[GlitchKachel]] = [[], [], [], []]
        for kachel in kacheln {
            if kachel.ton == .liste || kachel.ton == .flaeche {
                gruppen[0].append(kachel)
                continue
            }
            let n = r.naechste()
            gruppen[n < 0.62 ? 0 : n < 0.76 ? 1 : n < 0.9 ? 2 : 3].append(kachel)
        }
        return gruppen
    }

    /// A broken separator: mostly the line color, a few short hot pieces, slightly offset.
    static func bruchlinie(samen: UInt32, teile: Int) -> [(wachstum: CGFloat, ton: GlitchKachel.Ton, dy: CGFloat)] {
        let r = GlitchSamenZufall(samen)
        let toene: [GlitchKachel.Ton] = [.dunkel, .dunkel, .dunkel, .cyan, .dunkel, .magenta, .dunkel, .lime]
        return (0 ..< teile).map { _ in
            let ton = toene[Int(floor(r.naechste() * Double(toene.count)))]
            let heiss = ton != .dunkel
            let dy = heiss ? floor(r.naechste() * 4) - 1 : 0
            let wachstum = heiss ? 2 + r.naechste() * 4 : 8 + r.naechste() * 30
            return (CGFloat(wachstum), ton, CGFloat(dy))
        }
    }
}
