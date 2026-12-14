import Foundation
import MNCore
import Testing
@testable import MNMatrix

/// Nutzerbefund 8.11.: ein Instagram-Reel kommt als Video mit der Bridge-Unterschrift
/// `[https://www.instagram.com/reel/ID/](https://www.instagram.com/reel/ID/?igsh=…)`. Die Bridge (mautrix-meta
/// `igconv/xma.go`, `wrapXMACaption`) schickt dazu `formatted_body` mit `<a href="voller Link">Link ohne Query</a>`.
/// Erfundene Daten; keine echte Nachricht.
@Suite struct LinkTextTests {
    static let reel = "https://www.instagram.com/reel/ABC123xyz/"
    static let reelVoll = "https://www.instagram.com/reel/ABC123xyz/?igsh=ERFUNDEN"
    static let markdown = "[\(reel)](\(reelVoll))"
    static let html = "<p><a href=\"\(reelVoll)\">\(reel)</a></p>"

    @Test func listenVorschauZeigtDenLinkEinmalOhneMarkdown() {
        #expect(SDKMapping.preview(.video("reel.mp4"), body: "reel.mp4", caption: Self.markdown)
                == "🎬 \(Self.reel)")
    }

    @Test func vorschauMitAnderemLinktextZeigtNurDenText() {
        #expect(SDKMapping.preview(.text, body: "Schau [hier](https://example.invalid/a?x=1) rein")
                == "Schau example.invalid: hier rein")
    }

    @Test func unterschriftNimmtDasFormattedBodyStattDesMarkdownBodys() throws {
        let ergebnis = try #require(MedienUnterschrift.erkenne(
            filename: "reel.mp4", body: Self.markdown, formatiert: Self.html, istHTML: true))
        #expect(ergebnis.text == Self.reel)
    }

    @Test func unterschriftOhneHTMLBereinigtDasMarkdown() throws {
        let ergebnis = try #require(MedienUnterschrift.erkenne(filename: "reel.mp4", body: Self.markdown))
        #expect(ergebnis.text == Self.reel)
    }

    @Test func reelNurAlsLinkIstKeineUnterschriftSondernEinOriginalLink() throws {
        let ergebnis = try #require(MedienUnterschrift.erkenne(
            filename: "reel.mp4", body: Self.markdown, formatiert: Self.html, istHTML: true))
        // Der Link ohne Tracking-Parameter (igsh) genügt zum Öffnen.
        #expect(ergebnis.originalLink?.url == URL(string: Self.reel))
        #expect(ergebnis.originalLink?.titel == "In Instagram öffnen")
    }

    @Test func titelMitLinkBleibtEineEchteUnterschrift() throws {
        let html = "<strong>Schöner Titel</strong><p><a href=\"\(Self.reelVoll)\">\(Self.reel)</a></p>"
        let ergebnis = try #require(MedienUnterschrift.erkenne(
            filename: "reel.mp4", body: "x", formatiert: html, istHTML: true))
        #expect(ergebnis.originalLink == nil)
        #expect(ergebnis.text.contains("Schöner Titel"))
        #expect(!ergebnis.text.contains("]("))
        #expect(ergebnis.text == "Schöner Titel\n\(Self.reel)")
    }

    @Test func einFremderLinkAlsUnterschriftBleibtStehen() throws {
        let ergebnis = try #require(MedienUnterschrift.erkenne(filename: "v.mp4", body: "https://example.invalid/clip"))
        #expect(ergebnis.originalLink == nil)
        #expect(ergebnis.text == "https://example.invalid/clip")
    }

    @Test func anderesLinkTextBleibtEinLinkMitSichtbaremZielhost() {
        #expect(LinkText.teile("Schau [hier](https://example.invalid/a) rein") == [
            .text("Schau "), .text("\u{2066}example.invalid\u{2069}: "),
            .link(text: "\u{2068}hier\u{2069}", url: URL(string: "https://example.invalid/a")!), .text(" rein"),
        ])
        #expect(LinkText.klar("Schau [hier](https://evil.example/x) rein") == "Schau evil.example: hier rein")
        #expect(LinkText.vereinfacht("[hier](https://example.invalid/a)") == "[hier](https://example.invalid/a)")
    }

    @Test func gleicherLinkOhneSchemaSlashUndTrackingIstEinLink() {
        #expect(LinkText.vereinfacht("[https://example.invalid/a](https://www.example.invalid/a/?utm_source=x)") == "https://example.invalid/a")
        // Ohne ausgeschriebenes Schema bliebe nach dem Zusammenfassen ein http-Link: der Link bleibt, https bleibt.
        #expect(LinkText.vereinfacht("[example.invalid/a](https://example.invalid/a)") == "[example.invalid/a](https://example.invalid/a)")
        #expect(LinkText.vereinfacht("[http://example.invalid/a](https://example.invalid/a)") == "[http://example.invalid/a](https://example.invalid/a)")
        #expect(!LinkText.gleich("https://example.invalid/w?v=1", "https://example.invalid/w?v=2"))
    }

    @Test func nurWebZieleWerdenZuLinks() {
        #expect(LinkText.teile("[x](javascript:alert(1))") == [.text("[x](javascript:alert(1))")])
        #expect(LinkText.klar("Noch [ein Satz] (ohne Link)") == "Noch [ein Satz] (ohne Link)")
    }

    @Test func mitteilungsTextHatKeinMarkdown() {
        let inhalt: [String: Any] = ["msgtype": "m.video", "body": Self.markdown]
        #expect(Mitteilungsereignis.text(content: inhalt) == Self.reel)
    }

    @Test func linktextDerWieEineAdresseAussiehtUndAbweichtIstKeinLink() {
        for eingabe in ["[bank.de](https://evil.example)", "[https://a.de](https://b.de)", "[a.de](https://a.de@evil.example)"] {
            let teile = LinkText.teile(eingabe)
            #expect(!teile.contains { if case .link = $0 { true } else { false } }, "\(eingabe)")
        }
        #expect(LinkText.klar("[bank.de](https://evil.example)") == "bank.de (https://evil.example)")
        #expect(LinkText.klar("[a.de](https://a.de@evil.example)").contains("a.de@evil.example"))
    }

    @Test func nurEindeutigeTrackerFallenWeg() {
        #expect(!LinkText.gleich("https://github.com/o/r/blob/x", "https://github.com/o/r/blob/x?ref=dev"))
        #expect(!LinkText.gleich("https://example.invalid/a", "https://example.invalid/a#teil"))
        #expect(!LinkText.gleich("https://example.invalid/a", "https://example.invalid:8443/a"))
        #expect(LinkText.gleich("https://example.invalid/a", "https://example.invalid/a?fbclid=1&utm_medium=x"))
    }

    @Test func unvollstaendigeEingabeLaeuftLinear() {
        let dauer = ContinuousClock()
        for muster in ["[a](http://", "[[[[", "[a](https://x.de/", "<a href=\"x\">", "<a ", "</a"] {
            let wiederholt = String(repeating: muster, count: 65_536 / muster.count)
            let t = dauer.measure {
                _ = LinkText.teile(wiederholt)
                _ = LinkText.markdown(html: wiederholt)
                _ = LinkText.klar(wiederholt)
            }
            #expect(t < .milliseconds(500), "\(muster): \(t)")
            // Knapp unter der Grenze wird noch gescannt und muss trotzdem schnell sein.
            let knapp = String(wiederholt.prefix(LinkText.grenze - 8))
            let t2 = dauer.measure {
                _ = LinkText.teile(knapp)
                _ = LinkText.markdown(html: knapp)
            }
            #expect(t2 < .milliseconds(500), "\(muster) knapp: \(t2)")
        }
    }

    @Test func richtungszeichenImLinktextWirkenNichtAufDenHost() {
        let eingabe = "[\u{202E}Konto \u{202D}\u{2067}pruefen\u{202C}](https://evil.example)"
        let teile = LinkText.teile(eingabe)
        let alles = teile.map { teil -> String in
            switch teil {
            case .text(let s): s
            case .link(let s, _): s
            }
        }.joined()
        for z in ["\u{202E}", "\u{202D}", "\u{2067}", "\u{202C}"] { #expect(!alles.contains(z)) }
        #expect(teile.first == .text("\u{2066}evil.example\u{2069}: "))
        #expect(teile.contains(.link(text: "\u{2068}Konto pruefen\u{2069}", url: URL(string: "https://evil.example")!)))
        // Auch der Linktext einer Adresse wird gesäubert und isoliert.
        #expect(LinkText.teile("[\u{202E}bank.de](https://evil.example)") == [.text("\u{2068}bank.de\u{2069} (https://evil.example)")])
        // Über HTML kommt dasselbe an.
        let md = LinkText.markdown(html: "<a href=\"https://evil.example\">&#8238;ed.knab</a>")
        #expect(!LinkText.teile(md).map { "\($0)" }.joined().contains("\u{202E}"))
    }

    @Test func derEchteHostStehtVorDemVorgetaeuschten() {
        let teile = LinkText.teile("[Login (bank.de)](https://evil.example)")
        #expect(teile.first == .text("\u{2066}evil.example\u{2069}: "))
        #expect(LinkText.klar("[Login (bank.de)](https://evil.example)") == "evil.example: Login (bank.de)")
    }

    @Test func einLangerLinktextSchiebtDenHostNichtHinaus() {
        let lang = String(repeating: "Ihre Sparkasse bittet um Bestätigung ", count: 25)
        #expect(LinkText.klar("[\(lang)](https://evil.example)").hasPrefix("evil.example: Ihre Sparkasse"))
    }

    @Test func langesHTMLInDerUnterschriftFaelltAufDenBodyZurueck() throws {
        let lang = String(repeating: "Wort ", count: 3000)
        let ergebnis = try #require(MedienUnterschrift.erkenne(
            filename: "v.mp4", body: lang, formatiert: "<p>\(lang)</p>", istHTML: true))
        #expect(ergebnis.text == lang)
    }

    @Test func klartextKuerztMitAuslassungOhneTagrestUndNachDemAntwortzitat() {
        let zitat = "<mx-reply>" + String(repeating: "zitiert ", count: 2000) + "</mx-reply>"
        let antwort = "<p>Meine Antwort</p>"
        #expect(Mitteilungsereignis.klartext(html: zitat + antwort) == "Meine Antwort")
        let lang = String(repeating: "Wort ", count: 1700) + "<a href=\"https://x.invalid/"
        let ergebnis = Mitteilungsereignis.klartext(html: lang)
        #expect(ergebnis.hasSuffix("…"))
        #expect(!ergebnis.contains("<a"))
    }

    @Test func langerHostWirdVonLinksGekuerztUndBehaeltDieEchteDomain() {
        let host = String(repeating: "login.", count: 30) + "evil.example"
        let klar = LinkText.klar("[Konto](https://\(host))")
        #expect(klar.hasPrefix("…"))
        #expect(klar.hasPrefix("…") && klar.contains(".evil.example: Konto"))
        #expect(klar.count < 100)
    }

    @Test func derHostStehtInEinemLinksNachRechtsIsolat() {
        let teile = LinkText.teile("\u{202E}Vorsicht [Konto](https://evil.example)")
        #expect(teile.contains(.text("\u{2066}evil.example\u{2069}: ")))
        #expect(!LinkText.klar("[Konto](https://evil.example)").contains("\u{2066}"))
    }

    /// Nutzerbefund 16.11.: ein geteilter Kurzvideo-Link mit Begleittext. Import und Link-Erkennung behalten beides,
    /// ob der Text vor, nach oder unter dem Link steht; die Ansicht macht aus dem `.text`-Teil den klickbaren Link.
    /// Erfundene Daten.
    @Test(arguments: ["zu verkaufen https://example.invalid/shorts/A1b2C3?si=ERFUNDEN",
                      "https://example.invalid/shorts/A1b2C3?si=ERFUNDEN zu verkaufen",
                      "https://example.invalid/shorts/A1b2C3?si=ERFUNDEN\nzu verkaufen"])
    func textUndLinkBleibenVollstaendig(_ body: String) {
        let sauber = SDKMapping.cleanBody(body)
        #expect(sauber == body)
        #expect(LinkText.teile(sauber) == [.text(body)])
        #expect(SDKMapping.preview(.text, body: body) == body)
    }

    // MARK: #86 – jede Adresse antippbar (erfundene Adressen)

    private func ziele(_ text: String) -> [String] { LinkText.erkannt(text).map(\.url.absoluteString) }

    @Test func adresseOhneSchemaMailUndTelefonWerdenLinks() {
        let text = "Infos auf www.example.com, Fragen an info@example.com oder +49 30 1234567."
        let gefunden = ziele(text)
        // macOS 27 completes a bare `www.` address with https, earlier systems with http; both open the page.
        #expect(gefunden.contains { $0.hasPrefix("http://www.example.com") || $0.hasPrefix("https://www.example.com") })
        #expect(gefunden.contains("mailto:info@example.com"))
        #expect(gefunden.contains("tel:+49301234567"))
        // Der sichtbare Bereich ist genau die Adresse, nicht der Satz.
        let telefon = LinkText.erkannt(text).first { $0.url.scheme == "tel" }
        #expect(telefon.map { String(text[$0.bereich]) } == "+49 30 1234567")
    }

    @Test func fremdeSchemataUndKurzeZahlenWerdenKeineLinks() {
        #expect(ziele("javascript:alert(1)").isEmpty)
        #expect(ziele("Treffen um 14:30, Raum 12").isEmpty)
    }

    @Test func linkImHTMLDessenZielDerBodyNichtNenntBleibtAntippbar() {
        let body = "Mehr dazu hier"
        let html = "Mehr dazu <a href=\"https://example.com/a?b=1&amp;c=2\">hier</a>"
        let text = LinkText.text(body: body, html: html)
        let links = LinkText.teile(text).compactMap { teil -> URL? in
            if case .link(_, let url) = teil { return url }
            return nil
        }
        #expect(links.map(\.absoluteString) == ["https://example.com/a?b=1&c=2"])
    }

    @Test func bodyMitDemselbenZielBleibtUnveraendert() {
        let body = "Siehe https://example.com/a"
        #expect(LinkText.text(body: body, html: "Siehe <a href=\"https://example.com/a\">https://example.com/a</a>") == body)
        #expect(LinkText.text(body: "Klick", html: "<a href=\"javascript:alert(1)\">Klick</a>") == "Klick")
        #expect(LinkText.text(body: body, html: nil) == body)
    }

    @Test func mailUndTelefonAnkerZeigenIhreAdresseUndWerdenErkannt() {
        let mail = LinkText.text(body: "Schreib uns", html: "<a href=\"mailto:info@example.com?subject=Hi\">Schreib uns</a>")
        #expect(mail == "Schreib uns (info@example.com)")
        #expect(ziele(mail) == ["mailto:info@example.com"])
        let tel = LinkText.text(body: "Anrufen", html: "<a href=\"tel:+4930123456\">Anrufen</a>")
        #expect(tel == "Anrufen (+4930123456)")
        #expect(ziele(tel) == ["tel:+4930123456"])
        // Steht die Adresse schon als Text da, bleibt sie einmal.
        #expect(LinkText.text(body: "info@example.com", html: "<a href=\"mailto:info@example.com\">info@example.com</a>")
                == "info@example.com")
    }

    @Test func erwaehnungUndAntwortzitatSchaltenNichtAufHTML() {
        let erwaehnung = "<a href=\"https://matrix.to/#/@whatsapp_4917012345:labor.invalid\">Max</a> hallo"
        #expect(LinkText.text(body: "Max hallo", html: erwaehnung) == "Max hallo")
        let zitat = "<mx-reply><blockquote><a href=\"https://matrix.to/#/!r:x/$e\">In reply to</a></blockquote></mx-reply>Ja"
        #expect(LinkText.text(body: "Ja", html: zitat) == "Ja")
        // Mit einem echten fehlenden Link bleibt die Erwähnung ihr Name, kein matrix.to-Link.
        let gemischt = LinkText.text(body: "Max schau hier",
                                     html: erwaehnung.replacingOccurrences(of: " hallo", with: " schau <a href=\"https://example.com/x\">hier</a>"))
        #expect(!gemischt.contains("matrix.to"))
        #expect(gemischt.contains("](https://example.com/x)"))
    }

    @Test func durchwahlUndBlosseZiffernfolgen() {
        #expect(LinkText.telefonZiel("+49 30 1234567;12")?.absoluteString == "tel:+49301234567")
        #expect(LinkText.telefonZiel("030 1234567")?.absoluteString == "tel:0301234567")
        #expect(LinkText.telefonZiel("123456789") == nil)
        #expect(ziele("Bestellnr. 123456789").isEmpty)
    }

    @Test func linkOhnePunktImHostBleibtErhalten() {
        let text = LinkText.text(body: "Siehe hier", html: "Siehe <a href=\"https://intranet/x\">hier</a>")
        #expect(text.contains("](https://intranet/x)"))
    }

    @Test func erkanntCacheLiefertIdentischeFundeUndVertraegtKanonischeVarianten() {
        let zusammengesetzt = "Caf\u{00E9} https://example.invalid/cache-test"
        let zerlegt = "Cafe\u{0301} https://example.invalid/cache-test"
        #expect(zusammengesetzt == zerlegt)

        let erste = LinkText.erkannt(zusammengesetzt)
        #expect(LinkText.istErkanntGecacht(zusammengesetzt))
        let zweite = LinkText.erkannt(zusammengesetzt)
        #expect(erste == zweite)
        #expect(erste.map { String(zusammengesetzt[$0.bereich]) } == ["https://example.invalid/cache-test"])

        let fundZerlegt = LinkText.erkannt(zerlegt)
        #expect(fundZerlegt.map { String(zerlegt[$0.bereich]) } == ["https://example.invalid/cache-test"])

        // Plain German text without `.`, `:`, `@` or 5+ digits takes the fast path without touching NSDataDetector.
        let einfach = "Hallo, wie geht es dir für morgen?"
        #expect(LinkText.erkannt(einfach).isEmpty)
        #expect(!LinkText.istErkanntGecacht(einfach))
    }

    @Test func vorwaermenFuelltCacheFuerKlartextUndMarkdownSegmente() {
        let segment = " oder ruf +49 30 9876543 an."
        let text = "Siehe [hier](https://example.invalid/a)\(segment)"
        LinkText.vorwaermen(text)
        #expect(LinkText.istErkanntGecacht(segment))
        let funde = LinkText.erkannt(segment)
        #expect(funde.map(\.url.absoluteString) == ["tel:+49309876543"])
    }
}
