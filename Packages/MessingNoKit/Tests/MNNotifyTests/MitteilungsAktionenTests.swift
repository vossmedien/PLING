import Foundation
import MNMatrix
import MNNotify
import Testing
import UserNotifications

/// A-37: which notification can be answered, and what a response asks for. The same rule the Mac, the iPhone app and
/// the notification service extension use (`MitteilungsAktionen`, compiled into the extension directly).
@Suite struct MitteilungsAktionenTests {
    @Test func aHiddenSenderOrTextTakesTheReplyAway() {
        for vorschau in MitteilungsVorschau.allCases {
            let kategorie = MitteilungsAktionen.kategorie(raum: "!raum2:fake.local", reaktion: false,
                                                          antwortErlaubt: vorschau.erlaubtAntwort)
            #expect(kategorie == (vorschau == .text ? "messingno.reply" : "messingno.plain"))
        }
        #expect(MitteilungsVorschau.absender.zeigtAbsender && !MitteilungsVorschau.absender.erlaubtAntwort)
    }

    @Test func aMessageOfAKnownRoomCanBeAnswered() {
        #expect(MitteilungsAktionen.kategorie(raum: "!raum2:fake.local", reaktion: false) == "messingno.reply")
    }

    @Test func aReactionHintAndARoomlessNoticeStayPlain() {
        #expect(MitteilungsAktionen.kategorie(raum: "!raum2:fake.local", reaktion: true) == "messingno.plain")
        #expect(MitteilungsAktionen.kategorie(raum: nil, reaktion: false) == "messingno.plain")
        #expect(MitteilungsAktionen.kategorie(raum: "", reaktion: false) == "messingno.plain")
    }

    @Test func theReplyCategoryOffersAnswerWithTextAndThePlainOneNothing() throws {
        let kategorien = MitteilungsAktionen.kategorien()
        #expect(Set(kategorien.map(\.identifier)) == ["messingno.reply", "messingno.plain"])
        let antwort = try #require(kategorien.first { $0.identifier == "messingno.reply" })
        let aktion = try #require(antwort.actions.first as? UNTextInputNotificationAction)
        #expect(antwort.actions.count == 1)
        #expect(aktion.identifier == MitteilungsAktionen.antwortAktion)
        #expect(aktion.title == "Antworten")
        #expect(aktion.textInputButtonTitle == "Senden")
        // The reply never brings the app to the front: it is sent in the background.
        #expect(!aktion.options.contains(.foreground))
        #if os(iOS)
        #expect(aktion.options.contains(.authenticationRequired))
        #endif
        #expect(kategorien.first { $0.identifier == "messingno.plain" }?.actions.isEmpty == true)
    }

    @Test func aReplyNeedsTheReplyActionARoomAndText() {
        let aktion = MitteilungsAktionen.antwortAktion
        let ok = MitteilungsAktionen.antwort(aktion: aktion, text: "  Erfunden \n", raum: "!r", reaktion: false)
        #expect(ok?.raum == "!r" && ok?.text == "Erfunden")
        #expect(MitteilungsAktionen.antwort(aktion: aktion, text: "   ", raum: "!r", reaktion: false) == nil)
        #expect(MitteilungsAktionen.antwort(aktion: aktion, text: nil, raum: "!r", reaktion: false) == nil)
        #expect(MitteilungsAktionen.antwort(aktion: aktion, text: "Hallo", raum: nil, reaktion: false) == nil)
        #expect(MitteilungsAktionen.antwort(aktion: aktion, text: "Hallo", raum: "!r", reaktion: true) == nil)
        #expect(MitteilungsAktionen.antwort(aktion: UNNotificationDefaultActionIdentifier, text: "Hallo", raum: "!r",
                                            reaktion: false) == nil)
    }
}
