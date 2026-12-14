import CoreGraphics
import Foundation
import Testing
@testable import MNCore

@Suite struct BildBearbeitungTests {
    private func strich(_ x: Double = 0.5) -> BildEbene {
        .strich(Strich(farbe: .rot, staerke: StrichStaerke.mittel.rawValue, punkte: [CGPoint(x: x, y: 0.5)]))
    }

    private func nah(_ a: CGPoint, _ b: CGPoint, _ toleranz: CGFloat = 0.0001) -> Bool {
        abs(a.x - b.x) < toleranz && abs(a.y - b.y) < toleranz
    }

    @Test func freshEditIsUnchanged() {
        #expect(BildBearbeitung().istUnveraendert)
        #expect(!BildBearbeitung(ebenen: [strich()]).istUnveraendert)
        #expect(!BildBearbeitung(drehung: .links90).istUnveraendert)
        #expect(!BildBearbeitung(zuschnitt: CGRect(x: 0, y: 0, width: 0.5, height: 1)).istUnveraendert)
    }

    @Test func quarterTurnsMapCornersAndInvert() {
        // Turning left moves the top right corner to the top left.
        #expect(nah(Vierteldrehung.links90.gedreht(CGPoint(x: 1, y: 0)), CGPoint(x: 0, y: 0)))
        #expect(nah(Vierteldrehung.links90.gedreht(CGPoint(x: 0, y: 0)), CGPoint(x: 0, y: 1)))
        let punkt = CGPoint(x: 0.2, y: 0.7)
        for drehung in Vierteldrehung.allCases {
            #expect(nah(drehung.zurueck(drehung.gedreht(punkt)), punkt))
        }
        #expect(Vierteldrehung.links270.naechsteLinks == .null)
    }

    @Test func turningCarriesTheCropFrame() {
        var bearbeitung = BildBearbeitung(zuschnitt: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25))
        bearbeitung.dreheLinks()
        #expect(bearbeitung.drehung == .links90)
        // The top right quarter-strip ends up at the top left, on its side.
        #expect(nah(bearbeitung.zuschnitt.origin, CGPoint(x: 0, y: 0)))
        #expect(abs(bearbeitung.zuschnitt.width - 0.25) < 0.0001)
        #expect(abs(bearbeitung.zuschnitt.height - 0.5) < 0.0001)
        bearbeitung.dreheLinks()
        bearbeitung.dreheLinks()
        bearbeitung.dreheLinks()
        #expect(bearbeitung.drehung == .null)
        #expect(nah(bearbeitung.zuschnitt.origin, CGPoint(x: 0.5, y: 0)))
    }

    @Test func geometryKeepsALayerOnTheSameContent() {
        let quelle = CGSize(width: 400, height: 200)
        let punkt = CGPoint(x: 0.75, y: 0.5)
        // Uncropped at half size.
        let ganz = BildGeometrie(quellgroesse: quelle, drehung: .null, zuschnitt: BildBearbeitung.einheit,
                                 zielgroesse: CGSize(width: 200, height: 100))
        #expect(nah(ganz.ziel(punkt), CGPoint(x: 150, y: 50)))
        // Cropped to the right half: the same content now sits in the middle of the target.
        let rechts = BildGeometrie(quellgroesse: quelle, drehung: .null,
                                   zuschnitt: CGRect(x: 0.5, y: 0, width: 0.5, height: 1),
                                   zielgroesse: CGSize(width: 200, height: 200))
        #expect(nah(rechts.ziel(punkt), CGPoint(x: 100, y: 100)))
        // Turned left: 400×200 becomes 200×400, the point right of the centre moves above it.
        let gedreht = BildGeometrie(quellgroesse: quelle, drehung: .links90, zuschnitt: BildBearbeitung.einheit,
                                    zielgroesse: CGSize(width: 200, height: 400))
        #expect(nah(gedreht.ziel(punkt), CGPoint(x: 100, y: 100)))
        for geometrie in [ganz, rechts, gedreht] {
            #expect(nah(geometrie.normiert(geometrie.ziel(punkt)), punkt))
        }
    }

    @Test func aspectFramesAreCentredAndMaximal() {
        let quer = CGSize(width: 4000, height: 3000)
        let quadrat = BildBearbeitung.zuschnitt(seitenverhaeltnis: 1, in: quer)
        #expect(abs(quadrat.width - 0.75) < 0.0001 && abs(quadrat.height - 1) < 0.0001)
        #expect(abs(quadrat.minX - 0.125) < 0.0001)
        let breit = BildBearbeitung.zuschnitt(seitenverhaeltnis: 16.0 / 9.0, in: quer)
        #expect(abs(breit.width - 1) < 0.0001 && abs(breit.height - 0.75) < 0.0001)
        let begrenzt = BildBearbeitung.begrenzt(CGRect(x: -0.2, y: 0.9, width: 0.01, height: 0.5))
        #expect(begrenzt.minX == 0 && begrenzt.maxY <= 1.0001 && begrenzt.width >= 0.05)
    }

    @Test func layerOrderAndRemoval() {
        let eins = strich(0.1), zwei = strich(0.2), drei = strich(0.3)
        var bearbeitung = BildBearbeitung(ebenen: [eins, zwei, drei])
        bearbeitung.nachVorn(eins.id)
        #expect(bearbeitung.ebenen.map(\.id) == [zwei.id, drei.id, eins.id])
        bearbeitung.nachHinten(eins.id)
        #expect(bearbeitung.ebenen.map(\.id) == [eins.id, zwei.id, drei.id])
        bearbeitung.entferne(zwei.id)
        #expect(bearbeitung.ebenen.map(\.id) == [eins.id, drei.id])
    }

    @Test func hitTestFindsTheTopmostTextAndRespectsItsAngle() {
        let quelle = CGSize(width: 1000, height: 1000)
        let unten = TextEbene(inhalt: "Hallo Welt", mitte: CGPoint(x: 0.5, y: 0.5), hoehe: 0.1)
        let oben = TextEbene(inhalt: "😀", mitte: CGPoint(x: 0.5, y: 0.5), hoehe: 0.1)
        let bearbeitung = BildBearbeitung(ebenen: [.text(unten), strich(), .emoji(oben)])
        #expect(bearbeitung.ebene(bei: CGPoint(x: 0.5, y: 0.5), quellgroesse: quelle)?.id == oben.id)
        #expect(bearbeitung.ebene(bei: CGPoint(x: 0.05, y: 0.05), quellgroesse: quelle) == nil)
        // A wide text turned upright is hit above its centre, not beside it.
        let breite = TextMass.groesse(unten, quellgroesse: quelle).width
        var hochkant = unten
        hochkant.winkel = .pi / 2
        let daneben = CGPoint(x: 0.5 + (breite * 0.45) / 1000, y: 0.5)
        let darueber = CGPoint(x: 0.5, y: 0.5 - (breite * 0.45) / 1000)
        #expect(TextMass.enthaelt(unten, punkt: daneben, quellgroesse: quelle))
        #expect(!TextMass.enthaelt(hochkant, punkt: daneben, quellgroesse: quelle))
        #expect(TextMass.enthaelt(hochkant, punkt: darueber, quellgroesse: quelle))
    }

    @Test func descriptionCountsLayers() {
        #expect(BildBearbeitung().beschreibung == "Bild, unverändert")
        let bearbeitung = BildBearbeitung(ebenen: [strich(), strich(), .text(TextEbene(inhalt: "a")),
                                                   .emoji(TextEbene(inhalt: "😀"))])
        #expect(bearbeitung.beschreibung == "Bild mit 2 Zeichnungen, 1 Text, 1 Emoji")
    }

    @Test func strokePathHandlesTapsAndDropsNearPoints() {
        #expect(StrichPfad.pfad([]).isEmpty)
        #expect(!StrichPfad.pfad([CGPoint(x: 5, y: 5)]).isEmpty)
        let dicht = StrichPfad.pfad([CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 10, y: 0)])
        #expect(dicht.boundingBoxOfPath.width == 10)
        let kurve = StrichPfad.pfad([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 0),
                                     CGPoint(x: 30, y: 10)])
        #expect(kurve.currentPoint == CGPoint(x: 30, y: 10))
    }
}

@Suite struct BildVerlaufTests {
    private func mit(_ anzahl: Int) -> BildBearbeitung {
        BildBearbeitung(ebenen: (0..<anzahl).map { index in
            .strich(Strich(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index)) ?? UUID(),
                           farbe: .rot, staerke: 0.01, punkte: [CGPoint(x: 0.5, y: 0.5)]))
        })
    }

    @Test func undoAndRedoWalkTheStates() {
        var verlauf = BildVerlauf()
        #expect(!verlauf.kannRueckgaengig && !verlauf.kannWiederholen)
        verlauf.ausfuehren(mit(1))
        verlauf.ausfuehren(mit(2))
        verlauf.rueckgaengig()
        #expect(verlauf.stand == mit(1))
        #expect(verlauf.kannWiederholen)
        verlauf.wiederholen()
        #expect(verlauf.stand == mit(2))
        verlauf.rueckgaengig()
        verlauf.rueckgaengig()
        #expect(verlauf.stand.istUnveraendert && !verlauf.kannRueckgaengig)
        verlauf.rueckgaengig()
        #expect(verlauf.stand.istUnveraendert)
    }

    /// „Fertig“ without a change writes nothing; taking every edit back leads to the original file again.
    @Test func doneWithoutAChangeWritesNoCopy() {
        #expect(BildBearbeitung().ausgang(seit: BildBearbeitung()) == .unveraendert)
        #expect(mit(2).ausgang(seit: mit(2)) == .unveraendert)
        #expect(BildBearbeitung().ausgang(seit: mit(2)) == .original)
        #expect(mit(1).ausgang(seit: BildBearbeitung()) == .export)
        #expect(mit(3).ausgang(seit: mit(2)) == .export)
    }

    @Test func aNewMoveDropsTheRedoBranch() {
        var verlauf = BildVerlauf()
        verlauf.ausfuehren(mit(1))
        verlauf.rueckgaengig()
        verlauf.ausfuehren(mit(3))
        #expect(!verlauf.kannWiederholen)
        #expect(verlauf.stand == mit(3))
    }

    @Test func anUnchangedStateIsNoStep() {
        var verlauf = BildVerlauf()
        verlauf.ausfuehren(mit(1))
        verlauf.ausfuehren(mit(1))
        verlauf.rueckgaengig()
        #expect(!verlauf.kannRueckgaengig)
    }

    @Test func theOldestStepsFallAwayAtTheLimit() {
        var verlauf = BildVerlauf()
        for anzahl in 1...(BildVerlauf.grenze + 20) { verlauf.ausfuehren(mit(anzahl)) }
        var schritte = 0
        while verlauf.kannRueckgaengig {
            verlauf.rueckgaengig()
            schritte += 1
        }
        #expect(schritte == BildVerlauf.grenze)
        #expect(verlauf.stand == mit(20))
    }
}
