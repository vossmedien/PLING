import Foundation
import Testing
@testable import MNMatrix

@Suite struct NachrichtenaktionenTests {
    private func nachricht(_ id: String? = "$e1", body: String = "Treffen um acht", kind: MessageKind = .text,
                           eigen: Bool = false, state: SendState = .sent) -> ChatMessage {
        ChatMessage(id: id ?? "lokal", eventID: id, senderID: eigen ? "@ich:labor" : "@mira:labor",
                    senderName: eigen ? "Ich" : "Mira", body: body, kind: kind, timestamp: Date(), isOwn: eigen,
                    sendState: state)
    }

    // MARK: Antwortweg

    @Test func roomFeaturesDecideTheReplyPath() {
        #expect(Antwortweg.fuer(network: .slack, features: BridgeRoomFeatures(reply: true)) == .nativ)
        #expect(Antwortweg.fuer(network: .whatsapp, features: BridgeRoomFeatures(reply: false)) == .zitat)
    }

    @Test func withoutFeaturesTheBridgeDefaultApplies() {
        for network in [Network.whatsapp, .signal, .telegram, .messenger, .instagram, .matrix, .nextcloudtalk] {
            #expect(Antwortweg.fuer(network: network, features: nil) == .nativ)
        }
        #expect(Antwortweg.fuer(network: .slack, features: nil) == .zitat)
        #expect(Antwortweg.fuer(network: .slack, features: nil).hinweis(.slack) != nil)
        #expect(Antwortweg.nativ.hinweis(.whatsapp) == nil)
    }

    @Test func parsedFeaturesReadAMissingReplyAsUnsupported() {
        // mautrix writes `reply` with omitzero: Slack's event has none, WhatsApp's carries the level.
        #expect(BridgeRoomFetch.features(in: ["thread": 2, "reaction": 2]).reply == false)
        #expect(BridgeRoomFetch.features(in: ["reply": 2]).reply == true)
        #expect(BridgeRoomFetch.features(in: ["reply": "partial"]).reply == true)
        #expect(BridgeRoomFetch.features(in: ["reply": -1]).reply == false)
    }

    // MARK: Antwortbezug

    @Test func nativeReplyCarriesTheEventAndLeavesTheText() {
        let ausgang = Antwortbezug.ausgang(text: "Passt", antwort: nachricht(), weg: .nativ)
        #expect(ausgang == .init(text: "Passt", antwortAuf: "$e1"))
    }

    @Test func quoteFallbackPutsTheQuoteIntoTheTextWithoutARelation() {
        let ausgang = Antwortbezug.ausgang(text: "Passt", antwort: nachricht(body: "Treffen\num acht"), weg: .zitat)
        #expect(ausgang.antwortAuf == nil)
        #expect(ausgang.text == "> Mira: Treffen um acht\n\nPasst")
    }

    @Test func noReplyOrAnUnsentTargetSendsAPlainMessage() {
        #expect(Antwortbezug.ausgang(text: "Hallo", antwort: nil, weg: .nativ) == .init(text: "Hallo", antwortAuf: nil))
        #expect(Antwortbezug.ausgang(text: "Hallo", antwort: nachricht(nil), weg: .nativ).antwortAuf == nil)
    }

    @Test func attachmentCaptionFollowsTheSameRule() {
        let antwort = nachricht()
        #expect(Antwortbezug.beschriftung("Plan", antwort: antwort, weg: .nativ) == ("Plan", "$e1"))
        #expect(Antwortbezug.beschriftung(nil, antwort: antwort, weg: .nativ) == (nil, "$e1"))
        #expect(Antwortbezug.beschriftung("Plan", antwort: antwort, weg: .zitat)
            == ("> Mira: Treffen um acht\n\nPlan", nil))
        // An attachment without a caption still carries the quote, never an empty paragraph after it.
        #expect(Antwortbezug.beschriftung(nil, antwort: antwort, weg: .zitat) == ("> Mira: Treffen um acht", nil))
        #expect(Antwortbezug.beschriftung(nil, antwort: nil, weg: .zitat) == (nil, nil))
        #expect(Antwortbezug.beschriftung("Plan", antwort: nil, weg: .zitat) == ("Plan", nil))
    }

    @Test func quoteIsShortAndNamesAttachments() {
        let lang = String(repeating: "a", count: 400)
        #expect(Antwortbezug.zitat(nachricht(body: lang)).count == Antwortbezug.zitatLaenge)
        #expect(Antwortbezug.zitat(nachricht(body: "bild.png", kind: .image("image/png"))) == "Foto")
        #expect(Antwortbezug.zitat(nachricht(body: "a.m4a", kind: .audio("audio/mp4"))) == "Sprachnachricht")
    }

    // MARK: Aktionen

    @Test func foreignTextOffersReplyCopyForwardAndBookmark() {
        #expect(Nachrichtenaktion.verfuegbar(fuer: nachricht(), kannLoeschen: false)
            == [.antworten, .kopieren, .weiterleiten, .merken])
    }

    @Test func ownMessageAddsInfoAndDeleteWhenTheRoomAllowsIt() {
        #expect(Nachrichtenaktion.verfuegbar(fuer: nachricht(eigen: true), kannLoeschen: true)
            == [.antworten, .kopieren, .weiterleiten, .merken, .info, .loeschen])
    }

    @Test func pictureOffersNoCopyOfItsFileNameButAForward() {
        let bild = nachricht(body: "bild.png", kind: .image("image/png"))
        #expect(Nachrichtenaktion.verfuegbar(fuer: bild, kannLoeschen: false) == [.antworten, .weiterleiten, .merken])
    }

    /// Regression of 16 November 2026: a voice message (and every other attachment) had no „Weiterleiten“ on the
    /// iPhone, and the Mac sent its file name as text.
    @Test func everyAttachmentOffersAForward() {
        let anhaenge: [MessageKind] = [.audio("sprache.ogg"), .video("film.mp4"), .image("bild.jpg"),
                                       .file("plan.pdf"), .sticker]
        for art in anhaenge {
            let anhang = nachricht(body: "sprache.ogg", kind: art)
            #expect(Nachrichtenaktion.verfuegbar(fuer: anhang, kannLoeschen: false).contains(.weiterleiten))
            #expect(!Nachrichtenaktion.verfuegbar(fuer: anhang, kannLoeschen: false).contains(.kopieren))
            #expect(Weiterleitung.art(fuer: anhang) == .medien)
        }
        #expect(Weiterleitung.art(fuer: nachricht()) == .text)
    }

    /// An attachment that never reached the server has no content to forward; an undecryptable or a deleted
    /// message has none either, whatever its row text says.
    @Test func anAttachmentWithoutServerEventIsNotForwarded() {
        #expect(Weiterleitung.art(fuer: nachricht(nil, kind: .audio("a.ogg"), eigen: true, state: .sending)) == nil)
        #expect(Weiterleitung.art(fuer: nachricht("$e3", kind: .audio("a.ogg"), eigen: true, state: .failed)) == nil)
        #expect(Weiterleitung.art(fuer: nachricht(body: "Schlüssel fehlt", kind: .undecryptable)) == nil)
        #expect(Weiterleitung.art(fuer: nachricht(body: "gelöscht", kind: .redacted)) == nil)
    }

    /// A place or a poll keeps what the Mac always did: its text goes out, an empty one offers nothing.
    @Test func aPlaceOrAPollIsForwardedAsItsText() {
        #expect(Weiterleitung.art(fuer: nachricht(body: "Bahnhof", kind: .location)) == .text)
        #expect(Weiterleitung.art(fuer: nachricht(body: "📊 Wann?", kind: .other("poll"))) == .text)
        #expect(Weiterleitung.art(fuer: nachricht(body: "", kind: .location)) == nil)
    }

    @Test func unsentOrFailedMessageCannotBeAnswered() {
        let lokal = nachricht(nil, eigen: true, state: .sending)
        #expect(!Nachrichtenaktion.verfuegbar(fuer: lokal, kannLoeschen: false).contains(.antworten))
        let gescheitert = nachricht("$e2", eigen: true, state: .failed)
        #expect(Nachrichtenaktion.verfuegbar(fuer: gescheitert, kannLoeschen: false) == [.kopieren, .weiterleiten])
    }

    @Test func deletedMessageOffersNothing() {
        let weg = nachricht(body: "", kind: .redacted)
        #expect(Nachrichtenaktion.verfuegbar(fuer: weg, kannLoeschen: false).isEmpty)
    }
}
