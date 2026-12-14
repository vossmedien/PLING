import CoreGraphics
import MNCore
import Testing
@testable import MNMatrix

/// The rail's vertical raster: between every two elements that follow each other the visible gap is the same, and
/// an open folder's frame keeps one margin above its head and below its last member. Measured as numbers, so the
/// check holds without a window (user findings 4.11.2026, folder view, and 10.11.2026, #43).
@Suite struct RailRasterTests {
    typealias Zeile = RailRaster.Zeile

    /// Service, closed folder, open folder with two services, service, open folder with one service, service.
    private let leiste: [Zeile] = [
        .eintrag(), .eintrag(),
        .ordnerKopf(letzte: false), .mitglied(letzte: false), .mitglied(letzte: true),
        .eintrag(),
        .ordnerKopf(letzte: false), .mitglied(letzte: true),
        .eintrag(),
    ]

    /// Where a row's picture starts and where its caption ends, in the stack.
    private func sichtbar(_ index: Int, in zeilen: [Zeile]) -> (oben: CGFloat, unten: CGFloat) {
        let zeile = zeilen[index]
        let oben = RailRaster.oberkanten(zeilen)[index] + RailRaster.randOben(zeile)
        return (oben, oben + RailRaster.bild(zeile) + RailRaster.beschriftungszeile(zeile))
    }

    @Test func eineZeileUndIhrAbstandErgebenDenSchritt() {
        #expect(RailRaster.zeilenhoehe == 58)
        #expect(RailRaster.abstand == 10)
        #expect(RailRaster.schritt == RailRaster.zeilenhoehe + RailRaster.abstand)
        #expect(RailRaster.hoehe(.eintrag()) == RailRaster.zeilenhoehe)
        #expect(RailRaster.kachel + RailRaster.bildabstand + RailRaster.beschriftung == RailRaster.zeilenhoehe)
    }

    @Test func zwischenZweiElementenImSelbenRahmenStehtImmerDerselbeAbstand() {
        // Service to service, service to closed folder, name to first member, member to member: caption to picture.
        for (davor, danach) in [(0, 1), (2, 3), (3, 4), (6, 7)] {
            let luecke = sichtbar(danach, in: leiste).oben - sichtbar(davor, in: leiste).unten
            #expect(luecke == RailRaster.abstand, "Zeile \(davor) zu Zeile \(danach)")
        }
    }

    @Test func derRahmenStehtZuSeinenNachbarnImSelbenAbstandUndHatObenUndUntenDenselbenRand() {
        let oben = RailRaster.oberkanten(leiste)
        for (kopf, letzte) in [(2, 4), (6, 7)] {
            let rahmenOben = oben[kopf]
            let rahmenUnten = oben[letzte] + RailRaster.hoehe(leiste[letzte])
            // Entry to frame and frame to entry: the gap between two services.
            #expect(rahmenOben - sichtbar(kopf - 1, in: leiste).unten == RailRaster.ordnerAussenabstand)
            #expect(sichtbar(letzte + 1, in: leiste).oben - rahmenUnten == RailRaster.ordnerAussenabstand)
            #expect(RailRaster.ordnerAussenabstand == RailRaster.abstand)
            // Inside: the cap stands as far below the frame's top as the last caption above its lower edge.
            #expect(sichtbar(kopf, in: leiste).oben - rahmenOben == RailRaster.ordnerInnenabstand)
            #expect(rahmenUnten - sichtbar(letzte, in: leiste).unten == RailRaster.ordnerInnenabstand)
            #expect(rahmenUnten - rahmenOben == RailRaster.ordnerHoehe(kinder: letzte - kopf))
        }
    }

    @Test func umEinenZugeklapptenOrdnerZwischenDienstenOhneBeschriftungStehtDerselbeAbstand() {
        // Build 1582 (#43): service with a counter, closed folder (its name always shows), web service with the
        // globe, service; none of the services has a caption. The empty caption line under a service made its gap
        // 24 pt, the folder's name stood 10 pt above the next tile. The badges stay inside the tile's height, so the
        // visible edges are the rows' (`sichtbar`).
        let folge: [Zeile] = [.eintrag(beschriftet: false), .eintrag(), .eintrag(beschriftet: false),
                              .eintrag(beschriftet: false)]
        for davor in 0..<(folge.count - 1) {
            let luecke = sichtbar(davor + 1, in: folge).oben - sichtbar(davor, in: folge).unten
            #expect(luecke == RailRaster.abstand, "Zeile \(davor) zu Zeile \(davor + 1)")
        }
        #expect(RailRaster.hoehe(.eintrag(beschriftet: false)) == RailRaster.kachel)
        // The same folder open, an uncaptioned service in its middle and as its last: the gaps inside and the
        // frame's margins stay the same.
        let offen: [Zeile] = [.eintrag(beschriftet: false), .ordnerKopf(letzte: false), .mitglied(letzte: false),
                              .mitglied(letzte: false, beschriftet: false), .mitglied(letzte: true, beschriftet: false),
                              .eintrag(beschriftet: false)]
        for davor in [1, 2, 3] {
            let luecke = sichtbar(davor + 1, in: offen).oben - sichtbar(davor, in: offen).unten
            #expect(luecke == RailRaster.abstand, "offen: Zeile \(davor) zu Zeile \(davor + 1)")
        }
        let oben = RailRaster.oberkanten(offen)
        let rahmenUnten = oben[4] + RailRaster.hoehe(offen[4])
        #expect(oben[1] - sichtbar(0, in: offen).unten == RailRaster.ordnerAussenabstand)
        #expect(sichtbar(1, in: offen).oben - oben[1] == RailRaster.ordnerInnenabstand)
        #expect(rahmenUnten - sichtbar(4, in: offen).unten == RailRaster.ordnerInnenabstand)
        #expect(sichtbar(5, in: offen).oben - rahmenUnten == RailRaster.ordnerAussenabstand)
    }

    @Test func zweiOffeneOrdnerHintereinanderStehenEinenAbstandAuseinander() {
        let zeilen: [Zeile] = [.ordnerKopf(letzte: false), .mitglied(letzte: true),
                               .ordnerKopf(letzte: false), .mitglied(letzte: true)]
        let oben = RailRaster.oberkanten(zeilen)
        #expect(oben[2] - (oben[1] + RailRaster.hoehe(zeilen[1])) == RailRaster.abstand)
    }

    @Test func derInnenabstandBleibtImRahmenDesZeilenabstands() {
        // The frame's margin must not read as a missing row, and two open folders in a row must stay apart.
        #expect(RailRaster.ordnerInnenabstand <= RailRaster.abstand)
        #expect(RailRaster.ordnerInnenabstand > 0)
    }

    @Test func derOrdnerRahmenUmfasstKopfUndAlleMitglieder() {
        let kopf = RailRaster.ordnerInnenabstand + RailRaster.kappe + RailRaster.bildabstand + RailRaster.beschriftung
        let mitglied = RailOrdnerMasse.kachelMac + RailRaster.bildabstand + RailRaster.beschriftung
        for kinder in 1...5 {
            let erwartet = kopf + CGFloat(kinder) * (RailRaster.abstand + mitglied) + RailRaster.ordnerInnenabstand
            #expect(RailRaster.ordnerHoehe(kinder: kinder) == erwartet, "\(kinder) Mitglieder")
        }
        // A head without a shown member still closes with the frame's margin.
        #expect(RailRaster.ordnerHoehe(kinder: 0) == kopf + RailRaster.ordnerInnenabstand)
    }

    @Test func jedeHoeheGehoertZuGenauEinerZeile() {
        let oben = RailRaster.oberkanten(leiste)
        #expect(RailRaster.zeile(bei: -1, in: leiste) == nil)
        #expect(RailRaster.zeile(bei: RailRaster.ende(leiste), in: leiste) == nil)
        for (index, kante) in oben.enumerated() {
            #expect(RailRaster.zeile(bei: kante, in: leiste)?.index == index)
            // The gap below a row belongs to it: no strip between two rows is without a row.
            let luecke = kante + RailRaster.hoehe(leiste[index]) + RailRaster.abstand - 0.5
            #expect(RailRaster.zeile(bei: luecke, in: leiste)?.index == index)
            #expect(RailRaster.zeile(bei: kante + 7, in: leiste)?.tiefe == 7)
        }
        #expect(RailRaster.ende(leiste) == (oben.last ?? 0) + RailRaster.zeilenhoehe + RailRaster.abstand)
    }

    @Test func jedeZeileBleibtUeberDerKleinstenTrefferflaecheDesMac() {
        // The whole row is the hit area; the lower rows inside a folder must not fall under the Mac minimum of 28 pt.
        for zeile in [Zeile.eintrag(), .eintrag(beschriftet: false), .ordnerKopf(letzte: false),
                      .ordnerKopf(letzte: true), .mitglied(letzte: false), .mitglied(letzte: true),
                      .mitglied(letzte: false, beschriftet: false), .mitglied(letzte: true, beschriftet: false)] {
            #expect(RailRaster.hoehe(zeile) - RailRaster.randOben(zeile) - RailRaster.randUnten(zeile) >= 28)
            #expect(RailRaster.feld(zeile) <= RailRaster.hoehe(zeile))
        }
    }
}
