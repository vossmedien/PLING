import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix
@testable import MNPushAbruf

/// Report of 8.11.: a push the system cuts short showed „Neue Nachricht / Neue Nachricht“ although the sender was known
/// early. The extension sets what it knows before decryption and the member look-up; the room's choice still decides
/// what is shown. Invented names only.
@Suite struct MitteilungsFruehTitelTests {
    @Test func absenderZuerstDannGruppeDannPartnerImDirektchat() {
        let gruppe = "WhatsApp · Gruppe · Familie"
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: "Mira", herkunft: gruppe, raumTitel: nil) == "Mira")
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: gruppe, raumTitel: nil) == "Familie")
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: "Signal · Direkt", raumTitel: "Anna") == "Anna")
        // A group name that itself contains the separator stays whole.
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: "Slack · Gruppe · Team · Nord", raumTitel: nil) == "Team · Nord")
    }

    /// The cached name is only the partner of a direct chat: in a group it is some earlier sender, a status feed has none.
    @Test func zwischengespeicherterNameNurImDirektchat() {
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: "WhatsApp · Gruppe · Familie", raumTitel: "Tom") == "Familie")
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: "WhatsApp · Broadcast", raumTitel: "Tom") == nil)
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: nil, raumTitel: "Tom") == nil)
        #expect(MitteilungsPush.fruehTitel(vorschau: .text, absender: nil, herkunft: "Signal · Direkt", raumTitel: nil) == nil)
    }

    /// „Nur ‚Neue Nachricht‘“ sets nothing of the chat; „Nur Absender“ may name it.
    @Test func vorschaustufeGiltAuchFuerDenFruehenTitel() {
        for (absender, herkunft, raum) in [("Mira", "Signal · Direkt", "Mira"), (nil, "WhatsApp · Gruppe · Familie", nil)] as [(String?, String?, String?)] {
            #expect(MitteilungsPush.fruehTitel(vorschau: .nichts, absender: absender, herkunft: herkunft, raumTitel: raum) == nil)
            #expect(MitteilungsPush.fruehTitel(vorschau: .absender, absender: absender, herkunft: herkunft, raumTitel: raum) != nil)
        }
    }

    /// The expiry hands over what is set: the early title survives, the body falls back to the generic line, and the
    /// hand-over cuts it to the room's choice exactly as at a normal end.
    @Test func ablaufGibtDenBestenInhaltAbUndBegrenztIhn() {
        func abgabe(_ vorschau: MitteilungsVorschau) -> MitteilungsPush.Sichtbar {
            let titel = MitteilungsPush.fruehTitel(vorschau: vorschau, absender: "Mira", herkunft: "Signal · Direkt", raumTitel: nil)
            // The push's own generic content with the early title put over it, as the extension does.
            let aktuell = (title: titel ?? MitteilungsPush.fallbackTitle, body: MitteilungsPush.fallbackBody)
            return MitteilungsPush.uebergabe(title: aktuell.title, subtitle: "Signal · Direkt", body: aktuell.body, reaktion: false,
                                             nachricht: true, begrenzen: true, vorschau: vorschau)
        }
        #expect(abgabe(.text) == MitteilungsPush.Sichtbar(title: "Mira", subtitle: "Signal · Direkt", body: "Neue Nachricht"))
        #expect(abgabe(.absender) == MitteilungsPush.Sichtbar(title: "Mira", subtitle: "Signal · Direkt", body: "Neue Nachricht"))
        #expect(abgabe(.nichts) == MitteilungsPush.Sichtbar(title: "Neue Nachricht", subtitle: "", body: ""))
    }

    @Test func cacheTitelGiltOhneEreignisBindungNurAlsName() {
        var eintraege: MitteilungsCache.Eintraege = [:]
        MitteilungsCache.eintragen(&eintraege, roomID: "!r", eventID: "$alt", title: "Anna", body: "Hallo")
        #expect(MitteilungsCache.titel(eintraege, roomID: "!r") == "Anna")
        #expect(MitteilungsCache.titel(eintraege, roomID: "!anders") == nil)
        // The text stays bound to its event.
        #expect(MitteilungsCache.text(eintraege, roomID: "!r", eventID: "$neu") == nil)
    }
}

/// The settings line and the copied diagnosis read the extension's file through one place.
@Suite struct MitteilungsErgebnisseTests {
    @Test func zeileUndDiagnoseKommenAusDerselbenDatei() throws {
        let ziel = FileManager.default.temporaryDirectory.appendingPathComponent("ergebnisse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ziel, withIntermediateDirectories: true)
        #expect(MitteilungsErgebnisse.zeile(ordner: ziel) == nil)
        for wort in [PushErgebnisWort.entschluesselt, .entschluesselt, .frist] {
            PushErgebnisse.halteFest(PushErgebnis(wort: wort, dienst: "signal"), in: ziel)
        }
        #expect(MitteilungsErgebnisse.zeile(ordner: ziel) == "Letzte 3 Mitteilungen: 2 entschlüsselt, 1 Frist")
        #expect(MitteilungsErgebnisse.diagnoseZeilen(ordner: ziel).first == MitteilungsErgebnisse.zeile(ordner: ziel))
    }
}

/// Report of 8.11. (Mac and iPhone): „<Absender> · Neue Nachricht“. The sender is known, the text is missing. Each way
/// there gets its own result word, and a message whose words sit only in `formatted_body` or a poll question has text.
@Suite struct MitteilungsTextLueckenTests {
    private func lies(_ content: [String: Any], type: String = "m.room.message") -> Mitteilungsereignis.Gelesen {
        Mitteilungsereignis.lies(["type": type, "sender": "@signal_1:lab.local", "content": content])
    }

    private func wort(_ vorschau: MitteilungsVorschau, _ e: Mitteilungsereignis.Gelesen?, entschluesselt: Bool = false,
                      cache: Bool = false, geschrieben: Bool = true, fehler: PushErgebnisWort? = nil) -> PushErgebnisWort {
        MitteilungsPush.ergebnis(vorschau: vorschau, ereignis: e, entschluesselt: entschluesselt, zwischengespeichert: cache,
                                 geschrieben: geschrieben, entschluesselungsFehler: fehler)
    }

    @Test func nurFormattedBodyHatText() {
        let e = lies(["msgtype": "m.text", "body": "", "format": "org.matrix.custom.html",
                      "formatted_body": "<p>Treffen um <b>acht</b>?<br>Bis &amp; gleich</p>"])
        #expect(e.body == "Treffen um acht?\nBis & gleich")
        // Without the HTML format marker the field is not trusted as text.
        #expect(lies(["msgtype": "m.text", "body": "", "formatted_body": "<p>x</p>"]).body == nil)
        // A real body always wins over the HTML.
        #expect(lies(["msgtype": "m.text", "body": "Hallo", "format": "org.matrix.custom.html", "formatted_body": "<p>Anders</p>"]).body == "Hallo")
    }

    @Test func umfrageNenntDieFrage() {
        let e = lies(["org.matrix.msc3381.poll.start": ["question": ["org.matrix.msc1767.text": "Pizza?"], "answers": []]],
                     type: "org.matrix.msc3381.poll.start")
        #expect(e.body == "📊 Umfrage: Pizza?")
    }

    @Test func dieVierFaelleHabenEigeneWoerter() {
        let text = lies(["msgtype": "m.text", "body": "Hallo"])
        let bild = lies(["msgtype": "m.image", "body": ""])
        let notiz = lies(["msgtype": "m.notice", "body": ""])
        let chiffre = Mitteilungsereignis.lies(["type": "m.room.encrypted", "sender": "@a:lab", "content": ["ciphertext": "x"]])
        // Choice „Nur Absender“: text withheld on purpose.
        #expect(wort(.absender, text) == .vorschauAbsender)
        #expect(wort(.nichts, text) == .vorschauAus)
        // Ciphertext that stayed ciphertext, and the reasons before it.
        #expect(wort(.text, chiffre) == .keinTextNichtEntschluesselt)
        #expect(wort(.text, chiffre, fehler: .frist) == .frist)
        #expect(wort(.text, chiffre, geschrieben: false) == .vorschauUngeschrieben)
        #expect(wort(.text, chiffre, cache: true) == .zwischenspeicher)
        // Another type without words: only its type id.
        #expect(wort(.text, bild) == .keinTextAndererTyp(.image))
        #expect(wort(.text, notiz) == .keinTextAndererTyp(.notice))
        #expect(wort(.text, lies(["msgtype": "m.badtype", "body": ""])) == .keinTextAndererTyp(.anderes))
        // Text there: decrypted or plain.
        #expect(wort(.text, text, entschluesselt: true) == .entschluesselt)
        #expect(wort(.text, text) == .klartext)
        #expect(wort(.text, nil) == .keinEreignis)
        #expect(PushErgebnisWort.entschluesselt.wort == "entschluesselt-mit-text")
        #expect(PushErgebnisWort.keinTextAndererTyp(.image).wort == "kein-text-anderer-typ:m.image")
    }

    /// The type id in the word is from the closed list: an invented msgtype never reaches the buffer.
    @Test func typKennungKommtAusDerGeschlossenenListe() {
        #expect(PushErgebnisWort.Typ(type: "m.sticker", msgtype: nil) == .sticker)
        #expect(PushErgebnisWort.Typ(type: "m.room.message", msgtype: "de.geheim.Anna Müller") == .anderes)
        #expect(PushErgebnisWort(wort: "kein-text-anderer-typ:de.geheim") == nil)
    }

    /// The Mac's row (and so its notification) for a message whose body is empty and whose words sit in the HTML: the
    /// same words as the push, not an empty line.
    @Test func macZeileNutztDenHtmlTextWennDerBodyLeerIst() {
        func zeile(_ body: String, _ html: String?) -> String? {
            let formatted = html.map { FormattedBody(format: .html, body: $0) }
            let inhalt = MsgLikeContent(kind: .message(content: MessageContent(
                msgType: .text(content: TextMessageContent(body: body, formatted: formatted)),
                body: body, isEdited: false, mentions: nil)), inReplyTo: nil, threadRoot: nil, threadSummary: nil)
            return SDKMapping.preview(.msgLike(content: inhalt))
        }
        #expect(zeile("", "<p>Treffen um <b>acht</b>?</p>") == "Treffen um acht?")
        #expect(zeile("Hallo", "<p>Anders</p>") == "Hallo")
        #expect(zeile("", nil) == "")
    }

    /// Review 4: reply fallback, comments, attributes with `>` and numeric entities (Go bridges write `&#34;`).
    @Test func htmlOhneZitatKommentareUndMitNumerischenEntitaeten() {
        #expect(lies(["body": "", "format": "org.matrix.custom.html",
                      "formatted_body": "<mx-reply><blockquote><a href=\"x\">In reply to</a> <a>@a:x</a><br>Alte Nachricht</blockquote></mx-reply>Antwort"]).body == "Antwort")
        #expect(lies(["body": "", "format": "org.matrix.custom.html", "formatted_body": "Er sagte &#34;Hallo&#34; &#x27;ja&#x27; &apos;&amp;&#38;amp;"]).body
                == "Er sagte \"Hallo\" 'ja' '&&amp;")
        #expect(lies(["body": "", "format": "org.matrix.custom.html", "formatted_body": "a<!-- x > y -->b<a title=\"p>q\">link</a><style>p{}</style>"]).body == "ablink")
        // An out-of-range reference stays as written, nothing crashes.
        #expect(lies(["body": "", "format": "org.matrix.custom.html", "formatted_body": "x &#99999999; y"]).body == "x &#99999999; y")
    }

    /// Review 5: an edit is no „text message without text“.
    @Test func bearbeitungHatEinEigenesWort() {
        let edit = lies(["msgtype": "m.text", "body": "* neu", "m.new_content": ["msgtype": "m.text", "body": "neu"],
                         "m.relates_to": ["rel_type": "m.replace", "event_id": "$a"]])
        #expect(wort(.text, edit) == .bearbeitung)
        #expect(PushErgebnisWort.bearbeitung.wort == "bearbeitung")
    }

    /// Review 1: the text is put into the notification as soon as it is known; the room's choice and the cache decide.
    @Test func textKommtSofortUndNurWennErscheinenDarf() {
        let e = lies(["msgtype": "m.text", "body": "Treffen um acht?"])
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: e, zwischengespeichert: false) == "Treffen um acht?")
        #expect(MitteilungsPush.fruehText(vorschau: .absender, ereignis: e, zwischengespeichert: false) == nil)
        #expect(MitteilungsPush.fruehText(vorschau: .nichts, ereignis: e, zwischengespeichert: false) == nil)
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: e, zwischengespeichert: true) == nil)
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: nil, zwischengespeichert: false) == nil)
        let lang = lies(["msgtype": "m.text", "body": String(repeating: "a", count: 900)])
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: lang, zwischengespeichert: false)?.count == MitteilungsPush.maxBody)
        // Cut off before the member look-up: the expiry hands over title and text already set, not the generic line.
        let sichtbar = MitteilungsPush.uebergabe(title: "Mira", subtitle: "", body: "Treffen um acht?", reaktion: false,
                                                 nachricht: true, begrenzen: true, vorschau: .text)
        #expect(sichtbar.body == "Treffen um acht?")
        let chiffre = Mitteilungsereignis.lies(["type": "m.room.encrypted", "sender": "@a:lab", "content": ["ciphertext": "x"]])
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: chiffre, zwischengespeichert: false) == nil)
    }
}
