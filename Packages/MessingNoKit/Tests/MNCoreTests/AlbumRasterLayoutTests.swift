import CoreGraphics
import Testing
@testable import MNCore

/// The album grid is pure geometry: count plus bubble width in, tile frames out. Both apps draw exactly these frames,
/// so the numbers are pinned here instead of in a screenshot.
struct AlbumRasterLayoutTests {
    @Test func breiteDeckeltMacUndTelefon() {
        #expect(AlbumRasterLayout.breite(container: 900, plattform: .mac) == 540)
        // The bubble contour (2 × 3 pt) stays inside the column.
        #expect(AlbumRasterLayout.breite(container: 546, plattform: .mac) == 540)
        #expect(AlbumRasterLayout.breite(container: 400, plattform: .mac) == 394)
        // A wide sidebar at the minimum window leaves ~331 pt for the chat column.
        #expect(AlbumRasterLayout.breite(container: 331, plattform: .mac) == 325)
        #expect(AlbumRasterLayout.breite(container: 531.7, plattform: .mac) == 525)
        #expect(AlbumRasterLayout.breite(container: 390, plattform: .telefon) == 320)
        #expect(AlbumRasterLayout.breite(container: 430, plattform: .telefon) == 320)
        #expect(AlbumRasterLayout.breite(container: 300, plattform: .telefon) == 246)
        // The phone list insets its column; 82 % of the column, not of the screen.
        #expect(AlbumRasterLayout.breite(container: 366, plattform: .telefon) == 300)
    }

    @Test func blaseMitKonturPasstInDieSpalte() {
        for spalte in stride(from: 100.0, through: 900.0, by: 1) {
            for plattform in [AlbumRasterLayout.Plattform.mac, .telefon] {
                let raster = AlbumRasterLayout.breite(container: spalte, plattform: plattform)
                #expect(raster + AlbumRasterLayout.kontur <= spalte)
            }
        }
        #expect(AlbumRasterLayout.breite(container: 331, plattform: .mac) + AlbumRasterLayout.kontur == 331)
        #expect(AlbumRasterLayout.kontur == AlbumRasterLayout.rand * 2)
    }

    @Test func zweiBilderNebeneinander() {
        let layout = AlbumRasterLayout.layout(anzahl: 2, breite: 540)
        #expect(layout.sichtbar == 2)
        #expect(layout.hoehe == 121)
        #expect(layout.kacheln[0].rahmen == CGRect(x: 0, y: 0, width: 269, height: 121))
        #expect(layout.kacheln[1].rahmen == CGRect(x: 271, y: 0, width: 269, height: 121))
        #expect(layout.kacheln.allSatisfy { $0.mehr == nil })
    }

    @Test func zweiBilderTeilenUngeradeBreiteAuf() {
        let layout = AlbumRasterLayout.layout(anzahl: 2, breite: 331)
        #expect(layout.kacheln[0].rahmen == CGRect(x: 0, y: 0, width: 164, height: 74))
        #expect(layout.kacheln[1].rahmen == CGRect(x: 166, y: 0, width: 165, height: 74))
    }

    @Test func dreiBilderLinksGrossRechtsZwei() {
        let layout = AlbumRasterLayout.layout(anzahl: 3, breite: 320)
        #expect(layout.sichtbar == 3)
        #expect(layout.hoehe == 212)
        #expect(layout.kacheln[0].rahmen == CGRect(x: 0, y: 0, width: 212, height: 212))
        #expect(layout.kacheln[1].rahmen == CGRect(x: 214, y: 0, width: 106, height: 105))
        #expect(layout.kacheln[2].rahmen == CGRect(x: 214, y: 107, width: 106, height: 105))
    }

    @Test func vierBilderGrossObenDreiUnten() {
        let layout = AlbumRasterLayout.layout(anzahl: 4, breite: 540)
        #expect(layout.sichtbar == 4)
        #expect(layout.hoehe == 458)
        #expect(layout.kacheln[0].rahmen == CGRect(x: 0, y: 0, width: 540, height: 304))
        // Drei Spalten à 178, der Rest von 2 pt geht in die letzte Kachel.
        #expect(layout.kacheln[1].rahmen == CGRect(x: 0, y: 306, width: 178, height: 152))
        #expect(layout.kacheln[2].rahmen == CGRect(x: 180, y: 306, width: 178, height: 152))
        #expect(layout.kacheln[3].rahmen == CGRect(x: 360, y: 306, width: 180, height: 152))
        #expect(layout.kacheln.allSatisfy { $0.mehr == nil })
    }

    @Test func schmaleSpalteBleibtInDerFlaeche() {
        let layout = AlbumRasterLayout.layout(anzahl: 25, breite: 331)
        #expect(layout.sichtbar == 4)
        #expect(layout.hoehe == 297)
        #expect(layout.kacheln[0].rahmen == CGRect(x: 0, y: 0, width: 331, height: 186))
        #expect(layout.kacheln[1].rahmen == CGRect(x: 0, y: 188, width: 109, height: 109))
        #expect(layout.kacheln[2].rahmen == CGRect(x: 111, y: 188, width: 109, height: 109))
        #expect(layout.kacheln[3].rahmen == CGRect(x: 222, y: 188, width: 109, height: 109))
        #expect(layout.kacheln.map(\.mehr) == [nil, nil, nil, 21])
    }

    @Test func mehrAlsVierZeigtRestAufDerDrittenKachelUnten() {
        let layout = AlbumRasterLayout.layout(anzahl: 25, breite: 540)
        #expect(layout.sichtbar == 4)
        #expect(layout.kacheln.map(\.mehr) == [nil, nil, nil, 21])
        let fuenf = AlbumRasterLayout.layout(anzahl: 5, breite: 320)
        #expect(fuenf.kacheln.map(\.mehr) == [nil, nil, nil, 1])
    }

    @Test func alleKachelnSindGanzePunkteInDerFlaecheMitFuge() {
        for breite in [246.0, 300.0, 319.0, 320.0, 331.0, 400.0, 540.0] {
            for anzahl in 1 ... 30 {
                let layout = AlbumRasterLayout.layout(anzahl: anzahl, breite: breite)
                #expect(layout.sichtbar == min(anzahl, 4))
                #expect(layout.hoehe > 0)
                #expect(layout.hoehe == layout.hoehe.rounded())
                for kachel in layout.kacheln {
                    let r = kachel.rahmen
                    #expect(r.minX >= 0 && r.minY >= 0)
                    #expect(r.maxX <= breite + 0.001)
                    #expect(r.maxY <= layout.hoehe + 0.001)
                    #expect(r.width > 0 && r.height > 0)
                    // Whole points: no half pixels and no drifting seams on a 1x display.
                    #expect([r.minX, r.minY, r.width, r.height].allSatisfy { $0 == $0.rounded() })
                }
                let geordnet = layout.kacheln.map(\.rahmen).sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
                for (links, rechts) in zip(geordnet, geordnet.dropFirst())
                where abs(links.minY - rechts.minY) < 0.001 {
                    #expect(rechts.minX - links.maxX >= AlbumRasterLayout.fuge - 0.001)
                    #expect(rechts.minX == links.maxX + AlbumRasterLayout.fuge)
                }
                // The row closes exactly at the bubble width.
                if let letzte = geordnet.filter({ abs($0.maxY - layout.hoehe) < 0.001 }).max(by: { $0.maxX < $1.maxX }) {
                    #expect(letzte.maxX == layout.breite)
                }
            }
        }
    }
}
