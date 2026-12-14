import Foundation
import Testing
@testable import MNSummary

/// The row line of a voice message: extractive, never invented, cut with an ellipsis only when something is left out.
@Suite struct SprachvorschauTests {
    @Test func aShortTranscriptStandsVerbatim() {
        let text = "Ich komme um acht, bis gleich."
        #expect(Sprachvorschau.kurzfassung(text) == text)
    }

    @Test func textExactlyAtTheLimitStandsVerbatim() {
        let text = String(repeating: "a", count: Sprachvorschau.grenze)
        #expect(Sprachvorschau.kurzfassung(text) == text)
        #expect(!(Sprachvorschau.kurzfassung(text) ?? "").hasSuffix("…"))
    }

    @Test func aLongTranscriptIsCutAtTheSentenceEndAndMarked() {
        let text = "Ich bin heute später dran, weil der Zug Verspätung hat. Danach komme ich direkt ins Büro und wir sprechen."
        let kurz = Sprachvorschau.kurzfassung(text)
        #expect(kurz == "Ich bin heute später dran, weil der Zug Verspätung hat.…")
    }

    @Test func aLongSentenceIsCutAtAWordBoundaryAndMarked() throws {
        let text = "Wir treffen uns heute Abend am Bahnhof und gehen danach zusammen etwas essen"
        let kurz = try #require(Sprachvorschau.kurzfassung(text))
        #expect(kurz.hasSuffix("…"))
        #expect(!kurz.contains("  "))
        let ohnePunkte = String(kurz.dropLast())
        #expect(text.hasPrefix(ohnePunkte))
        // No half word: the character after the cut in the original is a space.
        #expect(text[text.index(text.startIndex, offsetBy: ohnePunkte.count)] == " ")
    }

    @Test func aSingleLongWordIsCutAtTheCeiling() throws {
        let text = String(repeating: "wort", count: 40)
        let kurz = try #require(Sprachvorschau.kurzfassung(text))
        #expect(kurz.count == Sprachvorschau.grenze + 1)
        #expect(kurz.hasSuffix("…"))
    }

    @Test func lineBreaksAndControlCharactersBecomeOneSpace() {
        let text = "Hallo\n\nWelt\u{0}Ich\tkomme\r\nspäter"
        #expect(Sprachvorschau.normalisiert(text) == "Hallo WeltIch komme später")
    }

    @Test func umlautsAndPunctuationStay() {
        let text = "Grüße aus Münster – bis später!"
        #expect(Sprachvorschau.kurzfassung(text) == text)
    }

    @Test func anEmptyTranscriptHasNoLine() {
        #expect(Sprachvorschau.kurzfassung("") == nil)
        #expect(Sprachvorschau.kurzfassung("  \n\t ") == nil)
    }

    @Test func trailingSeparatorsAreNotPartOfTheCut() throws {
        let text = "Ein sehr langer Satz mit einem Komma, und noch einem Semikolon; und dann geht es immer weiter und weiter"
        let kurz = try #require(Sprachvorschau.kurzfassung(text))
        #expect(!kurz.contains(", …") && !kurz.contains("; …"))
    }

    @Test func theFallbackNamesMicrophoneAndLength() {
        #expect(Sprachvorschau.rueckfall(42) == "🎤 Sprachnachricht · 0:42")
        #expect(Sprachvorschau.rueckfall(3_723) == "🎤 Sprachnachricht · 1:02:03")
        #expect(Sprachvorschau.rueckfall(nil) == "🎤 Sprachnachricht")
        #expect(Sprachvorschau.rueckfall(.infinity) == "🎤 Sprachnachricht")
        #expect(Sprachvorschau.rueckfall(-4) == "🎤 Sprachnachricht")
    }
}
