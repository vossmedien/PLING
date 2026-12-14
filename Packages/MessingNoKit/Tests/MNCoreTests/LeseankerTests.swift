import CoreGraphics
import Testing
@testable import MNCore

/// The anchor rule both platforms share (audit S10): growth above or below the visible area moves the read text by 0 pt.
@Suite struct LeseankerTests {
    private typealias Rahmen = Leseanker.Rahmen

    /// Ten invented rows of 50 pt each, `zeile-0` at the top of the content.
    private func zeilen(_ hoehen: [CGFloat] = Array(repeating: 50, count: 10)) -> [String: Rahmen] {
        var oben: CGFloat = 0
        var ergebnis: [String: Rahmen] = [:]
        for (index, hoehe) in hoehen.enumerated() {
            ergebnis["zeile-\(index)"] = Rahmen(oben: oben, unten: oben + hoehe)
            oben += hoehe
        }
        return ergebnis
    }

    /// The reader's eye in screen coordinates: where a row stands in the visible area.
    private func amSchirm(_ rahmen: [String: Rahmen], _ zeile: String, sichtOben: CGFloat) -> CGFloat {
        (rahmen[zeile]?.oben ?? .nan) - sichtOben
    }

    @Test func dieObersteSichtbareZeileIstDerAnker() {
        var anker = Leseanker()
        #expect(anker.messe(zeilen(), sichtOben: 220, haelt: true) == 0)
        // Row 4 (200–250) is cut off at the top; row 5 is the first that starts inside the area.
        #expect(anker.zeile == "zeile-5")
        // One tall row fills the area: it is the anchor.
        _ = anker.messe(["lang": Rahmen(oben: 0, unten: 2000)], sichtOben: 500, haelt: true)
        #expect(anker.zeile == "lang")
    }

    @Test func eineAngeschnitteneZeileObenDieWaechstZaehltAlsOberhalb() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[4] += 30 // row 4, cut off at the top, gets a reaction
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: true) == 30)
    }

    @Test func eineReaktionOberhalbVerschiebtDenGelesenenTextNicht() {
        var anker = Leseanker()
        var sicht: CGFloat = 220
        _ = anker.messe(zeilen(), sichtOben: sicht, haelt: true)
        let vorher = amSchirm(zeilen(), "zeile-6", sichtOben: sicht)
        // Row 1 gets a reaction badge (+22 pt), far above the visible area.
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[1] += 22
        let neu = zeilen(hoehen)
        sicht += anker.messe(neu, sichtOben: sicht, haelt: true)
        #expect(amSchirm(neu, "zeile-6", sichtOben: sicht) == vorher)
        #expect(sicht == 242)
    }

    /// The rows below the anchor report their new frames one by one after the anchor's; a row still carrying its old
    /// frame must not become the anchor and be corrected a second time (Mac lab, 7.11.2026).
    @Test func nachEinerKorrekturZaehltEinVeralteterRahmenNichtNochmal() {
        var anker = Leseanker()
        var sicht: CGFloat = 250
        _ = anker.messe(zeilen(), sichtOben: sicht, haelt: true)
        #expect(anker.zeile == "zeile-5")
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[4] += 51
        let neu = zeilen(hoehen)
        // Only the anchor reported so far; row 6 still stands at its old 300–350.
        var teil = zeilen()
        teil["zeile-4"] = neu["zeile-4"]
        teil["zeile-5"] = neu["zeile-5"]
        sicht += anker.messe(teil, sichtOben: sicht, haelt: true)
        #expect(sicht == 301)
        // Another row reports before row 6: row 6 (old 300–350) must not become the anchor now.
        teil["zeile-3"] = neu["zeile-3"]
        sicht += anker.messe(teil, sichtOben: sicht, haelt: true)
        #expect(anker.zeile == "zeile-5")
        sicht += anker.messe(neu, sichtOben: sicht, haelt: true)
        #expect(sicht == 301)
        #expect(amSchirm(neu, "zeile-5", sichtOben: sicht) == 0)
    }

    @Test func einBildUnterhalbVerschiebtNichts() {
        var anker = Leseanker()
        let sicht: CGFloat = 220
        _ = anker.messe(zeilen(), sichtOben: sicht, haelt: true)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[9] = 260 // a picture loads below the visible area
        #expect(anker.messe(zeilen(hoehen), sichtOben: sicht, haelt: true) == 0)
    }

    @Test func eineEntschluesselungImAnkerSelbstHaeltSeinenAnfang() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[5] = 180 // the anchor row itself turns from "cannot decrypt" into a long text
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: true) == 0)
    }

    @Test func eineSchrumpfendeZeileObenZiehtDenVersatzMit() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[0] = 20 // a placeholder above collapses into a short notice
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: true) == -30)
    }

    @Test func eineAeltereSeiteObenIstDerselbeFall() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        // 30 older rows of 40 pt land above `zeile-0`.
        var neu: [String: Rahmen] = [:]
        for (id, rahmen) in zeilen() { neu[id] = Rahmen(oben: rahmen.oben + 1200, unten: rahmen.unten + 1200) }
        for index in 0..<30 { neu["alt-\(index)"] = Rahmen(oben: CGFloat(index) * 40, unten: CGFloat(index + 1) * 40) }
        #expect(anker.messe(neu, sichtOben: 220, haelt: true) == 1200)
        #expect(anker.zeile == "zeile-5")
    }

    @Test func eigenesScrollenIstKeineKorrektur() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        // The reader scrolls 130 pt down: content coordinates stay, the anchor moves on to row 7 (350–400).
        #expect(anker.messe(zeilen(), sichtOben: 350, haelt: true) == 0)
        #expect(anker.zeile == "zeile-7")
    }

    /// After a jump the rows at the new place report one by one in no fixed order. The first one, below the visible
    /// area, must not stay the anchor: a reaction between it and the read text moved the text up (#107).
    @Test func nachEinemSprungZaehltNichtDieZuerstGemeldeteZeile() {
        var anker = Leseanker()
        _ = anker.messe([:], sichtOben: 200, haelt: true)
        _ = anker.messe(["zeile-9": Rahmen(oben: 450, unten: 500)], sichtOben: 200, haelt: true)
        _ = anker.messe(zeilen(), sichtOben: 200, haelt: true)
        anker.waehle(zeilen(), sichtOben: 200)
        #expect(anker.zeile == "zeile-4")
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[8] += 44 // below the visible area, above the row that reported first
        #expect(anker.messe(zeilen(hoehen), sichtOben: 200, haelt: true) == 0)
    }

    @Test func einFolgenderChatWirdNichtKorrigiert() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: false)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[1] += 22
        // At the end the follow brings the chat to its newest row; the anchor only keeps track.
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: false) == 0)
        // The anchor stays the same row; it only keeps track of where it stands now.
        #expect(anker.zeile == "zeile-5")
        // Released right after: the anchor is current, nothing is made up for the past.
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: true) == 0)
    }

    @Test func einVerschwundenerAnkerKorrigiertNichts() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        var neu = zeilen()
        neu["zeile-5"] = nil // redacted and left the layout
        #expect(anker.messe(neu, sichtOben: 220, haelt: true) == 0)
        #expect(anker.zeile == "zeile-6")
    }

    @Test func gleicheOberkanteEntscheidetDieKennung() {
        var anker = Leseanker()
        let rahmen = ["b": Rahmen(oben: 100, unten: 150), "a": Rahmen(oben: 100, unten: 150)]
        _ = anker.messe(rahmen, sichtOben: 90, haelt: true)
        #expect(anker.zeile == "a")
    }

    @Test func rundungUnterEinemHalbenPunktZaehltNicht() {
        var anker = Leseanker()
        _ = anker.messe(zeilen(), sichtOben: 220, haelt: true)
        var hoehen = Array(repeating: CGFloat(50), count: 10)
        hoehen[0] = 50.4
        #expect(anker.messe(zeilen(hoehen), sichtOben: 220, haelt: true) == 0)
    }

    @Test func derVersatzBleibtImScrollbereich() {
        #expect(Leseanker.versatz(300, plus: 1200, minimum: 0, maximum: 900) == 900)
        #expect(Leseanker.versatz(10, plus: -40, minimum: 0, maximum: 900) == 0)
        #expect(Leseanker.versatz(-60, plus: 22, minimum: -60, maximum: 900) == -38)
        // Content shorter than the area: there is nothing to scroll.
        #expect(Leseanker.versatz(0, plus: 50, minimum: 0, maximum: -100) == 0)
    }

    @Test func nurEinFreierLeserHaelt() {
        var folgen = ChatFolgen(folgt: true)
        #expect(!folgen.haelt)
        folgen.loslassen()
        #expect(folgen.haelt)
        folgen.ansEnde()
        #expect(!folgen.haelt)
    }
}
