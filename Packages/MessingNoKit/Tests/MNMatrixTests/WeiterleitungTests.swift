import Foundation
import Testing
@testable import MNMatrix

/// A forwarded message names its original sender in the first line of its text, so bridges and foreign clients that
/// do not know Pling's own field still show who wrote it. Pling recognises that line again and shows it as a small
/// header instead of repeating it in the text.
@Suite struct WeiterleitungTests {
    @Test func theFirstLineNamesTheOriginalSender() {
        #expect(Weiterleitung.body("Bis morgen!", absender: "Anna Beispiel")
                == "↪ Weitergeleitet von Anna Beispiel\nBis morgen!")
    }

    @Test func theOriginalTextKeepsItsLineBreaksAndMarkers() {
        let text = "**Fett**\n\n> zitiert\nzweite Zeile"
        #expect(Weiterleitung.body(text, absender: "Anna").hasSuffix("\n" + text))
    }

    @Test func withoutADisplayNameTheOwnMessageSaysDir() {
        #expect(Weiterleitung.body("Hallo", absender: "   ") == "↪ Weitergeleitet von dir\nHallo")
    }

    @Test func theNameKeepsForeignTextOut() throws {
        let boese = "Anna\u{202E}evila\u{0007}\nZweite"
        let erzeugt = Weiterleitung.body("Hallo", absender: boese)
        #expect(!erzeugt.contains("\u{202E}"))
        #expect(!erzeugt.contains("\u{0007}"))
        #expect(erzeugt.hasPrefix("↪ Weitergeleitet von Anna"))
        // The same cleaning applies when reading a name from another client's body.
        let erkannt = try #require(Weiterleitung.erkenne("↪ Weitergeleitet von Anna\u{202E}evila\u{0007} Zweite\nHallo"))
        #expect(erkannt.absender == "Annaevila Zweite")
    }

    @Test func anOverlongNameIsCutToTheBudget() throws {
        let lang = String(repeating: "A", count: 120)
        let erkannt = try #require(Weiterleitung.erkenne(Weiterleitung.body("Hallo", absender: lang)))
        #expect(erkannt.absender.count == Weiterleitung.nameGrenze)
        #expect(erkannt.text == "Hallo")
    }

    @Test func theFirstLineIsRecognisedAndRemoved() throws {
        let erkannt = try #require(Weiterleitung.erkenne("↪ Weitergeleitet von Anna Beispiel\nBis morgen!"))
        #expect(erkannt.absender == "Anna Beispiel")
        #expect(erkannt.text == "Bis morgen!")
    }

    @Test func aHeaderWithoutTextIsAForwardWithoutText() throws {
        let erkannt = try #require(Weiterleitung.erkenne("↪ Weitergeleitet von dir"))
        #expect(erkannt.absender == "dir")
        #expect(erkannt.text.isEmpty)
    }

    @Test func carriageReturnsFromAnotherClientAreTolerated() throws {
        let erkannt = try #require(Weiterleitung.erkenne("↪ Weitergeleitet von Anna\r\nBis morgen!"))
        #expect(erkannt.absender == "Anna")
        #expect(erkannt.text == "Bis morgen!")
    }

    @Test func aNormalTextIsNoForward() {
        #expect(Weiterleitung.erkenne("Bis morgen!") == nil)
        #expect(Weiterleitung.erkenne("Weitergeleitet von Anna\nBis morgen!") == nil)
        #expect(Weiterleitung.erkenne(" ↪ Weitergeleitet von Anna\nBis morgen!") == nil)
        #expect(Weiterleitung.erkenne("↪ Weitergeleitet von \nBis morgen!") == nil)
        #expect(Weiterleitung.erkenne("") == nil)
    }

    @Test func forwardingAForwardKeepsTheFirstSender() {
        let einmal = Weiterleitung.body("Hallo", absender: "Anna")
        let erkannt = Weiterleitung.erkenne(einmal)
        #expect(erkannt?.absender == "Anna")
        // The caller passes the first sender and the already stripped text, so a second forward stays a single header
        // with the first author, like WhatsApp.
        #expect(Weiterleitung.body(erkannt?.text ?? "", absender: erkannt?.absender ?? "")
                == "↪ Weitergeleitet von Anna\nHallo")
    }

    /// The whole round trip the call sites take: a received forward becomes a row, and forwarding that row names the
    /// first author again (not the user who forwarded it last).
    @Test func theRoundTripKeepsTheFirstAuthor() throws {
        let empfangen = try #require(Weiterleitung.erkenne("↪ Weitergeleitet von Anna Beispiel\nBis morgen!"))
        let zeile = ChatMessage(id: "5", eventID: "e5", senderID: "@bernd:labor", senderName: "Bernd",
                                body: empfangen.text, kind: .text, timestamp: Date(timeIntervalSince1970: 0),
                                isOwn: false, weitergeleitetVon: empfangen.absender)
        let erneut = Weiterleitung.body(zeile.body, absender: Weiterleitung.absender(fuer: zeile))
        let erkannt = try #require(Weiterleitung.erkenne(erneut))
        #expect(erkannt.absender == "Anna Beispiel")
        #expect(erkannt.text == "Bis morgen!")
        #expect(Weiterleitung.gesendet(zeile) == "↪ Weitergeleitet von Anna Beispiel\nBis morgen!")
    }

    @Test func theHeaderAboveTheBubbleNamesTheSender() {
        #expect(Weiterleitung.kopfzeile("Anna Beispiel") == "↪ Weitergeleitet · Anna Beispiel")
    }

    @Test func theRoomListAndTheNotificationSayItIsForwarded() {
        #expect(SDKMapping.preview(.text, body: "↪ Weitergeleitet von Anna\nBis morgen!")
                == "Weitergeleitet: Bis morgen!")
        #expect(SDKMapping.preview(.text, body: "Bis morgen!") == "Bis morgen!")
    }

    /// The notification's event binding compares a preview built from the row with the room list's preview built
    /// from the server's content. Both must speak about the same body, or a forwarded message loses its preview.
    @Test func theStoredBodyCarriesTheMarkerAgain() {
        let weiter = ChatMessage(id: "3", eventID: "e3", senderID: "@mira:labor", senderName: "Mira Sönmez",
                                 body: "Bis morgen!", kind: .text, timestamp: Date(timeIntervalSince1970: 0),
                                 isOwn: false, weitergeleitetVon: "Anna Beispiel")
        let gesendet = Weiterleitung.gesendet(weiter)
        #expect(gesendet == "↪ Weitergeleitet von Anna Beispiel\nBis morgen!")
        #expect(SDKMapping.preview(.text, body: gesendet) == "Weitergeleitet: Bis morgen!")
        let normal = ChatMessage(id: "4", eventID: "e4", senderID: "@mira:labor", senderName: "Mira",
                                 body: "Bis morgen!", kind: .text, timestamp: Date(timeIntervalSince1970: 0), isOwn: false)
        #expect(Weiterleitung.gesendet(normal) == "Bis morgen!")
    }

    @Test func anOwnMessageIsForwardedUnderTheOwnName() {
        let eigen = ChatMessage(id: "1", eventID: "e1", senderID: "@ich:example.invalid", senderName: "Ich Selbst",
                                body: "Hallo", kind: .text, timestamp: Date(timeIntervalSince1970: 0), isOwn: true)
        #expect(Weiterleitung.absender(fuer: eigen) == "Ich Selbst")
    }

    @Test func aForwardedMessageIsForwardedUnderItsFirstSender() {
        let fremd = ChatMessage(id: "2", eventID: "e2", senderID: "@bernd:example.invalid", senderName: "Bernd",
                                body: "Hallo", kind: .text, timestamp: Date(timeIntervalSince1970: 0), isOwn: false,
                                weitergeleitetVon: "Anna")
        #expect(Weiterleitung.absender(fuer: fremd) == "Anna")
    }
}
