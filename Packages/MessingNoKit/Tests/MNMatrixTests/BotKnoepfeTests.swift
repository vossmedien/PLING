import Foundation
import MNCore
import Testing
@testable import MNMatrix

// Invented lab events in the shape the patched bridges write (bridges/mautrix-telegram-botbuttons,
// bridges/mautrix-whatsapp-botbuttons); no real chat content.

private let telegramInline = #"""
{"type":"m.room.message","event_id":"$bot1","content":{"msgtype":"m.text",
 "body":"Wetter für morgen?\n\n[1] Ja   [2] Nein\n[3] Karte   [4] Code   [5] Teilen",
 "fi.mau.telegram.bot_buttons":{"keyboard":"inline","fallback":"[1] Ja   [2] Nein\n[3] Karte   [4] Code   [5] Teilen",
  "rows":[[{"number":1,"type":"callback","text":"Ja"},{"number":2,"type":"callback","text":"Nein"}],
          [{"number":3,"type":"url","text":"Karte","url":"https://example.org/karte"},
           {"number":4,"type":"copy","text":"Code","copy_text":"AB12"},
           {"number":5,"type":"unsupported","text":"Teilen"}]]}}}
"""#

private let telegramEdit = #"""
{"type":"m.room.message","content":{"msgtype":"m.text","body":"* Danke!",
 "m.new_content":{"msgtype":"m.text","body":"Danke!\n\n[1] Nochmal",
  "fi.mau.telegram.bot_buttons":{"keyboard":"inline","fallback":"[1] Nochmal",
   "rows":[[{"number":1,"type":"callback","text":"Nochmal"}]]}},
 "m.relates_to":{"rel_type":"m.replace","event_id":"$bot1"}}}
"""#

private let telegramEditOhneKnoepfe = #"""
{"type":"m.room.message","content":{"msgtype":"m.text","body":"* Erledigt",
 "fi.mau.telegram.bot_buttons":{"keyboard":"inline","rows":[[{"number":1,"type":"callback","text":"Alt"}]]},
 "m.new_content":{"msgtype":"m.text","body":"Erledigt"},
 "m.relates_to":{"rel_type":"m.replace","event_id":"$bot1"}}}
"""#

private let telegramAntwort = #"""
{"content":{"msgtype":"m.text","body":"Menü\n\n[1] Start   [2] Hilfe",
 "fi.mau.telegram.bot_buttons":{"keyboard":"reply","single_use":true,"fallback":"[1] Start   [2] Hilfe",
  "rows":[[{"number":1,"type":"text","text":"Start"},{"number":2,"type":"text","text":"Hilfe"}]]}}}
"""#

private let telegramVerbergen = #"""
{"content":{"msgtype":"m.text","body":"Tschüss","fi.mau.telegram.bot_buttons":{"keyboard":"reply","hide":true,"rows":[]}}}
"""#

private let whatsappListe = #"""
{"content":{"msgtype":"m.text","body":"Bestellung\n#### Menü\n* Essen\n  * Pizza: groß",
 "fi.mau.whatsapp.bot_buttons":{"keyboard":"list","title":"Menü","fallback":"#### Menü\n* Essen\n  * Pizza: groß",
  "rows":[[{"number":1,"type":"text","text":"Pizza","description":"groß","section":"Essen"}],
          [{"number":2,"type":"text","text":"Suppe","section":"Essen"}]]}}}
"""#

private func nachricht(_ id: String, eigen: Bool, text: String, tastatur: BotTastatur? = nil) -> ChatMessage {
    ChatMessage(id: id, eventID: "$" + id, senderID: eigen ? "@ich:mn.test" : "@telegrambot_1:mn.test",
                senderName: eigen ? "Du" : "Bot", body: text, kind: .text, timestamp: Date(timeIntervalSince1970: 0),
                isOwn: eigen, botTastatur: tastatur)
}

@Suite struct BotKnoepfeTests {
    @Test func telegramInlineWirdGelesen() throws {
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: telegramInline))
        #expect(tastatur.netz == .telegram)
        #expect(tastatur.art == .inline)
        #expect(tastatur.reihen.map { $0.map(\.nummer) } == [[1, 2], [3, 4, 5]])
        #expect(tastatur.knoepfe[2].url == URL(string: "https://example.org/karte"))
        #expect(tastatur.knoepfe[3].kopierText == "AB12")
        #expect(BotKnoepfe.textOhneErsatz("Wetter für morgen?\n\n" + tastatur.ersatztext!, tastatur: tastatur)
                == "Wetter für morgen?")
    }

    @Test func aktionenJeKnopfart() throws {
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: telegramInline))
        let k = tastatur.knoepfe
        #expect(BotKnoepfe.aktion(k[0], tastatur: tastatur, eventID: "$bot1") == .nummerAntworten(nummer: 1, aufEvent: "$bot1"))
        #expect(BotKnoepfe.aktion(k[0], tastatur: tastatur, eventID: nil) == .keine)
        #expect(BotKnoepfe.aktion(k[2], tastatur: tastatur, eventID: "$bot1") == .oeffnen(URL(string: "https://example.org/karte")!))
        #expect(BotKnoepfe.aktion(k[3], tastatur: tastatur, eventID: "$bot1") == .kopieren("AB12"))
        #expect(BotKnoepfe.aktion(k[4], tastatur: tastatur, eventID: "$bot1") == .keine)
    }

    @Test func gefaehrlicheLinksBleibenZu() throws {
        let json = #"{"content":{"fi.mau.telegram.bot_buttons":{"rows":[[{"number":1,"type":"url","text":"X","url":"javascript:alert(1)"},{"number":2,"type":"url","text":"F","url":"file:///etc/passwd"}]]}}}"#
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: json))
        #expect(tastatur.knoepfe.allSatisfy { $0.art == .nichtUnterstuetzt && $0.url == nil })
    }

    @Test func bearbeitungErsetztKnoepfe() throws {
        let neu = try #require(BotKnoepfe.tastatur(inEvent: telegramEdit))
        #expect(neu.knoepfe.map(\.text) == ["Nochmal"])
        // An edit without buttons in `m.new_content` removed them, even with stale keys at the top.
        #expect(BotKnoepfe.tastatur(inEvent: telegramEditOhneKnoepfe) == nil)
    }

    @Test func ohneKnoepfeKeinModell() {
        #expect(BotKnoepfe.tastatur(inEvent: #"{"content":{"msgtype":"m.text","body":"Hallo"}}"#) == nil)
        #expect(BotKnoepfe.tastatur(inEvent: nil) == nil)
        #expect(BotKnoepfe.tastatur(inEvent: "kein json bot_buttons") == nil)
    }

    @Test func antworttastaturGiltBisVerbergenOderEinmalGebraucht() throws {
        let menue = try #require(BotKnoepfe.tastatur(inEvent: telegramAntwort))
        let weg = try #require(BotKnoepfe.tastatur(inEvent: telegramVerbergen))
        #expect(menue.art == .antwort && menue.einmalig)
        #expect(BotKnoepfe.aktion(menue.knoepfe[0], tastatur: menue, eventID: "$x") == .textSenden("Start"))
        let bot = nachricht("a", eigen: false, text: "Menü", tastatur: menue)
        let spaeterBot = nachricht("b", eigen: false, text: "Noch was")
        #expect(BotKnoepfe.aktiveAntworttastatur([bot, spaeterBot])?.nachricht.id == "a")
        #expect(BotKnoepfe.aktiveAntworttastatur([bot, nachricht("c", eigen: true, text: "Start")]) == nil)
        #expect(BotKnoepfe.aktiveAntworttastatur([bot, nachricht("d", eigen: false, text: "Tschüss", tastatur: weg)]) == nil)
    }

    @Test func whatsappListeUndBenutzterKnopf() throws {
        let liste = try #require(BotKnoepfe.tastatur(inEvent: whatsappListe))
        #expect(liste.netz == .whatsapp && liste.art == .liste && liste.titel == "Menü")
        #expect(liste.knoepfe[0].beschreibung == "groß" && liste.knoepfe[0].abschnitt == "Essen")
        #expect(BotKnoepfe.textOhneErsatz("Bestellung\n" + liste.ersatztext!, tastatur: liste) == "Bestellung")
        let bot = nachricht("w", eigen: false, text: "Bestellung", tastatur: liste)
        #expect(BotKnoepfe.benutzterKnopf(bot, in: [bot]) == nil)
        #expect(BotKnoepfe.benutzterKnopf(bot, in: [bot, nachricht("x", eigen: true, text: "Suppe")])?.nummer == 2)
    }

    @Test func whatsappErsatzVerschwindetAuchNachDerBereinigung() throws {
        let json = #"{"content":{"fi.mau.whatsapp.bot_buttons":{"keyboard":"inline","fallback":"<Ja> - <Nein>\nUse the WhatsApp app to click buttons","rows":[[{"number":1,"type":"text","text":"Ja"},{"number":2,"type":"text","text":"Nein"}]]}}}"#
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: json))
        let gezeigt = SDKMapping.cleanBody("Termin morgen?\n\n<Ja> - <Nein>\nUse the WhatsApp app to click buttons")
        #expect(BotKnoepfe.textOhneErsatz(gezeigt, tastatur: tastatur) == "Termin morgen?")
    }

    @Test func knoepfeNurVomGhostDesEigenenNetzes() throws {
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: telegramInline))
        #expect(BotKnoepfe.nurVonBridge(tastatur, absender: "@telegram_42:mn.test", eigeneID: "@ich:mn.test") != nil)
        #expect(BotKnoepfe.nurVonBridge(tastatur, absender: "@mallory:mn.test", eigeneID: "@ich:mn.test") == nil)
        #expect(BotKnoepfe.nurVonBridge(tastatur, absender: "@whatsapp_42:mn.test", eigeneID: "@ich:mn.test") == nil)
        #expect(BotKnoepfe.nurVonBridge(tastatur, absender: "@telegram_42:fremd.test", eigeneID: "@ich:mn.test") == nil)
    }

    @Test func bildunterschriftOhneKnopfabsatz() throws {
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: telegramInline))
        let html = "Foto<p data-telegram-bot-buttons><b>[1]</b> Ja &nbsp; <b>[2]</b> Nein</p>"
        #expect(BotKnoepfe.htmlOhneErsatz(html, tastatur: tastatur) == "Foto")
        #expect(BotKnoepfe.htmlOhneErsatz(html, tastatur: nil) == html)
    }

    @Test func bildunterschriftMitLinkKnopfOhneKnopfliste() throws {
        let tastatur = try #require(BotKnoepfe.tastatur(inEvent: telegramInline))
        let html = #"Foto<p data-telegram-bot-buttons><b>[1]</b> Ja &nbsp; <a href="https://example.org">[2] Karte</a></p>"#
        let ergebnis = try #require(MedienUnterschrift.erkenne(
            filename: "foto.jpg", body: "Foto\n\n[1] Ja   [2] Karte",
            formatiert: BotKnoepfe.htmlOhneErsatz(html, tastatur: tastatur), istHTML: true))
        #expect(!ergebnis.text.contains("[2]"))
        #expect(!ergebnis.text.contains("Karte"))
    }

    @Test func knopfDruckTraegtNummerUndText() throws {
        let inhalt = BotKnopfDruck.inhalt(nummer: 2, text: "Nein", aufEvent: "$bot1")
        #expect(inhalt["body"] as? String == "2")
        let data = try JSONSerialization.data(withJSONObject: ["content": inhalt])
        #expect(BotKnopfDruck.text(inEvent: String(data: data, encoding: .utf8)) == "Nein")
        #expect(BotKnopfDruck.text(inEvent: #"{"content":{"body":"2"}}"#) == nil)
    }

    @Test func jederTextStehtAufDeutschUndEnglisch() {
        for schluessel in BotKnopfText.schluessel {
            let de = BotKnopfText.wert(schluessel, sprache: Locale(identifier: "de_DE"))
            let en = BotKnopfText.wert(schluessel, sprache: Locale(identifier: "en_US"))
            #expect(de != schluessel && !de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(en != schluessel && !en.isEmpty, "Englisch fehlt: \(schluessel)")
        }
    }
}
