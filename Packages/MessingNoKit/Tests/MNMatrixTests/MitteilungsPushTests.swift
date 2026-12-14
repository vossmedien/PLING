import Foundation
import Testing
@testable import MNMatrix

/// Point 5 of the iPhone handoff: the same old message in five notifications. The rule is proven here with invented
/// data and no network: text belongs to exactly one event, and everything else is named honestly.
@Suite struct MitteilungsPushTests {
    /// Five pushes of one room with new event ids never show the text the app saw last.
    @Test func gleicheRaumIDAndereEventIDZeigtNieDenAltenText() throws {
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        shared.saveNotification(roomID: "!gruppe", eventID: "$alt", title: "Mira", body: "Bis später!")

        for id in ["$n1", "$n2", "$n3", "$n4", "$n5"] {
            #expect(shared.notification(roomID: "!gruppe", eventID: id) == nil, "kein alter Text für \(id)")
            let text = MitteilungsPush.text(gespeichert: shared.notification(roomID: "!gruppe", eventID: id),
                                            eventText: nil, absender: "Tom", raumName: "Boulderhalle Nord")
            #expect(text.title == "Tom", "der echte Absender des gepushten Events")
            #expect(text.body == "Neue Nachricht")
            #expect(text.istAbsender)
        }
        // The event the app really saw still matches: the cache is a fast path, not a guess.
        #expect(shared.notification(roomID: "!gruppe", eventID: "$alt")?.body == "Bis später!")
    }

    /// A key notice is the honest line for an event this device cannot read. It belongs to its event like any text:
    /// the next push must not repeat it under its own sender. `RoomSummary.preview` stays empty there, so the cache is
    /// filled from `previewText` — this test pins the notification side of that rule.
    @Test func schluesselHinweisGiltNurFuerSeinEvent() {
        let shared = SharedExtensionSession(keychain: MemoryExtensionKeychain())
        shared.saveNotification(roomID: "!g", eventID: "$alt", title: "Mira",
                                body: "🔒 Schlüssel fehlt auf diesem Gerät")
        #expect(shared.notification(roomID: "!g", eventID: "$alt")?.body.contains("Schlüssel fehlt") == true)
        #expect(shared.notification(roomID: "!g", eventID: "$neu") == nil)

        let text = MitteilungsPush.text(gespeichert: shared.notification(roomID: "!g", eventID: "$neu"),
                                        eventText: nil, absender: "Tom", raumName: "Boulderhalle Nord")
        #expect(text.title == "Tom")
        #expect(text.body == "Neue Nachricht")
    }

    /// An entry from a build before this fix carries no event id; it must never match.
    @Test func einEintragOhneEventIDTrifftNie() {
        let old = Data(#"{"!gruppe":{"title":"Mira","body":"Alter Text"}}"#.utf8)
        let cache = MitteilungsCache.dekodieren(old)
        #expect(MitteilungsCache.text(cache, roomID: "!gruppe", eventID: "$irgendwas") == nil)

        var neu = cache
        MitteilungsCache.eintragen(&neu, roomID: "!gruppe", eventID: "$neu", title: "Tom", body: "Neuer Text")
        #expect(MitteilungsCache.text(neu, roomID: "!gruppe", eventID: "$neu")?.body == "Neuer Text")
        #expect(MitteilungsCache.text(neu, roomID: "!gruppe", eventID: "$alt") == nil)
    }

    /// No sender: the room's name is the title, never an old sender.
    @Test func ohneAbsenderNenntDerRaumDenTitel() {
        let text = MitteilungsPush.text(gespeichert: nil, eventText: nil, absender: nil, raumName: "Familie Lindqvist")
        #expect(text.title == "Familie Lindqvist")
        #expect(text.body == "Neue Nachricht")
        #expect(!text.istAbsender)

        // Without any name either, the notification still says something true.
        let leer = MitteilungsPush.text(gespeichert: nil, eventText: nil, absender: nil, raumName: nil)
        #expect(leer.title == "Neue Nachricht")
        #expect(leer.body == "Neue Nachricht")
    }

    /// #86: a voice message or a picture without caption has an empty body. The push names its kind like the room list
    /// instead of „Neue Nachricht“; the result word still says `kein-text-anderer-typ`.
    @Test func medienOhneBeschriftungNenntIhreArt() {
        func gelesen(_ msgtype: String, type: String = "m.room.message") -> Mitteilungsereignis.Gelesen {
            Mitteilungsereignis.lies(["type": type, "sender": "@whatsapp_4911:example.org",
                                      "content": ["msgtype": msgtype, "body": ""]])
        }
        #expect(MitteilungsPush.ereignisText(gelesen("m.audio")) == "🎤 Sprachnachricht")
        #expect(MitteilungsPush.ereignisText(gelesen("m.image")) == "📷 Bild")
        #expect(MitteilungsPush.ereignisText(gelesen("m.video")) == "🎬 Video")
        #expect(MitteilungsPush.ereignisText(gelesen("m.file")) == "📎 Datei")
        #expect(MitteilungsPush.ereignisText(gelesen("m.image", type: "m.sticker")) == "Sticker")
        #expect(MitteilungsPush.fruehText(vorschau: .text, ereignis: gelesen("m.audio"), zwischengespeichert: false)
                == "🎤 Sprachnachricht")
        #expect(MitteilungsPush.ergebnis(vorschau: .text, ereignis: gelesen("m.audio"), entschluesselt: false,
                                         zwischengespeichert: false, geschrieben: true, entschluesselungsFehler: nil)
                == .keinTextAndererTyp(.audio))

        // The text of a caption, ciphertext, a reaction and an unknown kind keep their old way.
        let mitText = Mitteilungsereignis.lies(["type": "m.room.message",
                                                "content": ["msgtype": "m.image", "body": "Ausblick", "filename": "IMG_1.jpg"]])
        #expect(MitteilungsPush.ereignisText(mitText) == "Ausblick")
        // Telegram form: the file name stands in `body`, with no `filename` or the same one: the kind speaks.
        for (msgtype, name, wort) in [("m.image", "image.jpg", "📷 Bild"), ("m.audio", "Voice message.ogg", "🎤 Sprachnachricht")] {
            for extra: [String: Any] in [[:], ["filename": name], ["filename": " "], ["filename": " \(name) "]] {
                let tg = Mitteilungsereignis.lies(["type": "m.room.message", "content": ["msgtype": msgtype, "body": name].merging(extra) { $1 }])
                #expect(MitteilungsPush.ereignisText(tg) == wort)
            }
        }
        #expect(MitteilungsPush.ereignisText(Mitteilungsereignis.lies(["type": "m.room.encrypted", "content": [:]])) == nil)
        #expect(MitteilungsPush.ereignisText(Mitteilungsereignis.lies(["type": "m.reaction", "content": [:]])) == nil)
        #expect(MitteilungsPush.ereignisText(gelesen("m.text")) == nil)
        #expect(MitteilungsPush.ereignisText(nil) == nil)

        // The push and the room list say the same words; a changed list label fails here instead of drifting apart.
        let liste: [(MNMatrix.MessageKind, String, String)] = [(.image(""), "m.room.message", "m.image"),
                                                      (.video(""), "m.room.message", "m.video"),
                                                      (.audio(""), "m.room.message", "m.audio"),
                                                      (.location, "m.room.message", "m.location"),
                                                      (.sticker, "m.sticker", "")]
        for (art, type, msgtype) in liste {
            #expect(MitteilungsPush.medienText(type: type, msgtype: msgtype) == SDKMapping.preview(art, body: ""))
        }

        let text = MitteilungsPush.text(gespeichert: nil, eventText: MitteilungsPush.ereignisText(gelesen("m.audio")),
                                        absender: "Mira", raumName: nil)
        #expect(text.title == "Mira")
        #expect(text.body == "🎤 Sprachnachricht")
    }

    /// #86, `kein-ereignis`: without event, sender and room name the early title stays; only without any of them the
    /// notification falls back to „Neue Nachricht“.
    @Test func ohneEreignisBleibtDerFrueheTitel() {
        let text = MitteilungsPush.text(gespeichert: nil, eventText: nil, absender: nil, raumName: nil, fruehTitel: "Mira")
        #expect(text.title == "Mira")
        #expect(text.body == "Neue Nachricht")
        #expect(!text.istAbsender)

        let raum = MitteilungsPush.text(gespeichert: nil, eventText: nil, absender: nil, raumName: "Kino", fruehTitel: "Mira")
        #expect(raum.title == "Kino")
        let leer = MitteilungsPush.text(gespeichert: nil, eventText: nil, absender: nil, raumName: nil, fruehTitel: "")
        #expect(leer.title == "Neue Nachricht")
    }

    /// A reaction, an edit or a receipt is no message of its own and gets no text — not even a cached one.
    @Test func reaktionUndBearbeitungTragenKeinenText() {
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.reaction", relation: nil))
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.room.message", relation: "m.replace"))
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.room.message", relation: "m.annotation"))
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.receipt", relation: nil))
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.room.redaction", relation: nil))
        #expect(!Mitteilungsereignis.istMitteilung(type: "m.typ.totally_unknown", relation: nil))
        #expect(!Mitteilungsereignis.istMitteilung(type: nil, relation: nil))

        #expect(Mitteilungsereignis.istMitteilung(type: "m.room.message", relation: nil))
        #expect(Mitteilungsereignis.istMitteilung(type: "m.room.encrypted", relation: nil))
        #expect(Mitteilungsereignis.istMitteilung(type: "m.sticker", relation: nil))
        #expect(Mitteilungsereignis.istMitteilung(type: "m.poll.start", relation: nil))
    }

    /// The pushed event's own text is used when the fetch could read it; it is cut for the banner.
    @Test func derEventTextGiltNurFuerSeinEvent() {
        let kurz = MitteilungsPush.text(gespeichert: nil, eventText: "Einlass ab sieben", absender: "Mira", raumName: "Kino")
        #expect(kurz.title == "Mira")
        #expect(kurz.body == "Einlass ab sieben")
        #expect(kurz.istAbsender)

        let lang = String(repeating: "x", count: 900)
        #expect(MitteilungsPush.text(gespeichert: nil, eventText: lang, absender: "Mira", raumName: "Kino").body.count
                == MitteilungsPush.maxBody)
        #expect(MitteilungsPush.text(gespeichert: nil, eventText: "", absender: "Mira", raumName: "Kino").body
                == "Neue Nachricht")
    }

    /// A matching entry keeps its own title and body together; a different-looking sender name only drops the face.
    @Test func passenderCacheTraegtTitelUndTextGemeinsam() {
        let text = MitteilungsPush.text(gespeichert: ("Mira", "Bis später!"), eventText: nil,
                                        absender: "Mira Sonnberg", raumName: "Kino")
        #expect(text.title == "Mira")
        #expect(text.body == "Bis später!")
        #expect(!text.istAbsender, "fremder Name: kein Gesicht und keine Spende unter diesem Namen")
    }

    @Test func eintragLaesstSichEntfernenUndKodieren() throws {
        var cache = MitteilungsCache.Eintraege()
        MitteilungsCache.eintragen(&cache, roomID: "!a", eventID: "$1", title: "A", body: "eins")
        MitteilungsCache.eintragen(&cache, roomID: "!b", eventID: "$2", title: "B", body: "zwei")
        let data = try #require(MitteilungsCache.kodieren(cache))
        let gelesen = MitteilungsCache.dekodieren(data)
        #expect(MitteilungsCache.text(gelesen, roomID: "!a", eventID: "$1")?.body == "eins")
        #expect(MitteilungsCache.text(gelesen, roomID: "!b", eventID: "$2")?.body == "zwei")

        MitteilungsCache.entfernen(&cache, roomID: "!a")
        #expect(MitteilungsCache.text(cache, roomID: "!a", eventID: "$1") == nil)
        #expect(MitteilungsCache.text(cache, roomID: "!b", eventID: "$2")?.body == "zwei")
    }
}
