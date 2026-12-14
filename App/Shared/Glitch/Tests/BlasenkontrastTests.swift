import XCTest

/// WCAG AA for every bubble surface and every accent, dark and light. The test exists because the bubble colours now
/// differ per theme, chat and sender: a new palette or accent must not ship with unreadable text.
nonisolated final class BlasenkontrastTests: XCTestCase {
    private let minimum = GlitchKontrast.minimum

    private func wert(_ farbe: GlitchFarbwert, dunkel: Bool) -> UInt32 { dunkel ? farbe.dunkel : farbe.hell }

    func testTextAufJederEingehendenBlase() {
        for theme in ThemeKatalog.alle {
            for dunkel in [true, false] {
                let farben = theme.farben
                let stil = Blasenstile.fuer(theme: theme.id).fremd
                let text = wert(farben.text, dunkel: dunkel)
                for akzent in ChatAkzent.palette {
                    let fuellung = wert(ChatAkzent.getoent(stil.fuellung, akzent: akzent), dunkel: dunkel)
                    let verhaeltnis = GlitchKontrast.verhaeltnis(text, fuellung)
                    XCTAssertGreaterThanOrEqual(verhaeltnis, minimum,
                        "\(theme.name) \(dunkel ? "dunkel" : "hell"): Text auf eingehender Blase nur \(verhaeltnis)")
                }
            }
        }
    }

    func testTextUndZeitAufDerEigenenBlase() {
        for theme in ThemeKatalog.alle {
            for dunkel in [true, false] {
                let farben = theme.farben
                let stil = Blasenstile.fuer(theme: theme.id).eigen
                let text = wert(farben.text, dunkel: dunkel)
                let meta = wert(farben.metaEigen, dunkel: dunkel)
                for flaeche in [stil.fuellung] {
                    let grund = wert(flaeche, dunkel: dunkel)
                    let textVerhaeltnis = GlitchKontrast.verhaeltnis(text, grund)
                    let metaVerhaeltnis = GlitchKontrast.verhaeltnis(meta, grund)
                    XCTAssertGreaterThanOrEqual(textVerhaeltnis, minimum,
                        "\(theme.name) \(dunkel ? "dunkel" : "hell"): Text auf eigener Blase nur \(textVerhaeltnis)")
                    XCTAssertGreaterThanOrEqual(metaVerhaeltnis, minimum,
                        "\(theme.name) \(dunkel ? "dunkel" : "hell"): Zeit auf eigener Blase nur \(metaVerhaeltnis)")
                }
            }
        }
    }

    func testZeitAufEingehenderBlase() {
        for theme in ThemeKatalog.alle {
            for dunkel in [true, false] {
                let farben = theme.farben
                let stil = Blasenstile.fuer(theme: theme.id).fremd
                let sekundaer = wert(farben.sekundaer, dunkel: dunkel)
                for akzent in ChatAkzent.palette {
                    let fuellung = wert(ChatAkzent.getoent(stil.fuellung, akzent: akzent), dunkel: dunkel)
                    let verhaeltnis = GlitchKontrast.verhaeltnis(sekundaer, fuellung)
                    XCTAssertGreaterThanOrEqual(verhaeltnis, minimum,
                        "\(theme.name) \(dunkel ? "dunkel" : "hell"): Zeit auf eingehender Blase nur \(verhaeltnis)")
                }
            }
        }
    }

    func testAbsenderfarbenAufDemChatgrund() {
        for theme in ThemeKatalog.alle {
            for dunkel in [true, false] {
                let farben = theme.farben
                for hintergrund in [farben.flaeche, farben.liste] {
                    let grund = wert(hintergrund, dunkel: dunkel)
                    for akzent in ChatAkzent.palette {
                        let verhaeltnis = GlitchKontrast.verhaeltnis(wert(akzent, dunkel: dunkel), grund)
                        XCTAssertGreaterThanOrEqual(verhaeltnis, minimum,
                            "\(theme.name) \(dunkel ? "dunkel" : "hell"): Absenderfarbe auf Chatgrund nur \(verhaeltnis)")
                    }
                }
            }
        }
    }

    func testAkzentIstStabilUndUnabhaengigVonDerPlattform() {
        XCTAssertEqual(ChatAkzent.index(fuer: "!raum:server"), ChatAkzent.index(fuer: "!raum:server"))
        XCTAssertNotEqual(ChatAkzent.index(fuer: "!a:server"), ChatAkzent.index(fuer: "!b:server"))
        XCTAssertEqual(ChatAkzent.palette.count, 8)
    }

    func testEmojiUndLinkErkennung() {
        XCTAssertTrue(Nachrichtenart.nurEmoji("🎉"))
        XCTAssertTrue(Nachrichtenart.nurEmoji("🎉❤️🔥"))
        XCTAssertFalse(Nachrichtenart.nurEmoji("Hallo 🎉"))
        XCTAssertFalse(Nachrichtenart.nurEmoji("123"))
        XCTAssertTrue(Nachrichtenart.nurLink("https://example.org/a"))
        XCTAssertFalse(Nachrichtenart.nurLink("Schau: https://example.org/a"))
        XCTAssertFalse(Nachrichtenart.nurLink("Hallo"))
        // Text and link in one message stay a text bubble, also when the text stands on the next line.
        XCTAssertFalse(Nachrichtenart.nurLink("https://example.org/shorts/a1?si=b2\nzu verkaufen"))
        XCTAssertFalse(Nachrichtenart.nurLink("https://example.org/a\tzu verkaufen"))
        XCTAssertTrue(Nachrichtenart.nurLink("  https://example.org/a\n"))
    }
}
