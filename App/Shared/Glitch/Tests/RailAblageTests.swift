import MNMatrix
import XCTest

/// The rail's drop geometry: a tile's outer thirds insert before/after, only its middle third is a folder
/// target, and a drop in the caption or the gap reorders.
nonisolated final class RailAblageTests: XCTestCase {
    @MainActor private var pitch: CGFloat { RailAblage.zeilenAbstand }

    @MainActor func testKachelEinerZeileFaengtDenSenkrechtenZug() {
        // The reported gesture: drag a service straight down onto the next service, no sideways step.
        XCTAssertEqual(RailAblage.kachelIndex(y: 0.5, zeilen: 3), 0)
        XCTAssertEqual(RailAblage.kachelIndex(y: pitch + 1, zeilen: 3), 1)
        XCTAssertEqual(RailAblage.kachelIndex(y: 2 * pitch + Theme.tileSize / 2, zeilen: 3), 2)
    }

    @MainActor func testKachelRandIstDieSichtbareKachel() {
        XCTAssertEqual(RailAblage.kachelIndex(y: Theme.tileSize, zeilen: 1), 0)
        XCTAssertNil(RailAblage.kachelIndex(y: Theme.tileSize + 0.5, zeilen: 1), "Beschriftung ist kein Ordnerziel")
    }

    @MainActor func testBeschriftungUndAbstandSortieren() {
        XCTAssertNil(RailAblage.kachelIndex(y: Theme.tileSize + 6, zeilen: 2))
        XCTAssertNil(RailAblage.kachelIndex(y: Theme.railRowHeight + 5, zeilen: 2))
        XCTAssertNil(RailAblage.kachelIndex(y: pitch - 0.5, zeilen: 2))
    }

    @MainActor func testUnterDerLetztenZeileIstFreieFlaeche() {
        XCTAssertNil(RailAblage.kachelIndex(y: 3 * pitch, zeilen: 3), "unter den Zeilen: Ordner verlassen")
        XCTAssertNil(RailAblage.kachelIndex(y: 3 * pitch + 40, zeilen: 3))
    }

    @MainActor func testOberhalbUndOhneZeilenGibtEsKeinZiel() {
        XCTAssertNil(RailAblage.kachelIndex(y: -1, zeilen: 3))
        XCTAssertNil(RailAblage.kachelIndex(y: 10, zeilen: 0))
    }

    @MainActor func testPitchIstZeilePlusAbstand() {
        XCTAssertEqual(pitch, Theme.railRowHeight + RailAblage.abstand)
        XCTAssertLessThan(Theme.tileSize, Theme.railRowHeight, "die Beschriftung liegt unter der Kachel")
    }

    // MARK: - Drittel der Zielkachel

    @MainActor func testOberesUndUnteresDrittelSortierenNur() {
        let drittel = Theme.tileSize / 3
        XCTAssertEqual(RailAblage.zone(y: 0.5, zeilen: 2), .davor)
        XCTAssertEqual(RailAblage.zone(y: drittel - 0.5, zeilen: 2), .davor)
        XCTAssertEqual(RailAblage.zone(y: drittel + 0.5, zeilen: 2), .ordner)
        XCTAssertEqual(RailAblage.zone(y: 2 * drittel + 0.5, zeilen: 2), .danach)
        XCTAssertEqual(RailAblage.zone(y: Theme.tileSize - 0.5, zeilen: 2), .danach)
    }

    @MainActor func testNurDieMitteDerZweitenZeileIstOrdnerziel() {
        let drittel = Theme.tileSize / 3
        XCTAssertEqual(RailAblage.zone(y: pitch + drittel + 0.5, zeilen: 3), .ordner)
        XCTAssertEqual(RailAblage.zone(y: pitch + 0.5, zeilen: 3), .davor)
        XCTAssertEqual(RailAblage.zone(y: pitch + Theme.tileSize - 0.5, zeilen: 3), .danach)
    }

    @MainActor func testBeschriftungIstKeinDrittel() {
        XCTAssertNil(RailAblage.zone(y: Theme.tileSize + 1, zeilen: 2))
        XCTAssertNil(RailAblage.zone(y: pitch - 1, zeilen: 2))
    }

    // MARK: - Ordner verlassen

    @MainActor func testLueckeZwischenGeschwisternBehaeltDasKindImOrdner() {
        // Vier Zeilen: Kopf, zwei Kinder, ein Dienst. Die Lücke zwischen den Kindern ist kein „draußen“.
        XCTAssertFalse(RailAblage.verlaesstOrdner(y: 2 * pitch - 5, breite: 2, zeilen: 4))
        XCTAssertFalse(RailAblage.verlaesstOrdner(y: Theme.railRowHeight + 4, breite: 2, zeilen: 4),
                       "die Beschriftung einer Zeile hält das Kind im Ordner")
    }

    @MainActor func testUnterDerLetztenZeileUndDeutlichDanebenVerlaesstDasKindDenOrdner() {
        XCTAssertTrue(RailAblage.verlaesstOrdner(y: 4 * pitch, breite: 0, zeilen: 4))
        XCTAssertTrue(RailAblage.verlaesstOrdner(y: 2 * pitch + 20, breite: RailAblage.aussenAbstand + 1, zeilen: 4))
        XCTAssertTrue(RailAblage.verlaesstOrdner(y: Theme.railRowHeight + 4, breite: RailAblage.aussenAbstand + 1, zeilen: 4))
        XCTAssertTrue(RailAblage.verlaesstOrdner(y: -1, breite: 0, zeilen: 4))
    }

    // MARK: - Gezeigtes Ziel über die ganze Zeile (#43)

    private static let familie = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000C1")!
    private static let arbeit = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000C2")!

    /// Die Leiste des Labors: ein Dienst, ein zugeklappter Ordner, ein offener mit drei Diensten, ein Dienst.
    @MainActor private var leiste: [RailAblage.Art] {
        [.dienst(), .ordner(Self.familie, offen: false), .ordner(Self.arbeit, offen: true),
         .kind(Self.arbeit, index: 0), .kind(Self.arbeit, index: 1), .kind(Self.arbeit, index: 2), .dienst()]
    }

    /// `tiefe` Punkt unter der Oberkante von `zeile` in der Leiste des Labors. Die Zeilen im offenen Ordner sind
    /// niedriger als die eines Dienstes, also zählt die Oberkante aus den Höhen; bis zum Kopf (Zeile 2) stehen nur
    /// Dienstzeilen darüber, dort gilt derselbe Wert für eine Leiste aus lauter Diensten.
    @MainActor private func y(_ zeile: Int, _ tiefe: CGFloat) -> CGFloat {
        let oben = RailAblage.oberkanten(leiste)
        return (zeile < oben.count ? oben[zeile] : RailRaster.ende(RailAblage.raster(leiste))) + tiefe
    }

    @MainActor func testJedeHoeheEinerZeileHatEineStelle() {
        XCTAssertNil(RailAblage.stelle(y: -1, zeilen: 3))
        XCTAssertNil(RailAblage.stelle(y: 3 * pitch, zeilen: 3))
        XCTAssertEqual(RailAblage.stelle(y: 4, zeilen: 3), RailAblage.Stelle(zeile: 0, bereich: .oben, obereHaelfte: true))
        XCTAssertEqual(RailAblage.stelle(y: y(1, 20), zeilen: 3), RailAblage.Stelle(zeile: 1, bereich: .mitte, obereHaelfte: true))
        XCTAssertEqual(RailAblage.stelle(y: y(1, 24), zeilen: 3), RailAblage.Stelle(zeile: 1, bereich: .mitte, obereHaelfte: false))
        XCTAssertEqual(RailAblage.stelle(y: y(1, 40), zeilen: 3), RailAblage.Stelle(zeile: 1, bereich: .unten, obereHaelfte: false))
        // Beschriftung und Lücke gehören zur Zeile darüber: kein Streifen zwischen zwei Kacheln ist ohne Ziel.
        XCTAssertEqual(RailAblage.stelle(y: y(1, Theme.tileSize + 6), zeilen: 3)?.bereich, .darunter)
        XCTAssertEqual(RailAblage.stelle(y: y(2, 0) - 0.5, zeilen: 3), RailAblage.Stelle(zeile: 1, bereich: .darunter, obereHaelfte: false))
    }

    @MainActor func testImOrdnerSortierenTrifftJedeStelleUndFuehrtNieHinaus() {
        // Das dritte Kind (Zeile 5) wird gezogen.
        let quelle = RailAblage.Quelle.dienst(zeile: 5, ordner: Self.arbeit)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: leiste, quelle: quelle) }
        XCTAssertEqual(ziel(y(3, 5)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 3, unten: false))
        XCTAssertEqual(ziel(y(3, 30)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 3, unten: true))
        XCTAssertEqual(ziel(y(3, Theme.tileSize + 6)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 3, unten: true),
                       "die Beschriftung gehört zur Stelle unter der Kachel")
        XCTAssertEqual(ziel(y(4, 0) - 1), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 3, unten: true),
                       "die Lücke zwischen zwei Geschwistern ist dieselbe Stelle")
        XCTAssertEqual(ziel(y(4, 10)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 4, unten: false))
        XCTAssertEqual(ziel(y(4, 40)), .einfuegen(ordner: Self.arbeit, index: 2, zeile: 4, unten: true))
        // Der eigene Kopf ist die erste Stelle des Ordners, auch an seiner Oberkante.
        XCTAssertEqual(ziel(y(2, 2)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 2, unten: true))
        XCTAssertEqual(ziel(y(2, 22)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 2, unten: true))
        XCTAssertNil(ziel(y(5, 22)), "die eigene Zeile ist kein Ziel")
        // Kein Punkt innerhalb der Ordnerzeilen führt hinaus oder faltet.
        for hoehe in stride(from: y(2, 0), to: y(6, 0), by: 1) {
            switch ziel(hoehe) {
            case nil:
                XCTAssertEqual(RailAblage.stelle(y: hoehe, zeilen: leiste)?.zeile, 5,
                               "nur die eigene Zeile bleibt ohne Ziel (y=\(hoehe))")
            case .einfuegen(let ordner, let index, _, _):
                XCTAssertEqual(ordner, Self.arbeit)
                XCTAssertTrue((0...3).contains(index))
            default:
                XCTFail("y=\(hoehe) verlässt den Ordner")
            }
        }
    }

    @MainActor func testEinDienstVonAussenLandetZwischenZweiKachelnDesOffenenOrdners() {
        let quelle = RailAblage.Quelle.dienst(zeile: 0, ordner: nil)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: leiste, quelle: quelle) }
        XCTAssertEqual(ziel(y(3, 5)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 3, unten: false))
        // Zwischen der ersten und der zweiten Kachel: von oben wie von unten dieselbe Stelle 1.
        XCTAssertEqual(ziel(y(3, 30)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 3, unten: true))
        XCTAssertEqual(ziel(y(4, 0) - 5), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 3, unten: true))
        XCTAssertEqual(ziel(y(4, 5)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 4, unten: false))
        XCTAssertEqual(ziel(y(5, 10)), .einfuegen(ordner: Self.arbeit, index: 2, zeile: 5, unten: false))
        XCTAssertEqual(ziel(y(5, 40)), .einfuegen(ordner: Self.arbeit, index: 3, zeile: 5, unten: true), "ans Ende")
        XCTAssertEqual(ziel(y(2, Theme.tileSize + 6)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 2, unten: true),
                       "unter dem offenen Kopf liegt die Stelle vor dem ersten Dienst")
        // Ein Dienst aus einem anderen Ordner wird wie einer von außen einsortiert.
        let fremd = RailAblage.Quelle.dienst(zeile: 0, ordner: Self.familie)
        XCTAssertEqual(RailAblage.ziel(y: y(4, 5), zeilen: leiste, quelle: fremd),
                       .einfuegen(ordner: Self.arbeit, index: 1, zeile: 4, unten: false))
    }

    @MainActor func testEinVorhandenerOrdnerIstOhneZielenDasZiel() {
        let quelle = RailAblage.Quelle.dienst(zeile: 0, ordner: nil)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: leiste, quelle: quelle) }
        // Zugeklappt: Kachelmitte und unteres Drittel nehmen den Dienst auf, ohne Verweildauer.
        for tiefe in [CGFloat(16), 22, 30, 43] {
            XCTAssertEqual(ziel(y(1, tiefe)), .ordner(zeile: 1), "Tiefe \(tiefe)")
        }
        // Der offene Kopf ist niedriger (Rand, Kappe, Name): Kappe und Name nehmen den Dienst auf.
        for tiefe in [CGFloat(16), 22, 30, 41] {
            XCTAssertEqual(ziel(y(2, tiefe)), .ordner(zeile: 2), "offener Kopf, Tiefe \(tiefe)")
        }
        XCTAssertEqual(ziel(y(2, 43)), .einfuegen(ordner: Self.arbeit, index: 0, zeile: 2, unten: true),
                       "unter dem Namen liegt die Stelle vor dem ersten Dienst")
        // Die Oberkante bleibt der Platz vor dem Ordner, der Streifen unter dem zugeklappten der Platz danach.
        XCTAssertEqual(ziel(y(1, 5)), .linie(zeile: 1, unten: false))
        XCTAssertEqual(ziel(y(1, Theme.tileSize + 6)), .linie(zeile: 1, unten: true))
        XCTAssertEqual(ziel(y(2, 5)), .linie(zeile: 2, unten: false))
    }

    @MainActor func testZeilenImOffenenOrdnerSindSoHochWieIhrInhalt() {
        // Dienst, zugeklappter Ordner, Kopf, drei Dienste (der letzte mit dem Rand des Rahmens), Dienst.
        XCTAssertEqual(RailAblage.raster(leiste), [.eintrag(), .eintrag(), .ordnerKopf(letzte: false), .mitglied(letzte: false),
                                                   .mitglied(letzte: false), .mitglied(letzte: true), .eintrag()])
        XCTAssertEqual(RailAblage.oberkanten(leiste), [0, 68, 136, 188, 244, 300, 366])
        // Ein Kopf ohne gezeigten Dienst schließt selbst mit dem Rand des Rahmens.
        XCTAssertEqual(RailAblage.raster([.ordner(Self.arbeit, offen: true), .dienst()]), [.ordnerKopf(letzte: true), .eintrag()])
        XCTAssertEqual(RailAblage.raster([.ordner(Self.arbeit, offen: true), .kind(Self.familie, index: 0)]),
                       [.ordnerKopf(letzte: true), .mitglied(letzte: true)])
    }

    @MainActor func testDienstOhneBeschriftungEndetMitSeinerKachel() {
        // Build 1582 (#43): Dienst mit Zähler, zugeklappter Ordner, Webdienst mit Globus, Dienst, alle ohne
        // Beschriftung bis auf den Ordnernamen. Die Lücke darunter ist der Platz hinter der Zeile, nicht ihre Kachel.
        let zeilen: [RailAblage.Art] = [.dienst(beschriftet: false), .ordner(Self.familie, offen: false),
                                        .dienst(beschriftet: false), .dienst(beschriftet: false)]
        XCTAssertEqual(RailAblage.raster(zeilen), [.eintrag(beschriftet: false), .eintrag(), .eintrag(beschriftet: false),
                                                   .eintrag(beschriftet: false)])
        XCTAssertEqual(RailAblage.oberkanten(zeilen), [0, 54, 122, 176])
        let quelle = RailAblage.Quelle.dienst(zeile: 3, ordner: nil)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: zeilen, quelle: quelle) }
        XCTAssertEqual(ziel(Theme.tileSize + 5), .linie(zeile: 0, unten: true))
        XCTAssertEqual(ziel(54 + 5), .linie(zeile: 1, unten: false))
        // Ein Mitglied ohne Beschriftung schließt den Rahmen direkt unter seinem Bild.
        XCTAssertEqual(RailAblage.raster([.ordner(Self.arbeit, offen: true), .kind(Self.arbeit, index: 0, beschriftet: false)]),
                       [.ordnerKopf(letzte: false), .mitglied(letzte: true, beschriftet: false)])
    }

    @MainActor func testBildEinesDienstesImOrdnerTeiltVorUndNachUndSeinRandGehoertZumEnde() {
        let quelle = RailAblage.Quelle.dienst(zeile: 0, ordner: nil)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: leiste, quelle: quelle) }
        // Das Bild ist 32 pt hoch: die obere Hälfte fügt davor ein, alles darunter danach.
        XCTAssertEqual(ziel(y(4, 15)), .einfuegen(ordner: Self.arbeit, index: 1, zeile: 4, unten: false))
        XCTAssertEqual(ziel(y(4, 17)), .einfuegen(ordner: Self.arbeit, index: 2, zeile: 4, unten: true))
        // Unter der letzten Beschriftung liegen der Rand des Rahmens und die Lücke: beides ist das Ende des Ordners.
        XCTAssertEqual(ziel(y(5, 50)), .einfuegen(ordner: Self.arbeit, index: 3, zeile: 5, unten: true))
        XCTAssertEqual(ziel(y(6, 0) - 1), .einfuegen(ordner: Self.arbeit, index: 3, zeile: 5, unten: true))
        XCTAssertEqual(ziel(y(6, 5)), .linie(zeile: 6, unten: false), "die nächste Kachel ist der Platz hinter dem Ordner")
    }

    @MainActor func testDienstAufDienstFaltetNurInDerMitteUndBehaeltDieGezeigteLinie() {
        let zeilen: [RailAblage.Art] = [.dienst(), .dienst(), .dienst()]
        let quelle = RailAblage.Quelle.dienst(zeile: 2, ordner: nil)
        func ziel(_ hoehe: CGFloat, _ bisher: RailAblage.Ziel? = nil) -> RailAblage.Ziel? {
            RailAblage.ziel(y: hoehe, zeilen: zeilen, quelle: quelle, bisher: bisher)
        }
        XCTAssertEqual(ziel(y(1, 5)), .linie(zeile: 1, unten: false))
        XCTAssertEqual(ziel(y(1, 40)), .linie(zeile: 1, unten: true))
        XCTAssertEqual(ziel(y(1, Theme.tileSize + 6)), .linie(zeile: 1, unten: true))
        XCTAssertEqual(ziel(y(2, 0) - 1), .linie(zeile: 1, unten: true))
        // Die Mitte ist der einzige Ort für einen neuen Ordner; ohne Vorgeschichte zeigt sie die nähere Kante.
        XCTAssertEqual(ziel(y(1, 18)), .falten(zeile: 1, unten: false))
        XCTAssertEqual(ziel(y(1, 26)), .falten(zeile: 1, unten: true))
        // Gezeigt = getan: ein kurzer Zug durch die Mitte behält die Linie, die zuletzt zu sehen war.
        XCTAssertEqual(ziel(y(1, 26), .linie(zeile: 1, unten: false)), .falten(zeile: 1, unten: false))
        XCTAssertEqual(ziel(y(1, 18), .linie(zeile: 1, unten: true)), .falten(zeile: 1, unten: true))
        XCTAssertEqual(ziel(y(1, 18), .falten(zeile: 1, unten: true)), .falten(zeile: 1, unten: true))
        // Die Unterkante der Zeile darüber ist dieselbe Stelle wie die eigene Oberkante.
        XCTAssertEqual(ziel(y(1, 26), .linie(zeile: 0, unten: true)), .falten(zeile: 1, unten: false))
        XCTAssertNil(ziel(y(2, 20)), "die eigene Zeile ist kein Ziel")
    }

    @MainActor func testEinOrdnerLandetNieInEinemAnderenOrdner() {
        // Der zugeklappte Ordner (Zeile 1) wird gezogen.
        let quelle = RailAblage.Quelle.ordner(zeile: 1)
        func ziel(_ hoehe: CGFloat) -> RailAblage.Ziel? { RailAblage.ziel(y: hoehe, zeilen: leiste, quelle: quelle) }
        XCTAssertEqual(ziel(y(0, 10)), .linie(zeile: 0, unten: false))
        XCTAssertEqual(ziel(y(0, 30)), .linie(zeile: 0, unten: true))
        XCTAssertEqual(ziel(y(2, 5)), .linie(zeile: 2, unten: false))
        // Unter dem Kopf und über jedem Kind des offenen Ordners: hinter den ganzen Block.
        XCTAssertEqual(ziel(y(2, 30)), .linie(zeile: 5, unten: true))
        XCTAssertEqual(ziel(y(3, 5)), .linie(zeile: 5, unten: true))
        XCTAssertEqual(ziel(y(4, 22)), .linie(zeile: 5, unten: true))
        XCTAssertNil(ziel(y(1, 22)))
        XCTAssertEqual(RailAblage.blockEnde(von: 1, in: leiste), 1)
        XCTAssertEqual(RailAblage.blockEnde(von: 2, in: leiste), 5)
        XCTAssertEqual(RailAblage.blockEnde(von: 0, in: leiste), 0)
    }
}
