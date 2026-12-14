import Foundation
import Testing
@testable import MNCore

/// Typed messenger formatting becomes `formatted_body`; plain text stays plain and nothing inside URLs,
/// `snake_case` or arithmetic turns into markup.
@Suite struct ComposerMarkdownTests {
    private func html(_ text: String) -> String? {
        ComposerMarkdown.formatiere(text)?.html
    }

    @Test func boldItalicStrikeAndCodeUseTheMessengerMarkers() {
        #expect(html("*fett*") == "<p><strong>fett</strong></p>")
        #expect(html("**fett**") == "<p><strong>fett</strong></p>")
        #expect(html("_kursiv_") == "<p><em>kursiv</em></p>")
        #expect(html("~durch~") == "<p><del>durch</del></p>")
        #expect(html("~~durch~~") == "<p><del>durch</del></p>")
        #expect(html("`code`") == "<p><code>code</code></p>")
    }

    @Test func aFenceBecomesABlockAndAQuoteAndListsBecomeTheirElements() {
        #expect(html("```\nzwei Zeilen\n```") == "<pre><code>zwei Zeilen</code></pre>")
        #expect(html("> Zitat") == "<blockquote>Zitat</blockquote>")
        #expect(html("- eins\n- zwei") == "<ul><li>eins</li><li>zwei</li></ul>")
        #expect(html("1. eins\n2. zwei") == "<ol><li>eins</li><li>zwei</li></ol>")
    }

    @Test func formattingInsideAQuoteOrListStillWorks() {
        #expect(html("> *fett* im Zitat") == "<blockquote><strong>fett</strong> im Zitat</blockquote>")
        #expect(html("- _kursiv_") == "<ul><li><em>kursiv</em></li></ul>")
    }

    @Test func noFalseHitsInUrlsSnakeCaseOrArithmetic() {
        #expect(html("https://beispiel.invalid/a_b_c*d") == nil)
        #expect(html("die_datei_ist_da") == nil)
        #expect(html("2 * 3 * 4") == nil)
        #expect(html("C:\\Pfad\\mit_unterstrich") == nil)
        #expect(html("kein Stern") == nil)
        // A URL next to real formatting keeps both: the link stays literal, the marker formats.
        #expect(html("*fett* https://beispiel.invalid/a_b") == "<p><strong>fett</strong> https://beispiel.invalid/a_b</p>")
    }

    @Test func htmlInTheTextIsEscaped() {
        #expect(html("*<b>fett</b>*") == "<p><strong>&lt;b&gt;fett&lt;/b&gt;</strong></p>")
        #expect(html("a & b") == nil)
    }

    @Test func theBodyStaysTheTypedTextAndPlainTextHasNoFormattedBody() {
        let ergebnis = ComposerMarkdown.formatiere("*fett* und `code`")
        #expect(ergebnis?.body == "*fett* und `code`")
        #expect(ergebnis?.html == "<p><strong>fett</strong> und <code>code</code></p>")
        #expect(ComposerMarkdown.formatiere("nur Text") == nil)
    }

    @Test func multipleLinesKeepTheirBreaks() {
        #expect(html("*eins*\nzwei") == "<p><strong>eins</strong><br>zwei</p>")
        #expect(html("*eins*\n\nzwei") == "<p><strong>eins</strong></p><p>zwei</p>")
    }
}
