import Foundation
import Testing
@testable import MNCore

/// Which service takes a voice message (#64), and what a refused delivery says. The table is read from the bridge
/// sources; these tests pin what the app derives from it.
@Suite struct DienstSprachregelnTests {
    /// One case per service: the bridges with a voice table offer the recording and name the file Pling sends
    /// there, the three without a voice path offer none.
    @Test(arguments: [
        ("whatsapp", "audio/ogg"), ("signal", "audio/ogg"), ("telegram", "audio/ogg"), ("discord", "audio/ogg"),
        ("matrix", "audio/ogg"), ("instagram", "audio/mp4"), ("messenger", "audio/mp4"), ("slack", "audio/mp4"),
        ("linkedin", "audio/mp4"), ("x", nil), ("reddit", nil), ("nextcloudtalk", nil),
    ] as [(String, String?)])
    func jederDienstHatSeineRegel(dienst: String, mimetype: String?) throws {
        let regel = try #require(DienstSprachregeln.fuer(dienstID: dienst), "kein Eintrag für \(dienst)")
        #expect(regel.versand?.mimetype == mimetype)
        #expect(regel.erlaubt == (mimetype != nil))
        #expect(DienstSprachregeln.versand(dienstID: dienst) == regel.versand)
        #expect(DienstSprachregeln.erlaubt(dienstID: dienst) == (mimetype != nil))
        #expect(!regel.quelle.isEmpty, "jede Zeile nennt ihre Fundstelle")
    }

    /// The cause of #64: WhatsApp's voice table has no `audio/mp4`. What Pling sends must stand in the voice table of
    /// the service it goes to, and Ogg/Opus is accepted by every one of them.
    @Test func gesendetesFormatStehtInDerSprachtabelleDesDienstes() throws {
        let erlaubte = DienstSprachregeln.alle.filter { $0.erlaubt }
        #expect(erlaubte.count == 9)
        for regel in erlaubte {
            let versand = try #require(regel.versand)
            #expect(regel.formate.contains(versand.mimetype), "\(regel.dienstID) nimmt \(versand.mimetype) nicht")
            #expect(regel.formate.contains("audio/ogg"), "\(regel.dienstID) nimmt audio/ogg nicht")
        }
        let whatsapp = try #require(DienstSprachregeln.fuer(dienstID: "whatsapp"))
        #expect(!whatsapp.formate.contains("audio/mp4"), "audio/mp4 lehnt WhatsApp als Sprachnachricht ab")
        #expect(!(try #require(DienstSprachregeln.fuer(dienstID: "signal"))).formate.contains("audio/mp4"))
        for regel in DienstSprachregeln.alle where !regel.erlaubt {
            #expect(regel.formate.isEmpty, "\(regel.dienstID) hat keinen Sprachweg und damit keine Formate")
        }
    }

    @Test func jederDienstStehtGenauEinmalInDerTabelle() {
        let kennungen = DienstSprachregeln.alle.map(\.dienstID)
        #expect(Set(kennungen).count == kennungen.count)
    }

    /// A network the table does not know is not refused: unknown is not "cannot".
    @Test func unbekannterDienstBleibtErlaubt() {
        #expect(DienstSprachregeln.fuer(dienstID: "erfunden") == nil)
        #expect(DienstSprachregeln.erlaubt(dienstID: "erfunden"))
        #expect(DienstSprachregeln.versand(dienstID: "erfunden") == .oggOpus, "das Format, das MSC3245 nennt")
    }

    @Test func hoechstdauerStehtWoDieBridgeEineNennt() {
        #expect(DienstSprachregeln.fuer(dienstID: "linkedin")?.hoechstdauer == 60)
        #expect(DienstSprachregeln.fuer(dienstID: "slack")?.hoechstdauer == 300)
        #expect(DienstSprachregeln.fuer(dienstID: "signal")?.hoechstdauer == 3600)
        #expect(DienstSprachregeln.fuer(dienstID: "whatsapp")?.hoechstdauer == nil)
    }

    /// The notice of #64, word for word as the bridge bot wrote it, becomes one short German sentence.
    @Test func abgelehnteSprachnachrichtZeigtKurzeMeldung() {
        let roh = "\u{26A0}\u{FE0F} Your message was not bridged: unsupported media type (audio/mp4 in org.matrix.msc3245.voice)"
        let text = BridgeAblehnung.text(roh)
        #expect(text == "Nicht zugestellt: Der Dienst nimmt dieses Format für Sprachnachrichten nicht an.")
        #expect(text?.contains("msc3245") == false)
        #expect(text?.contains("bridged") == false)
    }

    @Test(arguments: [
        ("unsupported media type (audio/flac in m.audio)", "Nicht zugestellt: Der Dienst nimmt dieses Dateiformat nicht an."),
        ("unsupported message type", "Nicht zugestellt: Der Dienst nimmt diese Art von Nachricht nicht an."),
        ("voice message too long: LinkedIn supports voice messages up to 1m long",
         "Nicht zugestellt: Die Sprachnachricht ist für den Dienst zu lang."),
        ("media duration too long: 2h is longer than the maximum of 1h", "Nicht zugestellt: Die Aufnahme ist für den Dienst zu lang."),
        ("media too large: 30.0 MiB is larger than the maximum of 25.0 MiB", "Nicht zugestellt: Die Datei ist für den Dienst zu groß."),
        ("failed to convert media", "Nicht zugestellt: Die Datei ließ sich für den Dienst nicht umwandeln."),
        ("failed to download media", "Nicht zugestellt: Die Datei kam bei der Bridge nicht an."),
        ("failed to reupload media", "Nicht zugestellt: Die Datei ließ sich nicht an den Dienst übertragen."),
    ])
    func bekannteGruendeWerdenDeutsch(grund: String, erwartet: String) {
        #expect(BridgeAblehnung.text("\u{26A0}\u{FE0F} Your message was not bridged: \(grund)") == erwartet)
    }

    /// "may not have been bridged" is the bridge's uncertain form; the text keeps that doubt.
    @Test func unsichereZustellungBleibtUnsicher() {
        let roh = "\u{26A0}\u{FE0F} Your message may not have been bridged: voice message too long: Slack supports voice messages up to 5m long"
        #expect(BridgeAblehnung.text(roh) == "Vielleicht nicht zugestellt: Die Sprachnachricht ist für den Dienst zu lang.")
    }

    /// A reason the table does not know, and any text that is no failure notice, is not rewritten.
    @Test(arguments: [
        "\u{26A0}\u{FE0F} Your message was not bridged: remote echo timed out",
        "\u{26A0}\u{FE0F} Your reaction was not bridged: unsupported media type",
        "Your message was not bridged: unsupported media type",
        "unsupported media type",
        "",
    ])
    func unbekanntesBleibtWieEsIst(roh: String) {
        #expect(BridgeAblehnung.text(roh) == nil)
    }
}
