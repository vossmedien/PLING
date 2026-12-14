import QuartzCore
import XCTest

/// The Pling mark must be the template's, cell for cell: the four stills, the keyframes and the 3 s throttle.
nonisolated final class PlingMarkTests: XCTestCase {
    /// Cell count of each still in `pling-design/Pling.dc.html`.
    func testZellzahlJeEinzelbild() {
        XCTAssertEqual(PlingBild.ruheA.zellen.count, 42, "Ruhe A: 28 Körper + 7 Klappe + 4 Cyan-Spur + 3 Magenta-Spur")
        XCTAssertEqual(PlingBild.ruheB.zellen.count, 42, "Ruhe B: dasselbe Bild, nur verschoben")
        XCTAssertEqual(PlingBild.klappeAuf.zellen.count, 46, "Klappe auf: 28 + 7 offene Klappe + 5 Briefstreifen + 4 Spur + 2 Funken")
        XCTAssertEqual(PlingBild.plingFunken.zellen.count, 47, "Pling-Funken: 28 + 7 + 5 + 3 Spur + 4 Funken")
        XCTAssertEqual(PlingBild.koerper.count, 28)
        XCTAssertEqual(PlingBild.klappeZu.count, 7)
        XCTAssertEqual(PlingBild.klappeOffen.count, 7)
    }

    func testPixelpfadeDerVorlage() {
        // Envelope corner cells and the one-cell border.
        XCTAssertTrue(PlingBild.koerper.contains { $0 == (0, 0) })
        XCTAssertTrue(PlingBild.koerper.contains { $0 == (8, 6) })
        XCTAssertFalse(PlingBild.koerper.contains { $0 == (4, 3) }, "Der Körper ist nur der Rand")
        // Closed flap: the template's five paths.
        XCTAssertEqual(Set(PlingBild.klappeZu.map { "\($0.0),\($0.1)" }),
                       Set(["1,1", "7,1", "2,2", "6,2", "3,3", "4,3", "5,3"]))
        // Open flap sits one to three cells above the top edge and carries the cyan letter strip.
        XCTAssertEqual(Set(PlingBild.klappeOffen.map { "\($0.0),\($0.1)" }),
                       Set(["1,-1", "7,-1", "2,-2", "6,-2", "3,-3", "4,-3", "5,-3"]))
        XCTAssertEqual(PlingBild.briefstreifen.map { $0.0 }, [2, 3, 4, 5, 6])
        XCTAssertEqual(PlingBild.briefstreifen.map { $0.1 }, [1, 1, 1, 1, 1])
        // The two trail strips of the template's stills.
        XCTAssertEqual(Set(PlingBild.spurCyan.map { "\($0.0),\($0.1)" }), Set(["-5,2", "-4,2", "-3,2", "-2,2"]))
        XCTAssertEqual(Set(PlingBild.spurMagenta.map { "\($0.0),\($0.1)" }), Set(["-4,4", "-3,4", "-2,4"]))
        // The sparks: two magenta pixels, then three cyan and one magenta.
        XCTAssertEqual(Set(PlingBild.funke1.map { "\($0.0),\($0.1)" }), Set(["10,-3", "12,-1"]))
        XCTAssertEqual(Set(PlingBild.funke2Cyan.map { "\($0.0),\($0.1)" }), Set(["11,-5", "13,-3", "10,-1"]))
        XCTAssertEqual(Set(PlingBild.funke2Magenta.map { "\($0.0),\($0.1)" }), Set(["12,-4"]))
    }

    /// Everything stays inside the template's 20 × 14 viewBox (−6 −6 20 14).
    func testAllesImRaster() {
        for bild in PlingBild.allCases {
            for zelle in bild.zellen {
                XCTAssertTrue((-6 ..< 14).contains(zelle.x), "x \(zelle.x) in \(bild)")
                XCTAssertTrue((-6 ..< 8).contains(zelle.y), "y \(zelle.y) in \(bild)")
            }
        }
    }

    func testRuheWipptUmEinenPixelUndFlackert() {
        // Template: pl-bob .6 s, pl-trail-a/b .3 s.
        let a = PlingAblauf.rahmen(zeit: 0.0, plingSeit: nil)
        let b = PlingAblauf.rahmen(zeit: 0.3, plingSeit: nil)
        let wiederA = PlingAblauf.rahmen(zeit: 0.6, plingSeit: nil)
        XCTAssertEqual(a.bild, .ruheA)
        XCTAssertEqual(a.versatz, 0)
        XCTAssertEqual(a.spurCyan, 1)
        XCTAssertEqual(a.spurMagenta, 0.25)
        XCTAssertEqual(b.bild, .ruheB)
        XCTAssertEqual(b.versatz, -1, "Ruhe B steht einen Pixel höher")
        XCTAssertEqual(b.spurCyan, 0.25)
        XCTAssertEqual(b.spurMagenta, 1)
        XCTAssertEqual(wiederA, a)
    }

    /// The mark's rest loop counts steps instead of reading a timeline; each step shows the frame the clock shows.
    func testRuheSchrittFolgtDemTakt() {
        for schritt in 0 ..< 8 {
            let zeit = (Double(schritt) + 0.5) * PlingAblauf.ruheTakt
            XCTAssertEqual(PlingAblauf.ruhe(schritt: schritt), PlingAblauf.rahmen(zeit: zeit, plingSeit: nil), "Schritt \(schritt)")
        }
        XCTAssertEqual(PlingAblauf.ruhe(schritt: Int.max), .ruheB, "Überlauf bleibt im Wechsel")
    }

    /// The rest loop runs on the render server: two different stills, swapped every 0.3 s, forever. A discrete
    /// keyframe animation with as many key times as values is ignored by Core Animation and the mark stands still.
    @MainActor func testRuheSchleifeWechseltZweiStillsImTakt() throws {
        let stills = PlingRuheBilder(breite: 88, dunkel: true, skala: 2).zeichnen()
        XCTAssertEqual(stills.count, 2)
        let a = try XCTUnwrap(stills.first?.dataProvider?.data as Data?)
        let b = try XCTUnwrap(stills.last?.dataProvider?.data as Data?)
        XCTAssertNotEqual(a, b, "Ruhe A und B unterscheiden sich")
        let animation = PlingRuheSchleife.animation(stills)
        XCTAssertEqual(animation.keyPath, "contents")
        XCTAssertEqual(animation.calculationMode, .discrete)
        XCTAssertEqual(animation.values?.count, 2)
        XCTAssertEqual(animation.keyTimes?.map(\.doubleValue), [0, 0.5, 1])
        XCTAssertEqual(animation.duration, PlingAblauf.ruheTakt * 2, accuracy: 0.0001)
        XCTAssertEqual(animation.repeatCount, .infinity)
        XCTAssertFalse(animation.isRemovedOnCompletion)
    }

    /// The one-shot pling runs on the render server as well: discrete keys over 2.4 s, one more key time than values,
    /// removed when done so the rest loop shows again. The flap and the second spark must be among its frames.
    @MainActor func testPlingLaeuftAlsEinmaligeKeyframeAnimation() throws {
        let animation = try XCTUnwrap(PlingRuheSchleife.plingAnimation(PlingRuheBilder(breite: 88, dunkel: true, skala: 2)))
        XCTAssertEqual(animation.keyPath, "contents")
        XCTAssertEqual(animation.calculationMode, .discrete)
        let werte = try XCTUnwrap(animation.values)
        let zeiten = try XCTUnwrap(animation.keyTimes?.map(\.doubleValue))
        XCTAssertEqual(zeiten.count, werte.count + 1)
        XCTAssertEqual(zeiten.first, 0)
        XCTAssertEqual(zeiten.last, 1)
        XCTAssertEqual(zeiten, zeiten.sorted())
        XCTAssertGreaterThan(werte.count, 4, "Ruhe, Klappe, Funken und wieder Ruhe")
        XCTAssertLessThan(werte.count, 40, "Gleiche Nachbarbilder sind ein Schlüssel, kein Bild je 24 ms")
        XCTAssertEqual(animation.duration, PlingAblauf.dauer, accuracy: 0.0001)
        XCTAssertTrue(animation.isRemovedOnCompletion)
    }

    func testSchluesselbilderDesPlings() {
        // 2.4 s run: closed until 62 %, open flap 62–90 %, spark 1 64–72 %, spark 2 72–84 %.
        // The rest frame follows the 0.3 s bob, so the expectation is that frame and not a fixed still.
        let ruhe = PlingAblauf.rahmen(zeit: 1.0, plingSeit: nil)
        let zu = PlingAblauf.rahmen(zeit: 1.0, plingSeit: 1.0 * PlingAblauf.dauer * 0.5)
        XCTAssertEqual(zu.bild, ruhe.bild, "Vor 62 % steht der Umschlag zu")

        let kurzOffen = PlingAblauf.rahmen(zeit: 1.0, plingSeit: PlingAblauf.dauer * 0.63)
        XCTAssertEqual(kurzOffen.bild, .klappeAuf)
        XCTAssertTrue(kurzOffen.ohneFunken, "Zwischen 62 und 64 % ist die Klappe offen, noch kein Funke")

        let funke1 = PlingAblauf.rahmen(zeit: 1.0, plingSeit: PlingAblauf.dauer * 0.68)
        XCTAssertEqual(funke1.bild, .klappeAuf)
        XCTAssertFalse(funke1.ohneFunken)
        XCTAssertTrue(funke1.zellen.contains { $0.x == 10 && $0.y == -3 })

        let funke2 = PlingAblauf.rahmen(zeit: 1.0, plingSeit: PlingAblauf.dauer * 0.78)
        XCTAssertEqual(funke2.bild, .plingFunken)
        XCTAssertTrue(funke2.zellen.contains { $0.x == 13 && $0.y == -3 })

        let wiederZu = PlingAblauf.rahmen(zeit: 1.0, plingSeit: PlingAblauf.dauer * 0.95)
        XCTAssertEqual(wiederZu.bild, ruhe.bild, "Ab 90 % liegt die Klappe wieder zu")
        let vorbei = PlingAblauf.rahmen(zeit: 1.0, plingSeit: PlingAblauf.dauer + 0.1)
        XCTAssertEqual(vorbei.bild, ruhe.bild, "Nach 2,4 s ist der Lauf vorbei")
    }

    func testDrosselLaesstNurEinPlingProDreiSekundenZu() {
        var drossel = PlingDrossel()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(drossel.erlaubt(jetzt: start))
        XCTAssertFalse(drossel.erlaubt(jetzt: start.addingTimeInterval(2.9)))
        XCTAssertTrue(drossel.erlaubt(jetzt: start.addingTimeInterval(3.0)))
        XCTAssertFalse(drossel.erlaubt(jetzt: start.addingTimeInterval(5.9)))
        XCTAssertTrue(drossel.erlaubt(jetzt: start.addingTimeInterval(6.0)))
    }

    @MainActor func testSignalZaehltGedrosselt() {
        let signal = PlingSignal()
        let start = Date(timeIntervalSince1970: 2_000)
        XCTAssertTrue(signal.neueNachricht(jetzt: start))
        XCTAssertFalse(signal.neueNachricht(jetzt: start.addingTimeInterval(1)))
        XCTAssertEqual(signal.zaehler, 1)
        XCTAssertTrue(signal.neueNachricht(jetzt: start.addingTimeInterval(3)))
        XCTAssertEqual(signal.zaehler, 2)
    }
}
