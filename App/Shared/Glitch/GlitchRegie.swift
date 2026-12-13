import CoreGraphics
import Foundation

/// What a rift looks like. Each variant reads differently on screen; `GlitchRegie` picks them.
nonisolated enum GlitchVariante: String, CaseIterable, Sendable {
    /// The design's rift: two bars, shifted blocks, split headline.
    case riss
    /// Thin scanlines of the timeline slip sideways, one or two clusters.
    case zeilen
    /// The color channels drift apart: wide bubble edges, ghosted headline, one channel on each window edge.
    case kanal
    /// Stepped tile clusters in the timeline and on the window edges.
    case bloecke
    /// Dark strips drop out behind the content, photo strips vanish.
    case ausfall
    /// Headline, separator and header tiles tear, the top edge frays.
    case kopfriss
    /// The rare big one: everything above at once, on all four edges.
    case lawine
    /// Whole horizontal sections tear sideways: wide bands of changing height and width, a frozen strip,
    /// noise bands and colour seams on every cut.
    case scheiben

    /// Share of all picks before the no-repeat rule.
    var gewicht: Double {
        switch self {
        case .riss: 0.19
        case .zeilen: 0.18
        case .kanal: 0.15
        case .bloecke: 0.13
        case .ausfall: 0.1
        case .kopfriss: 0.06
        case .lawine: 0.04
        case .scheiben: 0.15
        }
    }

    /// True when the variant moves blocks and bubble edges. All others cost no SwiftUI update per bubble.
    var bewegtBloecke: Bool { self == .riss || self == .kanal || self == .bloecke || self == .lawine || self == .scheiben }
    /// Number of visible steps; every step lasts at least `GlitchVorgaben.kuerzesterSchritt`.
    var schritte: Int { self == .riss ? 2 : self == .lawine || self == .kopfriss || self == .zeilen || self == .scheiben ? 3 : 2 }
    /// Length of the whole effect. The design's rift keeps its fixed 220 ms.
    var dauer: ClosedRange<Double> {
        switch self {
        case .riss: GlitchVorgaben.rissBlockDauer ... GlitchVorgaben.rissBlockDauer
        case .zeilen: 0.24 ... 0.34
        case .kanal: 0.2 ... 0.3
        case .bloecke: 0.18 ... 0.3
        case .ausfall: 0.2 ... 0.32
        case .kopfriss: 0.26 ... 0.36
        case .lawine: 0.36 ... 0.46
        case .scheiben: 0.28 ... 0.42
        }
    }
    /// Offsets of the lower headline half per step, before the strength.
    var titel: [CGFloat] {
        switch self {
        case .riss: GlitchVorgaben.rissTitel.bilder
        case .zeilen: [8, -6, 4]
        case .kanal: [9, -7]
        case .bloecke: [-11, 7]
        case .ausfall: [6, 0]
        case .kopfriss: [24, -17, 10]
        case .lawine: [26, -20, 12]
        case .scheiben: [22, -15, 9]
        }
    }
    /// Offsets of the separators and header tiles per step, before the strength.
    var kopf: [CGFloat] {
        switch self {
        case .kopfriss: [14, -10, 6]
        case .lawine: [16, -12, 7]
        case .scheiben: [9, -7, 5]
        default: []
        }
    }
    /// Offset of the headline's color ghosts per step, before the strength.
    var kanal: [CGFloat] {
        switch self {
        case .kanal: [7, -5]
        case .lawine: [6, -4, 3]
        case .scheiben: [8, -6, 4]
        default: []
        }
    }
    /// Share of the random block offset per step.
    var bloecke: [CGFloat] {
        switch self {
        case .riss: GlitchVorgaben.rissBlock.bilder
        case .lawine: [1, -0.6, 0.4]
        case .scheiben: [1, -0.7, 0.5]
        default: [1, -0.5]
        }
    }
    var hatBalken: Bool { self == .riss || self == .lawine }
}

/// The pick of the next rift: weighted, never the same variant twice in a row, the last but one rarely.
/// A fixed seed gives the same sequence on every run.
nonisolated struct GlitchRegie {
    private(set) var letzte: GlitchVariante?
    private var vorletzte: GlitchVariante?
    /// Picks since the last big event. A second one needs a real pause.
    private var seitLawine = Int.max

    mutating func waehlen(_ zufall: GlitchZufall) -> GlitchVariante {
        let moeglich = GlitchVariante.allCases.filter { $0 != letzte && ($0 != .lawine || seitLawine >= GlitchVorgaben.lawineAbstand) }
        let gewichte = moeglich.map { $0 == vorletzte ? $0.gewicht * GlitchVorgaben.vorletzteGewicht : $0.gewicht }
        var rest = zufall.naechste() * gewichte.reduce(0, +)
        var gewaehlt = moeglich[moeglich.count - 1]
        for (variante, gewicht) in zip(moeglich, gewichte) {
            rest -= gewicht
            if rest < 0 { gewaehlt = variante; break }
        }
        vorletzte = letzte
        letzte = gewaehlt
        seitLawine = gewaehlt == .lawine ? 0 : seitLawine == .max ? .max : seitLawine + 1
        return gewaehlt
    }

    /// Time to the next self-triggered rift: mostly short or medium gaps, sometimes a long calm.
    static func warten(_ zufall: GlitchZufall) -> Double {
        let art = zufall.naechste()
        for stufe in GlitchVorgaben.selbstAbstaende where art < stufe.bis {
            return zufall.bereich(stufe.von.lowerBound, stufe.von.upperBound)
        }
        return zufall.bereich(GlitchVorgaben.selbstRissMinimum, GlitchVorgaben.selbstRissMaximum)
    }

    /// Strength of one rift. Skewed: most are moderate, few run far above 1.
    static func staerke(_ zufall: GlitchZufall) -> CGFloat {
        let wert = zufall.naechste()
        return GlitchVorgaben.staerkeBereich.lowerBound
            + CGFloat(pow(wert, GlitchVorgaben.staerkeSchiefe)) * (GlitchVorgaben.staerkeBereich.upperBound - GlitchVorgaben.staerkeBereich.lowerBound)
    }
}

/// One strip or tile of a disturbance. Plain value: its geometry is tested without a window.
nonisolated struct GlitchStoerStueck: Sendable, Equatable {
    enum Ort: Sendable, Hashable { case flaeche, links, rechts, oben, unten }
    enum Muster: Sendable, Hashable { case voll, karo, quer }

    var ort: Ort
    /// Position along the height of the host: a share plus points. Unused on the top and bottom edge, see `rahmen`.
    var lage: CGFloat
    var lagePunkte: CGFloat = 0
    /// Start along the width as a share (only `flaeche`, `oben`, `unten`).
    var start: CGFloat = 0
    /// Length along the main axis: a share plus points.
    var laenge: CGFloat
    var laengePunkte: CGFloat = 0
    var dicke: CGFloat
    var ton: GlitchKachel.Ton
    var muster: Muster = .voll
    /// Offset along the main axis per step; nil hides the piece in that step.
    var versatz: [CGFloat?]

    /// Place inside a host of `groesse`. `obenZone` and `untenZone` are the free bands above and below the content.
    func rahmen(in groesse: CGSize, obenZone: CGFloat, untenZone: CGFloat) -> CGRect {
        let quer = laenge * groesse.width + laengePunkte
        let hoch = laenge * groesse.height + laengePunkte
        switch ort {
        case .flaeche:
            return CGRect(x: start * groesse.width, y: lage * groesse.height + lagePunkte, width: quer, height: dicke)
        case .links:
            return CGRect(x: 0, y: lage * groesse.height, width: dicke, height: hoch)
        case .rechts:
            return CGRect(x: groesse.width - dicke, y: lage * groesse.height, width: dicke, height: hoch)
        case .oben:
            return CGRect(x: start * groesse.width, y: lage * max(0, obenZone - dicke), width: quer, height: dicke)
        case .unten:
            return CGRect(x: start * groesse.width, y: groesse.height - untenZone + lage * max(0, untenZone - dicke), width: quer, height: dicke)
        }
    }

    var istWaagerecht: Bool { ort != .links && ort != .rechts }
}

/// Turns variant, strength and seed into pieces. Same input, same pieces.
nonisolated enum GlitchStoerPlaner {
    static let groesstesFlaechenStueck: CGFloat = 26
    /// Edge pieces stay this thin: narrower than the smallest content inset of all windows.
    static let randDicke: CGFloat = 8
    /// Thickest piece in the top and bottom bands.
    static let bandDicke: CGFloat = GlitchVorgaben.randZone
    static let hoechsteAnzahl = 64

    static func stuecke(_ variante: GlitchVariante, staerke: CGFloat, samen: UInt32) -> [GlitchStoerStueck] {
        var plan = Plan(z: GlitchSamenZufall(samen), s: staerke, schritte: variante.schritte)
        switch variante {
        case .riss:
            break
        case .zeilen:
            plan.zeilenBuendel(anzahl: plan.ganz(8, 13))
            if plan.z.naechste() < 0.5 { plan.zeilenBuendel(anzahl: plan.ganz(4, 8)) }
            if plan.z.naechste() < 0.6 { plan.rauschband() }
        case .kanal:
            plan.kanalKanten()
            for _ in 0 ..< plan.ganz(2, 4) { plan.kanalLinie() }
        case .bloecke:
            for _ in 0 ..< plan.ganz(2, 3) { plan.treppe(stufen: plan.ganz(4, 6)) }
            for _ in 0 ..< plan.ganz(3, 6) { plan.randBlock() }
            plan.datenmuell()
        case .ausfall:
            for _ in 0 ..< plan.ganz(2, 4) { plan.ausfallStreifen() }
        case .kopfriss:
            for _ in 0 ..< plan.ganz(5, 9) { plan.band(.oben) }
            for _ in 0 ..< plan.ganz(4, 8) { plan.ausfransung() }
            plan.seitenfetzen()
        case .lawine:
            plan.kanalKanten()
            plan.zeilenBuendel(anzahl: 7)
            plan.treppe(stufen: 5)
            plan.ausfallStreifen()
            plan.einfrieren()
            plan.datenmuell()
            for _ in 0 ..< 6 { plan.band(.oben) }
            for _ in 0 ..< 5 { plan.band(.unten) }
            for _ in 0 ..< 6 { plan.randBlock() }
        case .scheiben:
            for _ in 0 ..< plan.ganz(2, 3) { plan.scheibe() }
            plan.einfrieren()
            for _ in 0 ..< plan.ganz(2, 4) { plan.rauschband() }
            for _ in 0 ..< plan.ganz(1, 3) { plan.kanalLinie() }
            for _ in 0 ..< plan.ganz(2, 4) { plan.randBlock() }
        }
        return Array(plan.stuecke.prefix(hoechsteAnzahl))
    }

    private struct Plan {
        let z: GlitchSamenZufall
        let s: CGFloat
        let schritte: Int
        var stuecke: [GlitchStoerStueck] = []

        func wert(_ von: CGFloat, _ bis: CGFloat) -> CGFloat { von + CGFloat(z.naechste()) * (bis - von) }
        func ganz(_ von: Int, _ bis: Int) -> Int { von + Int(z.naechste() * Double(bis - von + 1)) }
        func ton() -> GlitchKachel.Ton { [.cyan, .magenta, .lime][Int(z.naechste() * 3)] }
        func kanal() -> GlitchKachel.Ton { z.naechste() < 0.5 ? .cyan : .magenta }
        /// One offset per step; the sign changes at random.
        func spruenge(_ von: CGFloat, _ bis: CGFloat) -> [CGFloat?] {
            (0 ..< schritte).map { _ in (z.naechste() < 0.5 ? -1 : 1) * wert(von, bis) * s }
        }

        mutating func zeilenBuendel(anzahl: Int) {
            let hoehe = wert(0.05, 0.88)
            var y: CGFloat = 0
            for index in 0 ..< anzahl {
                let links = z.naechste() < 0.5
                let laenge = wert(0.3, 0.95)
                stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: hoehe, lagePunkte: y, start: links ? 0 : 1 - laenge, laenge: laenge,
                                                 dicke: [1, 2, 2, 3][Int(z.naechste() * 4)], ton: index % 4 == 3 ? .weiss : kanal(),
                                                 versatz: spruenge(10, 42)))
                y += wert(3, 9)
            }
        }

        mutating func kanalKanten() {
            for (ort, ton) in [(GlitchStoerStueck.Ort.links, GlitchKachel.Ton.cyan), (.rechts, .magenta)] {
                stuecke.append(GlitchStoerStueck(ort: ort, lage: 0, laenge: 1, dicke: 5, ton: ton,
                                                 versatz: (0 ..< schritte).map { $0 % 2 == 0 ? 0 : wert(-30, 30) * s }))
            }
        }

        mutating func kanalLinie() {
            let hoehe = wert(0.06, 0.94), laenge = wert(0.4, 1), start = wert(0, 1 - laenge), weite = wert(4, 9) * s
            for (index, ton) in [GlitchKachel.Ton.cyan, .magenta].enumerated() {
                stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: hoehe, lagePunkte: CGFloat(index) * 3, start: start, laenge: laenge, dicke: 2, ton: ton,
                                                 versatz: (0 ..< schritte).map { schritt in (index == 0 ? 1 : -1) * (schritt == 0 ? weite : -weite * 0.6) }))
            }
        }

        /// A whole horizontal section that tears sideways. Height and width change from band to band.
        mutating func scheibe() {
            let breite = wert(0.45, 1)
            let start = wert(0, 1 - breite)
            let hoehe = min(GlitchStoerPlaner.groesstesFlaechenStueck, wert(16, 26) * min(1.25, s))
            let lage = wert(0.03, 0.88)
            let weite = min(120, wert(12, 46) * s)
            let richtung: CGFloat = z.naechste() < 0.5 ? -1 : 1
            let spruenge = (0 ..< schritte).map { _ in richtung * weite * (z.naechste() < 0.65 ? 1 : -0.65) }
            // Most bodies are coloured; a band that only repeats the background reads as a thin line, not as a section.
            let farbig = z.naechste() < 0.6
            let ton: GlitchKachel.Ton = farbig
                ? (z.naechste() < 0.55 ? kanal() : ton())
                : [.dunkel, .liste, .flaeche][Int(z.naechste() * 3)]
            let muster: GlitchStoerStueck.Muster = z.naechste() < 0.45 ? .quer : z.naechste() < 0.5 ? .karo : .voll
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, start: start, laenge: breite, dicke: hoehe, ton: ton,
                                             muster: muster, versatz: spruenge))
            // Colour seams on both cut edges: the body moves, its seams move a little further.
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, start: start, laenge: breite, dicke: 2,
                                             ton: z.naechste() < 0.5 ? .weiss : kanal(), versatz: spruenge.map { $0 * 1.15 }))
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, lagePunkte: max(0, hoehe - 2), start: start, laenge: breite, dicke: 2,
                                             ton: kanal(), versatz: spruenge.map { -$0 * 0.85 }))
        }

        /// A strip that sticks where it is for the whole rift: the short freeze of one section.
        mutating func einfrieren() {
            let hoehe = min(24, wert(10, 20))
            let lage = wert(0.08, 0.82)
            let breite = wert(0.55, 1)
            let start = wert(0, 1 - breite)
            let weite = min(90, wert(16, 34) * s)
            let richtung: CGFloat = z.naechste() < 0.5 ? -1 : 1
            let fest = Array(repeating: richtung * weite, count: schritte)
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, start: start, laenge: breite, dicke: hoehe,
                                             ton: [.dunkel, .liste, .flaeche][Int(z.naechste() * 3)], muster: .quer, versatz: fest))
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, start: start, laenge: breite, dicke: 2, ton: .weiss, versatz: fest))
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: lage, lagePunkte: max(0, hoehe - 2), start: start, laenge: breite, dicke: 2,
                                             ton: kanal(), versatz: fest))
        }

        /// A thin band of noise that jumps further than the section around it.
        mutating func rauschband() {
            let hoehe = wert(2, 4)
            let breite = wert(0.45, 1)
            let start = wert(0, 1 - breite)
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: wert(0.04, 0.94), start: start, laenge: breite, dicke: hoehe,
                                             ton: z.naechste() < 0.5 ? kanal() : (z.naechste() < 0.5 ? .weiss : .lime),
                                             muster: z.naechste() < 0.7 ? .quer : .karo, versatz: spruenge(6, 22)))
        }

        /// A dense cluster of small garbage blocks, as if the decoder lost part of the picture.
        mutating func datenmuell() {
            let mitte = wert(0.08, 0.86)
            for _ in 0 ..< ganz(10, 20) {
                stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: mitte + wert(-0.05, 0.05), start: wert(0.02, 0.9),
                                                 laenge: 0, laengePunkte: CGFloat(ganz(1, 3) * 6), dicke: CGFloat(ganz(1, 2) * 6),
                                                 ton: z.naechste() < 0.4 ? kanal() : ton(),
                                                 muster: z.naechste() < 0.5 ? .karo : .quer, versatz: spruenge(3, 16)))
            }
        }

        /// A stepped cluster on the 8 pt grid.
        mutating func treppe(stufen: Int) {
            var x = wert(0, 0.8), y = wert(0.04, 0.9)
            let richtung: CGFloat = z.naechste() < 0.5 ? -1 : 1
            for _ in 0 ..< stufen {
                let breite = CGFloat(ganz(2, 7) * 8), hoehe = CGFloat(ganz(1, 2) * 8)
                stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: y, start: x, laenge: 0, laengePunkte: breite, dicke: hoehe, ton: ton(),
                                                 muster: [.voll, .karo, .quer][Int(z.naechste() * 3)], versatz: spruenge(0, 16)))
                y += 0.016
                x += richtung * wert(0.01, 0.05)
            }
        }

        mutating func randBlock() {
            stuecke.append(GlitchStoerStueck(ort: z.naechste() < 0.5 ? .links : .rechts, lage: wert(0.02, 0.9), laenge: 0, laengePunkte: wert(8, 44),
                                             dicke: [4, 6, 8][Int(z.naechste() * 3)], ton: ton(), muster: z.naechste() < 0.4 ? .karo : .voll,
                                             versatz: spruenge(4, 22)))
        }

        mutating func ausfallStreifen() {
            let hoehe = wert(0.04, 0.9), dicke = min(GlitchStoerPlaner.groesstesFlaechenStueck, wert(8, 16) * s)
            // A line that fails once, not a line that blinks or moves.
            let an = (0 ..< schritte).map { $0 < max(1, schritte - 1) ? CGFloat(0) : nil }
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: hoehe, laenge: 1, dicke: dicke, ton: .dunkel, muster: .quer, versatz: an))
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: hoehe, lagePunkte: dicke, laenge: 1, dicke: 1, ton: kanal(), versatz: an))
        }

        mutating func band(_ ort: GlitchStoerStueck.Ort) {
            stuecke.append(GlitchStoerStueck(ort: ort, lage: wert(0, 1), start: wert(0, 0.75), laenge: wert(0.08, 0.35), dicke: wert(2, GlitchStoerPlaner.bandDicke),
                                             ton: ton(), muster: z.naechste() < 0.3 ? .karo : .voll, versatz: spruenge(6, 34)))
        }

        /// Hangs from the header into the timeline, behind the bubbles.
        mutating func ausfransung() {
            stuecke.append(GlitchStoerStueck(ort: .flaeche, lage: 0, lagePunkte: wert(0, 22), start: wert(0, 0.85), laenge: 0, laengePunkte: CGFloat(ganz(3, 12) * 8),
                                             dicke: CGFloat(ganz(1, 2) * 4), ton: ton(), muster: z.naechste() < 0.4 ? .quer : .voll, versatz: spruenge(6, 30)))
        }

        mutating func seitenfetzen() {
            for ort in [GlitchStoerStueck.Ort.links, .rechts] {
                stuecke.append(GlitchStoerStueck(ort: ort, lage: wert(0, 0.04), laenge: wert(0.06, 0.16), dicke: wert(3, 6), ton: kanal(), versatz: spruenge(6, 24)))
            }
        }
    }
}
