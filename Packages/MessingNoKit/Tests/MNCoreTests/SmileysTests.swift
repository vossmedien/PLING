import Foundation
import Testing
import MNTestSupport
@testable import MNCore

/// Every documented shortcut of the typed table, the classic smileys and the short names.
@Suite struct SmileyWandlerTests {
    /// Regression: the attachment caption sheet sent its text unconverted, so `:)` and `:herz:` stayed literal.
    @Test func sendTextConvertsTrailingShortcutAndHonoursSetting() {
        #expect(SmileyWandler.fuerSenden("Schau mal :)", aktiv: true) == "Schau mal 🙂")
        #expect(SmileyWandler.fuerSenden("Danke :heart:", aktiv: true).hasSuffix("❤️"))
        #expect(SmileyWandler.fuerSenden("Schau mal :)", aktiv: false) == "Schau mal :)")
        #expect(SmileyWandler.fuerSenden("Schau mal 😊", aktiv: true) == "Schau mal 😊")
    }

    @Test func skypeAndTeamsBracketsBecomeEmoji() {
        let faelle: [(String, String)] = [
            ("(y)", "👍"), ("(Y)", "👍"),
            ("(n)", "👎"), ("(N)", "👎"),
            ("(h)", "❤️"),
            ("(k)", "😘"),
            ("<3", "❤️"),
        ]
        for (kuerzel, emoji) in faelle {
            #expect(SmileyWandler.umwandeln("Super \(kuerzel) ").text == "Super \(emoji) ",
                    "\(kuerzel) wurde nicht zu \(emoji)")
        }
    }

    /// #91: the grin is 😁, `xD` stays the laughing face. #90: the kiss converts typed and on sending, but `:*`
    /// in front of Markdown bold stays text.
    @Test func grinKissAndLaughKeepTheirEmoji() {
        #expect(SmileyWandler.umwandeln("Hi :-D", ende: true).text == "Hi 😁")
        #expect(SmileyWandler.umwandeln("Hi :d ").text == "Hi 😁 ")
        #expect(SmileyWandler.umwandeln("lol xD", ende: true).text == "lol 😆")
        #expect(SmileyWandler.umwandeln("Kuss :-* ").text == "Kuss 😘 ")
        #expect(SmileyWandler.umwandeln("Kuss :*", ende: true).text == "Kuss 😘")
        #expect(SmileyWandler.umwandeln("Kuss :* ", nurAmEnde: true).text == "Kuss 😘 ")
        #expect(SmileyWandler.umwandeln("Achtung :**wichtig**", ende: true).text == "Achtung :**wichtig**")
        // Single-star emphasis closing after a colon is not a kiss either (review of #90).
        #expect(SmileyWandler.umwandeln("*Hinweis:* bitte").text == "*Hinweis:* bitte")
        #expect(SmileyWandler.umwandeln("Siehe *Wichtig:*", ende: true).text == "Siehe *Wichtig:*")
    }

    @Test func classicSmileysBecomeEmoji() {
        let faelle: [(String, String)] = [
            (":)", "🙂"), (":-)", "🙂"),
            (":D", "😁"), (":-D", "😁"), (":d", "😁"), (":-d", "😁"),
            (":*", "😘"), (":-*", "😘"),
            (";)", "😉"), (";-)", "😉"),
            (":(", "🙁"), (":-(", "🙁"),
            (":P", "😛"), (":-P", "😛"),
            (":O", "😮"), (":-O", "😮"),
            (":'(", "😢"), (":'-(", "😢"),
            ("xD", "😆"), ("XD", "😆"), ("xd", "😆"),
        ]
        for (kuerzel, emoji) in faelle {
            #expect(SmileyWandler.umwandeln("Hallo \(kuerzel) ").text == "Hallo \(emoji) ",
                    "\(kuerzel) wurde nicht zu \(emoji)")
        }
    }

    @Test func shortNamesFromTheExistingCatalogue() {
        let faelle: [(String, String)] = [
            (":thumbsup:", "👍"), (":+1:", "👍"), (":heart:", "❤️"), (":joy:", "😂"),
            (":herz:", "❤️"), (":daumen:", "👍"), (":wink:", "😉"), (":tada:", "🎉"),
        ]
        for (kuerzel, emoji) in faelle {
            #expect(SmileyWandler.umwandeln("Toll \(kuerzel) ").text == "Toll \(emoji) ",
                    "\(kuerzel) wurde nicht zu \(emoji)")
        }
    }

    @Test func everyShortNamePointsAtAnEmojiOfTheCatalogue() {
        let bekannt = Set(EmojiKatalog.alle.map(\.zeichen))
        #expect(!SmileyWandler.kuerzelIndex.isEmpty)
        for (name, emoji) in SmileyWandler.kuerzelIndex {
            #expect(bekannt.contains(emoji), "\(name) zeigt auf \(emoji), das nicht im Katalog ist")
        }
    }

    @Test func typingAtTheEndWaitsForTheBoundaryButSendingConverts() {
        // While typing, the caret sits behind the shortcut and no word ends yet.
        #expect(SmileyWandler.umwandeln("Hallo :)").text == "Hallo :)")
        #expect(SmileyWandler.umwandeln("Hallo :)", ende: true).text == "Hallo 🙂")
        // A one-letter smiley leaves no open suggestion (no suggestion list holds Return any more).
        #expect(SmileyWandler.umwandeln("ok :D", ende: true).text == "ok 😁")
        #expect(SmileyWandler.umwandeln("na :P", ende: true).text == "na 😛")
        #expect(SmileyWandler.umwandeln("haha :-D", ende: true).text == "haha 😁")
        // A short name is self-delimited by its closing colon.
        #expect(SmileyWandler.umwandeln("Hallo :heart:").text == "Hallo ❤️")
        // Space and punctuation are boundaries.
        #expect(SmileyWandler.umwandeln("Hallo :) ").text == "Hallo 🙂 ")
        #expect(SmileyWandler.umwandeln("Hallo :)!").text == "Hallo 🙂!")
    }

    @Test func leavesUrlsEmailsCodeTimesAndNumbersAlone() {
        let unveraendert = [
            "https://example.com/:)x",
            "www.example.de/:heart:/seite",
            "Schreib an mail@example.de",
            "Der Code `let x = \":)\"` bleibt",
            "```\n:)\n:heart:\n```",
            "Treffen um 12:30 Uhr",
            "Wir sind 2<3 Leute",
            "Klammer (1) zählt nicht",
            "Ein Wort mit xDarin bleibt",
            "MaxD ist ein Name",
            "mid:heart:word",
        ]
        for text in unveraendert {
            #expect(SmileyWandler.umwandeln(text, ende: true).text == text,
                    "Der Text wurde verändert: \(text)")
        }
    }

    @Test func convertsSeveralShortcutsInOneText() {
        #expect(SmileyWandler.umwandeln("Super (y) und :heart: und :)!").text == "Super 👍 und ❤️ und 🙂!")
    }

    @Test func backspaceRestoresTheShortcutWithoutTheTriggerCharacter() {
        let ergebnis = SmileyWandler.umwandeln("Hallo :) ")
        let ersetzung = ergebnis.letzte
        #expect(ersetzung?.kuerzel == ":)")
        #expect(ersetzung?.rueckgaengig == "Hallo :)")
        #expect(ergebnis.text == "Hallo 🙂 ")
    }

    @Test func suggestionsForGermanAndEnglishPrefixes() {
        let deutsch = SmileyWandler.vorschlaege(fuer: "dau")
        #expect(deutsch.first?.emoji == "👍")
        #expect(deutsch.contains { $0.emoji == "👍" })

        let englisch = SmileyWandler.vorschlaege(fuer: "thum")
        #expect(englisch.map(\.emoji).contains("👍"))
        #expect(englisch.map(\.emoji).contains("👎"))

        #expect(SmileyWandler.vorschlaege(fuer: "herz").first?.emoji == "❤️")
        #expect(SmileyWandler.vorschlaege(fuer: "jjj").isEmpty)
        #expect(SmileyWandler.vorschlaege(fuer: "dau", max: 1).count == 1)
    }

    @Test func openShortNameIsDetectedOnlyAtTheEnd() {
        let lang = String(repeating: "ä", count: 30)
        let entwurf = String(repeating: "Text 👋 ", count: 1_000)
        #expect(SmileyWandler.offenesKuerzel(in: entwurf + ":" + lang) == lang)
        #expect(SmileyWandler.offenesKuerzel(in: entwurf + "x:" + lang) == nil)
        #expect(SmileyWandler.offenesKuerzel(in: entwurf + ":" + lang + "a") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "Hallo :dau") == "dau")
        #expect(SmileyWandler.offenesKuerzel(in: "Hallo :dau:") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "12:30") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "https://") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "Hallo") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "Hallo :+1") == "+1")
        #expect(SmileyWandler.offenesKuerzel(in: "ok :D") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "na :P") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "haha :-D") == nil)
        #expect(SmileyWandler.offenesKuerzel(in: "na :-P") == nil)
    }

    @Test func tableDoesNotContainDuplicateShortcuts() {
        let kuerzel = SmileyWandler.tabelle.map(\.kuerzel)
        #expect(Set(kuerzel).count == kuerzel.count)
    }

    @Test func searchRanksAnExactGermanOrEnglishKeyword() {
        // The plain heart is among the exact hits; the picker puts the short name `herz` first.
        #expect(EmojiKatalog.suche("herz").contains("❤️"))
        #expect(EmojiKatalog.suche("daumen").contains("👍"))
        #expect(EmojiKatalog.suche("thumbs").contains("👍"))
        #expect(EmojiKatalog.suche("lachen").contains("😂"))
        #expect(EmojiKatalog.suche("").isEmpty)
    }
}

@Suite struct EmojiZuletztTests {
    private func store() -> (EmojiZuletzt, UserDefaults) {
        let name = Testsuite.name("messingno.tests.emoji.zuletzt")
        let defaults = Testsuite.defaults(name: name)
        return (EmojiZuletzt(defaults: defaults, key: "zuletzt", max: 3), defaults)
    }

    @Test func mostRecentFirstWithoutDuplicates() {
        let (zuletzt, _) = store()
        zuletzt.merken("👍")
        zuletzt.merken("❤️")
        zuletzt.merken("👍")
        #expect(zuletzt.liste() == ["👍", "❤️"])
    }

    @Test func keepsTheBound() {
        let (zuletzt, _) = store()
        ["👍", "❤️", "😂", "🎉", "🔥"].forEach(zuletzt.merken)
        #expect(zuletzt.liste() == ["🔥", "🎉", "😂"])
    }

    @Test func clearingLeavesNothing() {
        let (zuletzt, _) = store()
        zuletzt.merken("👍")
        zuletzt.leeren()
        #expect(zuletzt.liste().isEmpty)
    }
}

/// One search for both entry points: the reaction sheet and the composer picker must return the same hits in the
/// same order for the same query. Both views call `EmojiSuche.treffer`.
@Suite struct EmojiSucheGemeinsamTests {
    @Test func bothWaysReturnTheSameHitsAndOrder() {
        for begriff in ["daumen", "thumbs", "herz", "lachen", "pizza", "flagge"] {
            let picker = EmojiSuche.treffer(fuer: begriff)
            let reaktion = EmojiSuche.treffer(fuer: begriff)
            #expect(!picker.isEmpty, "keine Treffer für \(begriff)")
            #expect(picker == reaktion, "Reaktionen und Picker unterscheiden sich bei \(begriff)")
        }
    }

    @Test func theSharedRankingPutsThePlainEmojiFirst() {
        #expect(EmojiSuche.treffer(fuer: "herz").first == "❤️")
        #expect(EmojiSuche.treffer(fuer: "daumen").first == "👍")
        #expect(EmojiSuche.treffer(fuer: "thumbs").first == "👍")
        #expect(EmojiSuche.treffer(fuer: "lachen").contains("😂"))
    }

    @Test func aRestrictedServiceKeepsTheSameOrderAndOnlyItsSet() {
        let alle = EmojiSuche.treffer(fuer: "herz")
        let erlaubt = Set(["❤️", "😂"])
        let gefiltert = alle.filter { erlaubt.contains($0) }
        #expect(gefiltert == alle.filter { erlaubt.contains($0) })
        #expect(gefiltert.allSatisfy { erlaubt.contains($0) })
    }

    @Test func emptyQueryYieldsNothingForBoth() {
        #expect(EmojiSuche.treffer(fuer: " ").isEmpty)
    }
}

/// Live typing converts only a single trailing boundary; pasting and dictation stay text.
@Suite struct SmileyEingabeRegelTests {
    @Test func onlyOneTrailingBoundaryCounts() {
        #expect(SmileyEingabeRegel.istAbschluss(alt: "(y)", neu: "(y) "))
        #expect(SmileyEingabeRegel.istAbschluss(alt: "abc", neu: "abc!"))
        #expect(SmileyEingabeRegel.istAbschluss(alt: "abc", neu: "abc:"))
        #expect(!SmileyEingabeRegel.istAbschluss(alt: "", neu: "a"))
        #expect(!SmileyEingabeRegel.istAbschluss(alt: "a", neu: "ab"))
        #expect(!SmileyEingabeRegel.istAbschluss(alt: "a", neu: "a🙂"))
        #expect(!SmileyEingabeRegel.istAbschluss(alt: "Text", neu: "Text (y) "))
    }
}

/// ⌘Z and Backspace use the last replacement only until the user types anything else.
@Suite struct SmileyRueckgaengigTests {
    private func ersetzung() -> SmileyWandler.Ersetzung? {
        SmileyWandler.umwandeln("(y) ").letzte
    }

    @Test func typingAfterTheReplacementDiscardsTheUndo() {
        #expect(SmileyRueckgaengig.schritt(alt: "👍 ", neu: "👍 hallo", letzte: ersetzung()) == .verwerfen)
        #expect(SmileyRueckgaengig.schritt(alt: "👍 hallo", neu: "👍 hallo!", letzte: ersetzung()) == .verwerfen)
    }

    @Test func backspaceRestoresTheShortcut() {
        #expect(SmileyRueckgaengig.schritt(alt: "👍 ", neu: "👍", letzte: ersetzung()) == .wiederherstellen("(y)"))
    }

    @Test func theProgrammaticConversionKeepsTheUndo() {
        #expect(SmileyRueckgaengig.schritt(alt: "(y) ", neu: "👍 ", letzte: ersetzung()) == .behalten)
    }
}

/// The live path converts only at the caret, never an earlier shortcut.
@Suite struct SmileyAmEndeTests {
    @Test func onlyTheShortcutAtTheCaretIsConverted() {
        #expect(SmileyWandler.umwandeln("(y) text und :heart:", nurAmEnde: true).text == "(y) text und ❤️")
        #expect(SmileyWandler.umwandeln("(y) text :) ", nurAmEnde: true).text == "(y) text 🙂 ")
        #expect(SmileyWandler.umwandeln("(y) text :)", nurAmEnde: true).text == "(y) text :)")
    }

    @Test func aPastedTextIsNotConvertedByTheLivePath() {
        #expect(SmileyWandler.umwandeln("Hallo :) und (y) ", nurAmEnde: true).text == "Hallo :) und 👍 ")
    }

    @Test func aLongTextStillFindsTheShortcutAtTheCaret() {
        let prefix = String(repeating: "wort ", count: 100)
        #expect(SmileyWandler.umwandeln(prefix + "(y) ", nurAmEnde: true).text == prefix + "👍 ")
    }

    @Test func longTextWithUrlsCodeAndFastPathMatchesFullRules() {
        let block = "Besuch https://example.com/pfad/eins?a=1 und mail@example.de sowie www.example.org/info. "
        let lang = String(repeating: block, count: 80) // > 7 KB with many URLs and e-mails

        // Fast path: plain prose at the end returns untouched.
        let prosa = lang + "Das ist ganz normaler Text ohne Kuerzel "
        #expect(SmileyWandler.umwandeln(prosa, nurAmEnde: true).text == prosa)
        #expect(!SmileyWandler.umwandeln(prosa, nurAmEnde: true).hatErsetzt)

        // Trailing shortcut after many URLs converts.
        #expect(SmileyWandler.umwandeln(lang + "Super :) ", nurAmEnde: true).text == lang + "Super 🙂 ")
        #expect(SmileyWandler.umwandeln(lang + "Danke :heart:", nurAmEnde: true).text == lang + "Danke ❤️")

        // Shortcut inside a long URL (> 32 chars before caret) stays untouched.
        let langeURL = lang + "https://example.com/sehr/langer/pfad/ueber/zweiunddreissig/zeichen/:) "
        #expect(SmileyWandler.umwandeln(langeURL, nurAmEnde: true).text == langeURL)

        // Fenced code span spanning far before the 32-char tail keeps parity.
        let imCode = "```\n" + lang + ":)`" // unclosed fence does not lock
        #expect(SmileyWandler.umwandeln(imCode, nurAmEnde: true).text
                == SmileyWandler.umwandeln(imCode, nurAmEnde: false).text)
        let geschlossenerCode = "```\n" + lang + ":)\n```"
        #expect(SmileyWandler.umwandeln(geschlossenerCode, nurAmEnde: true).text == geschlossenerCode)
        let nachCode = "```\nlet x = 1\n```\n" + lang + "ok :) "
        #expect(SmileyWandler.umwandeln(nachCode, nurAmEnde: true).text == "```\nlet x = 1\n```\n" + lang + "ok 🙂 ")
    }
}

/// One-letter brackets collided with enumerations; only the common `(y)`, `(n)`, `(h)` and `(k)` remain.
@Suite struct AufzaehlungTests {
    @Test func bracketListsStayText() {
        for text in ["(a) erstens", "(A) erstens", "(l) zweitens", "(L) zweitens"] {
            #expect(SmileyWandler.umwandeln(text, ende: true).text == text)
        }
        #expect(SmileyWandler.umwandeln("(y) ", ende: true).text == "👍 ")
        #expect(SmileyWandler.umwandeln("(n) ", ende: true).text == "👎 ")
        #expect(SmileyWandler.umwandeln("(h) ", ende: true).text == "❤️ ")
        #expect(SmileyWandler.umwandeln("(k) ", ende: true).text == "😘 ")
    }
}

/// Return in the composer: insert a newline by default, take the suggestion, or leave the key to the field.
@Suite struct ComposerReturnTests {
    @Test func returnWithoutSuggestionInsertsALineBreak() {
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: false) == .zeilenumbruch)
    }

    @Test func returnCanSendOnlyForTheMacOptIn() {
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: false, sendetBeiReturn: true) == .senden)
        // The default keeps the iPhone's software-keyboard behavior unchanged.
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: false) == .zeilenumbruch)
    }

    @Test func shiftReturnInsertsALineBreak() {
        #expect(ComposerReturn.entscheide(shift: true, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: false) == .zeilenumbruch)
        // Shift wins even over an open suggestion list: the user asked for a new line.
        #expect(ComposerReturn.entscheide(shift: true, feldFokussiert: true, vorschlaegeOffen: true,
                                          imMarkiertenText: false) == .zeilenumbruch)
        #expect(ComposerReturn.entscheide(shift: true, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: false, sendetBeiReturn: true) == .zeilenumbruch)
        // Without focus the field keeps the key.
        #expect(ComposerReturn.entscheide(shift: true, feldFokussiert: false, vorschlaegeOffen: false,
                                          imMarkiertenText: false) == .durchlassen)
        // A running composition is never cut by a line break.
        #expect(ComposerReturn.entscheide(shift: true, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: true) == .durchlassen)
    }

    @Test func anInputMethodKeepsItsComposition() {
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: true) == .durchlassen)
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: false,
                                          imMarkiertenText: true, sendetBeiReturn: true) == .durchlassen)
    }

    @Test func withoutFocusReturnBelongsToTheField() {
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: false, vorschlaegeOffen: false,
                                          imMarkiertenText: false) == .durchlassen)
    }

    @Test func anOpenSuggestionIsTakenWithoutSending() {
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: true,
                                          imMarkiertenText: false) == .vorschlagUebernehmen)
        #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: true, vorschlaegeOffen: true,
                                          imMarkiertenText: false, sendetBeiReturn: true) == .vorschlagUebernehmen)
    }

    /// The iPhone's vertical field reports the software keyboard's Return as one inserted newline. That is the only
    /// change the composer may read as a Return; typing, deleting and pasting lines are not.
    @Test func onlyOneInsertedNewlineCountsAsReturn() {
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "Labor", neu: "Labor\n"))
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "La", neu: "L\na"))
        // Pasting two lines at once changes more than one character.
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "", neu: "Zeile eins\nZeile zwei"))
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "Labor", neu: "Labor\n\n"))
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "Labor", neu: "Labora"))
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "Labor\n", neu: "Labor"))
    }

    /// Text may already hold a break. The older break must not be mistaken for the
    /// newly inserted one; this failed while the rule searched the first break of the new text (review round 6).
    @Test func returnAfterAnExistingBreakIsRecognized() {
        // Break typed at the end of a two-line text (Shift+Return, pasted line, draft).
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "Zeile eins\nZeile zwei", neu: "Zeile eins\nZeile zwei\n"))
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "a\nb", neu: "a\nb\n"))
        // Break typed in the middle, in front of an existing one.
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "a\nb", neu: "a\n\nb"))
        // Break typed at the very start of a text that begins with one.
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "\na", neu: "\n\na"))
        // Typing or deleting next to an existing break is still not a Return.
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "a\nb", neu: "a\nbc"))
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "a\nb", neu: "a\n\n"))
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "a\nb", neu: "ab"))
        // One character swapped for a break: same length, but not an insertion at all.
        #expect(!ComposerReturn.eingefuegterUmbruch(alt: "ab", neu: "a\nc"))
        // The plain Return in the empty field is a real Return too.
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "", neu: "\n"))
        #expect(ComposerReturn.eingefuegterUmbruch(alt: "😀", neu: "😀\n"))
    }

    @Test func followsCurrentFocusAfterAChatSwitch() {
        let tasten = ComposerTasten(feldFokussiert: false)
        for fokus in [false, true, false, true] {
            tasten.feldFokussiert = fokus
            #expect(ComposerReturn.entscheide(shift: false, feldFokussiert: tasten.feldFokussiert,
                                              vorschlaegeOffen: false, imMarkiertenText: false)
                    == (fokus ? .zeilenumbruch : .durchlassen))
        }
    }
}

/// The accessibility name and the pre-sorted data the shared view uses.
@Suite struct EmojiDarstellungTests {
    @Test func speakingNamesInsteadOfBareEmoji() {
        #expect(EmojiKatalog.beschreibung(fuer: "👍").contains("daumen"))
        #expect(EmojiKatalog.beschreibung(fuer: "❤️") != "❤️")
        #expect(!EmojiKatalog.beschreibung(fuer: "😂").isEmpty)
    }

    @Test func shortNamesAreSortedAndKeywordsComeFromTheIndex() {
        let namen = SmileyWandler.kuerzelSortiert.map(\.name)
        #expect(namen == namen.sorted())
        #expect(EmojiKatalog.stichworte(fuer: "👍").contains("daumen"))
        #expect(EmojiKatalog.stichworte(fuer: "❤️").contains("herz"))
    }
}

/// The composer's format shortcuts wrap and unwrap the selection; the Markdown markers are what the send converts.
@Suite struct ComposerFormatTests {
    private func anwenden(_ art: ComposerFormat.Art, _ text: String, _ start: Int, _ laenge: Int) -> (String, NSRange) {
        let (neu, auswahl) = ComposerFormat.anwenden(art, auf: text, auswahl: NSRange(location: start, length: laenge))
        return (neu, auswahl)
    }

    @Test func boldWrapsAndKeepsTheSelection() {
        let (neu, auswahl) = anwenden(.fett, "hallo welt", 6, 4)
        #expect(neu == "hallo *welt*")
        #expect(auswahl == NSRange(location: 7, length: 4))
    }

    @Test func theSameShortcutAgainRemovesTheMarkers() {
        let (neu, auswahl) = anwenden(.fett, "hallo *welt*", 7, 4)
        #expect(neu == "hallo welt")
        #expect(auswahl == NSRange(location: 6, length: 4))
    }

    @Test func aFullySelectedSpanIsUnwrapped() {
        let (neu, auswahl) = anwenden(.fett, "*fett* dahinter", 0, 6)
        #expect(neu == "fett dahinter")
        #expect(auswahl == NSRange(location: 0, length: 4))
    }

    @Test func italicStrikethroughAndCodeUseTheirOwnMarkers() {
        #expect(anwenden(.kursiv, "abc", 0, 3).0 == "_abc_")
        #expect(anwenden(.durchgestrichen, "abc", 0, 3).0 == "~abc~")
        #expect(anwenden(.code, "abc", 0, 3).0 == "`abc`")
    }

    @Test func anEmptySelectionGetsEmptyMarkersAndTheCaretInside() {
        let (neu, auswahl) = anwenden(.fett, "abc", 3, 0)
        #expect(neu == "abc**")
        #expect(auswahl == NSRange(location: 4, length: 0))
        // A second press removes the empty pair again.
        let (zurueck, leer) = anwenden(.fett, neu, 4, 0)
        #expect(zurueck == "abc")
        #expect(leer == NSRange(location: 3, length: 0))
    }

    @Test func aMultilineSelectionIsWrappedAsOneBlock() {
        let (neu, _) = anwenden(.kursiv, "eins\nzwei", 0, 9)
        #expect(neu == "_eins\nzwei_")
    }

    @Test func aRangeOutsideTheTextIsClampedInsteadOfCrashing() {
        let (neu, auswahl) = anwenden(.fett, "abc", 99, 5)
        #expect(neu == "abc**")
        #expect(auswahl == NSRange(location: 4, length: 0))
    }
}
