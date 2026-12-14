import AppKit
import XCTest

/// Receiver that records what a disturbance hands over.
private final class StoerProbe: GlitchTaktEmpfaenger {
    let spuren: [GlitchSpur] = []
    var istLebendig = true
    private(set) var schritte: [Int?] = []
    func takt(_ zeit: Double) {}
    func stoerung(_ stuecke: [GlitchStoerStueck], schritt: Int?) { schritte.append(schritt) }
}

nonisolated final class GlitchVariantenTests: XCTestCase {
    private func folge(samen: UInt32, anzahl: Int) -> [GlitchVariante] {
        let zufall = GlitchSamenZufall(samen)
        var regie = GlitchRegie()
        return (0 ..< anzahl).map { _ in regie.waehlen(zufall) }
    }

    func testAchtVariantenSindNeuOderKlassisch() {
        XCTAssertEqual(GlitchVariante.allCases.count, 8)
        XCTAssertEqual(GlitchVariante.allCases.map(\.gewicht).reduce(0, +), 1, accuracy: 0.0001)
    }

    func testGleicheVarianteKommtNieZweimalDirektHintereinander() {
        for samen in UInt32(0) ..< 300 {
            let ablauf = folge(samen: samen, anzahl: 400)
            for (eins, zwei) in zip(ablauf, ablauf.dropFirst()) { XCTAssertNotEqual(eins, zwei, "Samen \(samen)") }
        }
    }

    func testJedeVarianteKommtVorUndDieGrosseBleibtSelten() {
        let ablauf = folge(samen: 7, anzahl: 20_000)
        for variante in GlitchVariante.allCases { XCTAssertTrue(ablauf.contains(variante), "\(variante)") }
        let lawinen = ablauf.enumerated().filter { $0.element == .lawine }.map(\.offset)
        XCTAssertLessThan(Double(lawinen.count) / Double(ablauf.count), 0.06)
        XCTAssertGreaterThan(lawinen.count, 100)
        for (eins, zwei) in zip(lawinen, lawinen.dropFirst()) { XCTAssertGreaterThan(zwei - eins, GlitchVorgaben.lawineAbstand) }
    }

    func testKeinKurzesMusterWiederholtSich() {
        let ablauf = folge(samen: 11, anzahl: 4000).map(\.rawValue)
        // A fixed pattern of up to 8 picks would make the sequence equal to itself shifted by its length.
        for periode in 2 ... 8 {
            let gleich = zip(ablauf, ablauf.dropFirst(periode)).filter { $0 == $1 }.count
            XCTAssertLessThan(Double(gleich) / Double(ablauf.count), 0.4, "Periode \(periode)")
        }
    }

    func testAbstaendeStreuenUndHaltenDenRahmen() {
        let zufall = GlitchSamenZufall(3)
        let werte = (0 ..< 5000).map { _ in GlitchRegie.warten(zufall) }
        XCTAssertGreaterThanOrEqual(werte.min()!, GlitchVorgaben.selbstRissMinimum)
        XCTAssertLessThanOrEqual(werte.max()!, GlitchVorgaben.selbstRissMaximum)
        XCTAssertGreaterThan(GlitchVorgaben.selbstRissMinimum, GlitchVorgaben.sperre)
        XCTAssertGreaterThan(Set(werte).count, 4900)
        let mittel = werte.reduce(0, +) / Double(werte.count)
        let streuung = (werte.map { ($0 - mittel) * ($0 - mittel) }.reduce(0, +) / Double(werte.count)).squareRoot()
        XCTAssertEqual(mittel, 4.3, accuracy: 0.4)
        XCTAssertGreaterThan(streuung / mittel, 0.55, "Abstände dürfen keinen Puls bilden")
        XCTAssertGreaterThan(werte.filter { $0 < 2 }.count, 500)
        XCTAssertGreaterThan(werte.filter { $0 > 8 }.count, 200)
    }

    func testStaerkenStreuenSchief() {
        let zufall = GlitchSamenZufall(5)
        let werte = (0 ..< 5000).map { _ in GlitchRegie.staerke(zufall) }
        XCTAssertGreaterThanOrEqual(werte.min()!, GlitchVorgaben.staerkeBereich.lowerBound)
        XCTAssertLessThanOrEqual(werte.max()!, GlitchVorgaben.staerkeBereich.upperBound)
        XCTAssertGreaterThan(werte.max()! - werte.min()!, 0.9)
        XCTAssertGreaterThan(werte.filter { $0 < 1 }.count, 2500, "Die meisten Risse bleiben moderat")
        XCTAssertGreaterThan(werte.filter { $0 > 1.5 }.count, 200, "Einzelne gehen weit darüber")
    }

    func testSchritteUndDauernBleibenImRahmen() {
        for variante in GlitchVariante.allCases {
            XCTAssertGreaterThanOrEqual(variante.dauer.lowerBound / Double(variante.schritte), GlitchVorgaben.kuerzesterSchritt, "\(variante)")
            XCTAssertLessThanOrEqual(variante.dauer.upperBound, 0.46)
            XCTAssertLessThanOrEqual(variante.schritte, 3)
        }
    }

    /// Gate plus director, also when every event of the app fires at once.
    @MainActor func testRateBleibtUnterDreiHertzBeimHaemmern() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(9))
        var start = [Double]()
        for _ in 0 ..< 12_000 {
            if system.ausloesen(.chatwechsel) || system.ausloesen(.selbst) {
                system.rissAbspielen(stark: false)
                start.append(uhr.jetzt)
            }
            uhr.vorspulen(0.01)
        }
        XCTAssertGreaterThan(start.count, 30)
        for (index, zeit) in start.enumerated() {
            XCTAssertLessThanOrEqual(start[index...].prefix { $0 < zeit + 1 }.count, 3)
        }
    }

    @MainActor func testGleicherSamenGleicherAblauf() {
        func lauf(_ samen: UInt32) -> [String] {
            let uhr = TestUhr()
            let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(samen), selbstRiss: true)
            let probe = StoerProbe()
            system.takt.anmelden(probe)
            system.lebendigkeitGeaendert()
            uhr.vorspulen(600)
            return system.rissVerlauf.map { "\($0.zeit) \($0.variante) \($0.staerke)" }
        }
        XCTAssertGreaterThan(lauf(21).count, 60)
        XCTAssertEqual(lauf(21), lauf(21))
        XCTAssertNotEqual(lauf(21), lauf(22))
    }

    func testPlanIstZumSamenReproduzierbar() {
        for variante in GlitchVariante.allCases where variante != .riss {
            XCTAssertEqual(GlitchStoerPlaner.stuecke(variante, staerke: 1.2, samen: 44), GlitchStoerPlaner.stuecke(variante, staerke: 1.2, samen: 44))
            XCTAssertNotEqual(GlitchStoerPlaner.stuecke(variante, staerke: 1.2, samen: 44), GlitchStoerPlaner.stuecke(variante, staerke: 1.2, samen: 45))
        }
    }

    /// Screen share of everything one step paints, rastered at 2 pt. Overlaps count once.
    private func flaeche(_ stuecke: [GlitchStoerStueck], schritt: Int, groesse: CGSize, oben: CGFloat, unten: CGFloat) -> Double {
        let spalten = Int(groesse.width / 2), zeilen = Int(groesse.height / 2)
        var raster = [Bool](repeating: false, count: spalten * zeilen)
        for stueck in stuecke {
            guard let versatz = stueck.versatz[schritt % stueck.versatz.count] else { continue }
            let rahmen = stueck.rahmen(in: groesse, obenZone: oben, untenZone: unten)
                .offsetBy(dx: stueck.istWaagerecht ? versatz : 0, dy: stueck.istWaagerecht ? 0 : versatz)
                .intersection(CGRect(origin: .zero, size: groesse))
            guard !rahmen.isNull else { continue }
            for y in Int(rahmen.minY / 2) ..< min(zeilen, Int(rahmen.maxY / 2) + 1) {
                for x in Int(rahmen.minX / 2) ..< min(spalten, Int(rahmen.maxX / 2) + 1) { raster[y * spalten + x] = true }
            }
        }
        return Double(raster.filter { $0 }.count) / Double(raster.count)
    }

    func testKeineVarianteBedecktZuVielFlaeche() {
        let grenze = GlitchVorgaben.grenzen.first { $0.name == "Störstücke je Variante" }!.flaechenAnteil
        XCTAssertLessThan(grenze, GlitchVorgaben.flaechenGrenze)
        for (groesse, oben, unten) in [(CGSize(width: 1280, height: 800), 5.0, 5.0), (CGSize(width: 390, height: 844), 8.0, 8.0)] {
            for variante in GlitchVariante.allCases {
                for samen in UInt32(0) ..< 60 {
                    let stuecke = GlitchStoerPlaner.stuecke(variante, staerke: GlitchVorgaben.staerkeBereich.upperBound, samen: samen)
                    for schritt in 0 ..< variante.schritte {
                        XCTAssertLessThan(flaeche(stuecke, schritt: schritt, groesse: groesse, oben: oben, unten: unten), grenze, "\(variante) \(groesse)")
                    }
                }
            }
        }
    }

    /// The runtime upper bound is the director's 1.8 times the "Extrem" factor, above what the photo tests use.
    func testExtremBleibtUnterDerFlaeche() {
        let grenze = GlitchVorgaben.grenzen.first { $0.name == "Störstücke je Variante" }!.flaechenAnteil
        let staerke = GlitchVorgaben.staerkeBereich.upperBound * GlitchStaerkeStand.Stufe.extrem.faktor
        for (groesse, oben, unten) in [(CGSize(width: 1280, height: 800), 5.0, 5.0), (CGSize(width: 390, height: 844), 8.0, 8.0)] {
            for variante in GlitchVariante.allCases {
                for samen in UInt32(0) ..< 30 {
                    let stuecke = GlitchStoerPlaner.stuecke(variante, staerke: staerke, samen: samen)
                    for schritt in 0 ..< variante.schritte {
                        XCTAssertLessThan(flaeche(stuecke, schritt: schritt, groesse: groesse, oben: oben, unten: unten), grenze, "\(variante) \(groesse)")
                    }
                }
            }
        }
    }

    func testRandstueckeBleibenSchmal() {
        for variante in GlitchVariante.allCases {
            for samen in UInt32(0) ..< 200 {
                let stuecke = GlitchStoerPlaner.stuecke(variante, staerke: GlitchVorgaben.staerkeBereich.upperBound, samen: samen)
                XCTAssertLessThanOrEqual(stuecke.count, GlitchStoerPlaner.hoechsteAnzahl)
                for stueck in stuecke {
                    switch stueck.ort {
                    case .links, .rechts: XCTAssertLessThanOrEqual(stueck.dicke, GlitchStoerPlaner.randDicke)
                    case .oben, .unten: XCTAssertLessThanOrEqual(stueck.dicke, GlitchVorgaben.randZone)
                    case .flaeche: XCTAssertLessThanOrEqual(stueck.dicke, GlitchStoerPlaner.groesstesFlaechenStueck)
                    }
                }
            }
        }
    }

    func testEbenenIdeeTrenntDieVarianten() {
        func orte(_ variante: GlitchVariante) -> Set<GlitchStoerStueck.Ort> {
            Set((UInt32(0) ..< 40).flatMap { GlitchStoerPlaner.stuecke(variante, staerke: 1, samen: $0).map(\.ort) })
        }
        XCTAssertEqual(orte(.zeilen), [.flaeche])
        XCTAssertEqual(orte(.kopfriss), [.flaeche, .oben, .links, .rechts])
        XCTAssertEqual(orte(.bloecke), [.flaeche, .links, .rechts])
        XCTAssertEqual(orte(.lawine), [.flaeche, .links, .rechts, .oben, .unten])
        XCTAssertEqual(orte(.scheiben), [.flaeche, .links, .rechts])
        XCTAssertTrue(GlitchStoerPlaner.stuecke(.ausfall, staerke: 1, samen: 1).contains { $0.ton == .dunkel })
        XCTAssertTrue(GlitchStoerPlaner.stuecke(.riss, staerke: 1, samen: 1).isEmpty)
    }

    /// The new section tear: wide bands of different height and width, a frozen strip and colour seams on the cuts.
    func testScheibenZerreissenGanzeAbschnitte() {
        var breiten = Set<Int>()
        var hoehen = Set<Int>()
        var eingefroren = 0
        var kanten = 0
        for samen in UInt32(0) ..< 40 {
            let stuecke = GlitchStoerPlaner.stuecke(.scheiben, staerke: 1.5, samen: samen)
            for stueck in stuecke {
                guard let erster = stueck.versatz.first, let versatz = erster else { continue }
                if stueck.laenge >= 0.45, stueck.dicke >= 6 { XCTAssertGreaterThan(abs(versatz), 10, "Jeder Abschnitt reißt seitlich") }
                if stueck.laenge > 0.3 { breiten.insert(Int(stueck.laenge * 100 / 10)) }
                hoehen.insert(Int(stueck.dicke / 4))
                if stueck.dicke <= 3 { kanten += 1 }
                if stueck.versatz.allSatisfy({ $0 == erster }), stueck.dicke >= 8 { eingefroren += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(breiten.count, 3, "Die Abschnitte wechseln die Breite")
        XCTAssertGreaterThanOrEqual(hoehen.count, 3, "Die Abschnitte wechseln die Höhe")
        XCTAssertGreaterThan(eingefroren, 0, "Mindestens ein Streifen steht still")
        XCTAssertGreaterThan(kanten, 10, "Farbkanten liegen auf den Schnitten")
    }

    func testDatenmuellUndRauschbaenderSindKleinUndBewegt() {
        let stuecke = GlitchStoerPlaner.stuecke(.lawine, staerke: 1.8, samen: 5)
        XCTAssertGreaterThan(stuecke.count, 20)
        XCTAssertTrue(stuecke.contains { $0.dicke <= 4 }, "Rauschband")
        XCTAssertTrue(stuecke.contains { $0.laengePunkte > 0 && $0.laengePunkte <= 18 }, "Datenmüll-Block")
        XCTAssertLessThanOrEqual(stuecke.count, GlitchStoerPlaner.hoechsteAnzahl)
    }

    // MARK: Ruhe

    @MainActor private func pruefeAbbruch(_ variante: GlitchVariante, umschalten: (RuhigeDarstellung, TestSystemBewegung) -> Void) {
        let uhr = TestUhr(), bewegung = TestSystemBewegung()
        let (system, ruhig) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(8), bewegung: bewegung)
        let probe = StoerProbe()
        system.takt.anmelden(probe)
        system.rissAbspielen(stark: true, variante: variante)
        uhr.vorspulen(0.01)
        XCTAssertNotNil(system.riss(still: false), "\(variante)")
        XCTAssertEqual(probe.schritte.first, 0, "\(variante)")

        umschalten(ruhig, bewegung)

        XCTAssertNil(system.riss(still: false), "\(variante)")
        XCTAssertNil(system.stoerMuster, "\(variante)")
        XCTAssertEqual(system.rissBlockAnteil, 0, "\(variante)")
        XCTAssertEqual(system.stoerAnteil, 0, "\(variante)")
        XCTAssertNil(system.zeilenStoerung(fuer: "a", still: false), "\(variante)")
        XCTAssertFalse(system.rissAusfall(fuer: "a", still: false), "\(variante)")
        XCTAssertEqual(system.rissVersatz(fuer: "a", anteil: 1, still: false), 0, "\(variante)")
        XCTAssertEqual(system.rissTitelVersatz(still: false), 0, "\(variante)")
        XCTAssertEqual(system.rissKopfVersatz(still: false), 0, "\(variante)")
        XCTAssertEqual(system.rissKanalVersatz(still: false), 0, "\(variante)")
        XCTAssertNil(system.rissBalkenVersatz, "\(variante)")
        XCTAssertEqual(probe.schritte.last, .some(nil), "Die Stücke verschwinden im selben Schritt: \(variante)")
        let bisher = probe.schritte.count
        XCTAssertFalse(system.ausloesen(.selbst), "\(variante)")
        uhr.vorspulen(30)
        XCTAssertEqual(probe.schritte.count, bisher, "\(variante)")
    }

    @MainActor func testRuhigeDarstellungStopptJedeVarianteSofort() {
        for variante in GlitchVariante.allCases { pruefeAbbruch(variante) { ruhig, _ in ruhig.setzen(true) } }
    }

    @MainActor func testReduceMotionStopptJedeVarianteSofort() {
        for variante in GlitchVariante.allCases { pruefeAbbruch(variante) { _, bewegung in bewegung.umschalten(true) } }
    }

    @MainActor func testStillerLeserSiehtKeineVariante() {
        let (system, _) = testSystem(zufall: GlitchSamenZufall(8))
        for variante in GlitchVariante.allCases {
            system.rissAbspielen(stark: true, variante: variante)
            XCTAssertNil(system.zeilenStoerung(fuer: "a", still: true))
            XCTAssertFalse(system.rissAusfall(fuer: "a", still: true))
            XCTAssertEqual(system.rissKopfVersatz(still: true), 0)
            XCTAssertEqual(system.rissKanalVersatz(still: true), 0)
            XCTAssertEqual(system.kantenVersatz(fuer: "a", still: true), 0)
            system.abbrechen()
        }
    }

    // MARK: Verteilung

    @MainActor func testVariantenOhneBloeckeBeruehrenKeineBlase() {
        for variante in GlitchVariante.allCases where !variante.bewegtBloecke {
            let (system, _) = testSystem(zufall: GlitchSamenZufall(8))
            system.rissAbspielen(stark: true, variante: variante)
            XCTAssertNil(system.rissMuster, "\(variante)")
            XCTAssertEqual(system.rissVersatz(fuer: "x", anteil: 1, still: false), 0, "\(variante)")
        }
    }

    @MainActor func testVerborgenesFensterBekommtKeineSchritteAberDasEnde() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(8))
        let probe = StoerProbe()
        system.takt.anmelden(probe)
        probe.istLebendig = false
        system.rissAbspielen(stark: true, variante: .zeilen)
        uhr.vorspulen(1)
        XCTAssertEqual(probe.schritte, [nil])
    }

    /// A window with nothing but the frame layer must get its rifts: the iPhone's inbox is such a window.
    @MainActor func testRahmenEbeneAlleinHaeltDenSelbstRissAmLeben() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(8), selbstRiss: true)
        let probe = StoerProbe()
        system.takt.anmelden(probe)
        system.lebendigkeitGeaendert()
        XCTAssertTrue(system.selbstRissGeplant)
        uhr.vorspulen(120)
        XCTAssertGreaterThan(system.rissVerlauf.count, 15)
        XCTAssertGreaterThanOrEqual(Set(system.rissVerlauf.map(\.variante)).count, 4)
        system.abbrechen() // a rift may still be running at the end of the span
        XCTAssertEqual(probe.schritte.compactMap { $0 == nil ? 1 : nil }.count, system.rissVerlauf.count)
    }

    @MainActor func testHostMaltNurSeineOrteUndLeertSichAmEnde() {
        let host = GlitchStoerHost(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let stuecke = GlitchStoerPlaner.stuecke(.lawine, staerke: 1, samen: 3)
        host.orte = [.links, .rechts, .oben, .unten]
        host.stoerung(stuecke, schritt: 0)
        let erwartet = stuecke.filter { $0.ort != .flaeche && $0.versatz[0] != nil }.count
        XCTAssertEqual(host.sichtbareSchichten.count, erwartet)
        host.stoerung(stuecke, schritt: nil)
        XCTAssertTrue(host.sichtbareSchichten.isEmpty)
        host.still = true
        host.stoerung(stuecke, schritt: 1)
        XCTAssertTrue(host.sichtbareSchichten.isEmpty)
    }

    @MainActor func testHostNimmtNieEinenTreffer() {
        let host = GlitchStoerHost(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        host.orte = [.flaeche, .links]
        host.stoerung(GlitchStoerPlaner.stuecke(.lawine, staerke: 1, samen: 3), schritt: 0)
        XCTAssertNil(host.hitTest(CGPoint(x: 2, y: 200)))
    }

    func testKleineTitelReissenWenigerWeit() {
        let groesster = GlitchVariante.allCases.flatMap(\.titel).map(abs).max()! * GlitchVorgaben.staerkeBereich.upperBound
        XCTAssertEqual(GlitchVorgaben.titelRissAnteil(hoehe: 38), 1)
        XCTAssertLessThanOrEqual(groesster * GlitchVorgaben.titelRissAnteil(hoehe: 20), 24)
        XCTAssertGreaterThan(GlitchVorgaben.titelRissAnteil(hoehe: 20), 0)
    }

    func testAusfallBlinktNicht() {
        for variante in GlitchVariante.allCases {
            for samen in UInt32(0) ..< 50 {
                for stueck in GlitchStoerPlaner.stuecke(variante, staerke: 1, samen: samen) {
                    let wechsel = zip(stueck.versatz, stueck.versatz.dropFirst()).filter { ($0 == nil) != ($1 == nil) }.count
                    XCTAssertLessThanOrEqual(wechsel, 1, "\(variante)")
                }
            }
        }
    }

    @MainActor func testAktiveZeileBehaeltImAusfallIhreFuellung() {
        let (system, _) = testSystem(zufall: GlitchSamenZufall(8))
        system.rissAbspielen(stark: true, variante: .ausfall)
        let ids = (0 ..< 64).map { "zeile.\($0)" }
        let getroffen = ids.first { system.zeilenStoerung(fuer: $0, still: false) != nil }
        XCTAssertNotNil(getroffen)
        XCTAssertNil(system.zeilenStoerung(fuer: getroffen!, aktiv: true, still: false))
    }

    @MainActor func testHostOhneFensterLeertSich() {
        let host = GlitchStoerHost(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let fenster = NSWindow(contentRect: host.frame, styleMask: [], backing: .buffered, defer: true)
        fenster.isReleasedWhenClosed = false
        fenster.contentView = host
        host.orte = [.links]
        host.stoerung(GlitchStoerPlaner.stuecke(.lawine, staerke: 1, samen: 3), schritt: 0)
        XCTAssertFalse(host.sichtbareSchichten.isEmpty)
        fenster.contentView = nil
        XCTAssertTrue(host.sichtbareSchichten.isEmpty)
    }

    /// The layer of a piece near the top sits near the top: AppKit counts upward, the plan downward.
    @MainActor func testMacKoordinatenStehenNichtKopf() {
        let host = GlitchStoerHost(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        host.orte = [.flaeche]
        let stueck = GlitchStoerStueck(ort: .flaeche, lage: 0, lagePunkte: 10, laenge: 1, dicke: 6, ton: .cyan, versatz: [0])
        host.stoerung([stueck], schritt: 0)
        XCTAssertEqual(host.sichtbareSchichten.first?.position.y, 800 - 16)
    }

    @MainActor func testFotostreifenFaelltJeRissNurEinmalAus() {
        for variante in [GlitchVariante.ausfall, .lawine] {
            let uhr = TestUhr()
            let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(8))
            system.rissAbspielen(stark: true, variante: variante)
            let getroffen = (0 ..< 64).map { "foto.\($0)" }.first { system.rissAusfall(fuer: $0, still: false) }
            XCTAssertNotNil(getroffen, "\(variante)")
            var stand = [system.rissAusfall(fuer: getroffen!, still: false)]
            for _ in 0 ..< 80 {
                uhr.vorspulen(0.01)
                stand.append(system.rissAusfall(fuer: getroffen!, still: false))
            }
            XCTAssertEqual(zip(stand, stand.dropFirst()).filter { $0 != $1 }.count, 1, "\(variante)")
            XCTAssertEqual(stand.last, false, "\(variante)")
        }
    }

    @MainActor func testSelbstRissRuhtBeiZeitdehnung() {
        let uhr = TestUhr()
        let (system, _) = testSystem(uhr: uhr, zufall: GlitchSamenZufall(7), selbstRiss: true)
        system.zeitdehnung = 10
        let empfaenger = TestEmpfaenger([])
        system.takt.anmelden(empfaenger)
        system.lebendigkeitGeaendert()
        uhr.vorspulen(120)
        XCTAssertTrue(system.verlauf.isEmpty)
    }
}
