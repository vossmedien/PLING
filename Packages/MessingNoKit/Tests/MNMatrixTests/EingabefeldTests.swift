import Foundation
import Testing
import MNCore
import MNTestSupport
@testable import MNMatrix

/// The Mac composer's field (`Eingabefeld`): a message that was sent never comes back, neither into the field nor as
/// the chat's draft. Reported on 13.11.2026: after Return the sent text stood in the field again. The recogniser of a
/// running dictation reports once more after the send, and the composer wrote that result back and saved it as the
/// draft. The tests drive the field against the real draft store of the inbox, the way `ConversationView` does.
@MainActor @Suite struct EingabefeldTests {
    private let raum = "!chat:hs.invalid"

    private func posteingang(_ suite: String) -> InboxModel {
        InboxModel(defaults: Testsuite.defaults(name: suite)).mitEigenenCaches()
    }

    /// A field as the chat view builds it when the chat opens: it starts from the saved draft and saves into it.
    private func feld(_ inbox: InboxModel) -> Eingabefeld {
        let feld = Eingabefeld()
        feld.oeffne(entwurf: inbox.draft(for: raum)) { [raum] text in inbox.saveDraft(text, for: raum) }
        return feld
    }

    @Test func typedTextIsTheDraftAndComesBackWithTheChat() {
        let suite = Testsuite.name("eingabefeld-entwurf")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let erstes = feld(inbox)
        erstes.text = "Noch nicht gesendet"
        #expect(inbox.draft(for: raum) == "Noch nicht gesendet")
        // Away and back: the view is rebuilt per chat and takes the draft again.
        #expect(feld(inbox).text == "Noch nicht gesendet")
    }

    @Test func aSentMessageLeavesFieldAndDraftEmpty() {
        let suite = Testsuite.name("eingabefeld-gesendet")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Erfundene Nachricht"
        #expect(offen.gesendet() == false)
        #expect(offen.text.isEmpty)
        #expect(inbox.draft(for: raum).isEmpty)
        // Away and back, and after a restart on the same store.
        #expect(feld(inbox).text.isEmpty)
        #expect(feld(posteingang(suite)).text.isEmpty)
    }

    /// The reported case: Return while the dictation still runs. The recogniser revises its text after the send.
    @Test func aDictationResultAfterTheSendDoesNotBringTheMessageBack() {
        let suite = Testsuite.name("eingabefeld-diktat")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Hallo"
        offen.diktatBeginnt()
        offen.diktat("erfundener Satz")
        #expect(offen.text == "Hallo erfundener Satz")
        #expect(inbox.draft(for: raum) == "Hallo erfundener Satz")

        #expect(offen.gesendet(), "the composer stops the engine of a dictation that was running")
        offen.diktat("erfundener Satz.")
        offen.diktat("")

        #expect(offen.text.isEmpty)
        #expect(inbox.draft(for: raum).isEmpty)
        #expect(feld(inbox).text.isEmpty, "away and back: the sent text is no draft")
        #expect(feld(posteingang(suite)).text.isEmpty)
    }

    /// Stopping the dictation resets the recogniser's transcript; that reset is no text and must not empty the field.
    @Test func aStoppedDictationKeepsItsText() {
        let suite = Testsuite.name("eingabefeld-diktat-ende")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.diktatBeginnt()
        offen.diktat("erfundener")
        offen.diktatEndet("erfundener Satz ")
        offen.diktat("")
        offen.diktat("erfundener Satz spät")
        #expect(offen.text == "erfundener Satz")
        #expect(inbox.draft(for: raum) == "erfundener Satz")
        // Typed afterwards, then sent: nothing of the old dictation returns.
        offen.text += " und mehr"
        offen.gesendet()
        offen.diktat("erfundener Satz spät")
        #expect(offen.text.isEmpty)
        #expect(inbox.draft(for: raum).isEmpty)
    }

    @Test func aDictationThatNeverStartedLeavesTheFieldAlone() {
        let suite = Testsuite.name("eingabefeld-diktat-fehlstart")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Getippt"
        offen.diktatBeginnt()
        offen.diktatAbgebrochen()
        offen.diktat("spätes Ergebnis")
        #expect(offen.text == "Getippt")
        #expect(offen.gesendet() == false)
    }

    /// Edit mode borrows the field. The edited text is no draft, and the draft returns when the edit ends.
    @Test func anEditBorrowsTheFieldAndGivesTheDraftBack() {
        let suite = Testsuite.name("eingabefeld-bearbeiten")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Entwurf"
        offen.bearbeitungBeginnt("Alte Nachricht")
        offen.text = "Neue Fassung"
        #expect(inbox.draft(for: raum) == "Entwurf")
        // Away and back while the edit is open: the draft is what returns, not the edited text.
        #expect(feld(inbox).text == "Entwurf")
        offen.bearbeitungEndet()
        #expect(offen.text == "Entwurf")
        #expect(inbox.draft(for: raum) == "Entwurf")

        // Sent after the edit: field and draft are empty, a second end of the edit brings nothing back.
        offen.gesendet()
        offen.bearbeitungEndet()
        #expect(offen.text.isEmpty)
        #expect(inbox.draft(for: raum).isEmpty)
    }

    /// A dictation started inside an edit: the recogniser reports once more after the edit was sent.
    @Test func aDictationIntoAnEditEndsWithTheEdit() {
        let suite = Testsuite.name("eingabefeld-bearbeiten-diktat")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Entwurf"
        offen.bearbeitungBeginnt("Alte Nachricht")
        offen.diktatBeginnt()
        offen.diktat("erfundener Zusatz")
        #expect(offen.text == "Alte Nachricht erfundener Zusatz")

        #expect(offen.bearbeitungEndet(), "the composer stops the engine of a dictation that was running")
        offen.diktat("erfundener Zusatz.")

        #expect(offen.text == "Entwurf")
        #expect(inbox.draft(for: raum) == "Entwurf")
        #expect(offen.bearbeitungEndet() == false)
    }

    /// The view opens its field in a task. Letters typed before that task ran are newer than the saved draft: they
    /// stay in the field, become the draft, and a send right after them still leaves both empty.
    @Test func textTypedBeforeTheChatOpenedItsFieldSurvives() {
        let suite = Testsuite.name("eingabefeld-frueh")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        inbox.saveDraft("Alter Entwurf", for: raum)
        let frueh = Eingabefeld()
        frueh.text = "Schnell getippt"
        frueh.oeffne(entwurf: inbox.draft(for: raum)) { [raum] text in inbox.saveDraft(text, for: raum) }
        #expect(frueh.text == "Schnell getippt")
        #expect(inbox.draft(for: raum) == "Schnell getippt")
        frueh.gesendet()
        #expect(frueh.text.isEmpty)
        #expect(inbox.draft(for: raum).isEmpty)
        #expect(feld(inbox).text.isEmpty)
    }

    /// Reopening a field (the chat view's task runs again) drops a dictation and an edit of the earlier visit.
    @Test func reopeningStartsFromTheSavedDraftOnly() {
        let suite = Testsuite.name("eingabefeld-neu")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let offen = feld(inbox)
        offen.text = "Entwurf"
        offen.diktatBeginnt()
        offen.bearbeitungBeginnt("Alte Nachricht")
        offen.oeffne(entwurf: inbox.draft(for: raum)) { [raum] text in inbox.saveDraft(text, for: raum) }
        offen.diktat("spätes Ergebnis")
        offen.bearbeitungEndet()
        #expect(offen.text == "Entwurf")
        #expect(inbox.draft(for: raum) == "Entwurf")
    }
}

/// The Mac chat view keeps header and composer alive across a chat switch (13.11.2026) and swaps the room's stand
/// (`ChatRaumStand`) instead. Nothing of one chat may reach the next: not its typed text, not a running dictation,
/// not the text of a message under edit, not a reply reference and not an open sheet. The tests switch the way
/// `ConversationView` does, through `ChatRaumWechsel` against the real draft store.
@MainActor @Suite struct ChatRaumwechselTests {
    private let a = "!a:hs.invalid"
    private let b = "!b:hs.invalid"

    private func posteingang(_ suite: String) -> InboxModel {
        InboxModel(defaults: Testsuite.defaults(name: suite)).mitEigenenCaches()
    }

    /// What the top of the chat view's body does for the room on screen.
    private func zeige(_ raum: String, _ wechsel: ChatRaumWechsel<ChatRaumStand>, _ inbox: InboxModel) -> ChatRaumStand {
        wechsel.stand(fuer: raum) {
            ChatRaumStand(raum: raum, entwurf: inbox.draft(for: raum)) { inbox.saveDraft($0, for: raum) }
        }
    }

    @Test func unsavedTextStaysWithItsChat() {
        let suite = Testsuite.name("raumwechsel-text")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        inbox.saveDraft("Entwurf B", for: b)
        let wechsel = ChatRaumWechsel<ChatRaumStand>()

        let inA = zeige(a, wechsel, inbox)
        inA.eingabe.text = "Getippt in A"
        // The view runs its body again for the same room: the same stand, the text stays.
        #expect(zeige(a, wechsel, inbox) === inA)

        let inB = zeige(b, wechsel, inbox)
        #expect(inB.eingabe.text == "Entwurf B", "the first picture of B shows B's draft, not A's text")
        #expect(inbox.draft(for: a) == "Getippt in A")
        #expect(inbox.draft(for: b) == "Entwurf B")

        // Sending in B empties B only.
        inB.eingabe.text = "Nachricht für B"
        inB.eingabe.gesendet()
        #expect(inbox.draft(for: b).isEmpty)
        #expect(inbox.draft(for: a) == "Getippt in A")

        let zurueck = zeige(a, wechsel, inbox)
        #expect(zurueck !== inA)
        #expect(zurueck.eingabe.text == "Getippt in A")
        #expect(zeige(b, wechsel, inbox).eingabe.text.isEmpty)
    }

    /// The recogniser of A reports once more after the reader left. The dictation ended with its chat: the late
    /// result changes neither A's field nor A's draft, and B's field, which never dictated, takes nothing.
    @Test func aRunningDictationDoesNotWriteIntoTheNextChat() {
        let suite = Testsuite.name("raumwechsel-diktat")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let wechsel = ChatRaumWechsel<ChatRaumStand>()

        let inA = zeige(a, wechsel, inbox)
        inA.eingabe.text = "Hallo"
        inA.eingabe.diktatBeginnt()
        inA.eingabe.diktat("erfundener")
        #expect(inbox.draft(for: a) == "Hallo erfundener")

        let inB = zeige(b, wechsel, inbox)
        // Each room dictates and records with engines of its own: a late step of A cannot stop or feed B's.
        #expect(inA.dictation !== inB.dictation && inA.recorder !== inB.recorder)
        inA.eingabe.diktat("erfundener Satz")
        #expect(inA.eingabe.text == "Hallo erfundener", "A keeps what was dictated until the switch")
        #expect(inbox.draft(for: a) == "Hallo erfundener")
        inB.eingabe.diktat("erfundener Satz")
        inB.eingabe.diktat("")
        #expect(inB.eingabe.text.isEmpty)
        #expect(inbox.draft(for: b).isEmpty)

        // Back in A the text is typed text, and a late result adds nothing.
        let zurueck = zeige(a, wechsel, inbox)
        zurueck.eingabe.diktat("erfundener Satz spät")
        #expect(zurueck.eingabe.text == "Hallo erfundener")
        // A send of A that ends only now (an attachment still uploading at the switch) finds no dictation to stop.
        #expect(inA.eingabe.gesendet() == false)
    }

    @Test func theTextOfAnEditNeverBecomesTheNextChatsText() {
        let suite = Testsuite.name("raumwechsel-bearbeiten")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let wechsel = ChatRaumWechsel<ChatRaumStand>()

        let inA = zeige(a, wechsel, inbox)
        inA.eingabe.text = "Entwurf A"
        inA.eingabe.bearbeitungBeginnt("Alte Nachricht")
        inA.eingabe.text = "Neue Fassung"

        let inB = zeige(b, wechsel, inbox)
        #expect(inB.eingabe.text.isEmpty)
        #expect(inbox.draft(for: b).isEmpty)
        #expect(inbox.draft(for: a) == "Entwurf A", "the edited text was never A's draft")
        // The composer sees the edit mode end with the switch and tells the field on screen.
        #expect(inB.eingabe.bearbeitungEndet() == false)
        #expect(inB.eingabe.text.isEmpty)
        inB.eingabe.text = "Getippt in B"
        #expect(inbox.draft(for: b) == "Getippt in B")

        #expect(zeige(a, wechsel, inbox).eingabe.text == "Entwurf A")
    }

    #if DEBUG
    /// Reply reference and edit mode live in the chat's model, and every chat on screen has its own: the view
    /// keeps nothing of either. A model reused for the next chat would carry both over, and that is what fails here.
    @Test func aReplyReferenceAndAnEditStayWithTheirChat() throws {
        let suite = Testsuite.name("raumwechsel-antwort")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let wechsel = ChatRaumWechsel<ChatRaumStand>()
        func raum(_ id: String) -> RoomSummary { RoomSummary(id: id, name: "Erfunden", network: .telegram, preview: "") }
        let eigene = ChatMessage(id: "e", eventID: "$e", senderID: "@ich:labor", senderName: "Ich", body: "Um acht.",
                                 kind: .text, timestamp: Date(), isOwn: true)
        let fremde = ChatMessage(id: "f", eventID: "$f", senderID: "@mira:labor", senderName: "Mira", body: "Wann?",
                                 kind: .text, timestamp: Date(), isOwn: false)

        inbox.labSeedConversation(roomID: a, summary: raum(a), rows: [.message(fremde), .message(eigene)])
        let modellA = try #require(inbox.conversation)
        let inA = zeige(a, wechsel, inbox)
        inA.eingabe.text = "Entwurf A"
        modellA.replyingTo = fremde
        #expect(modellA.replyingTo != nil)
        modellA.beginneBearbeiten(eigene)
        #expect(modellA.bearbeitung?.id == "e")
        inA.eingabe.bearbeitungBeginnt(eigene.body)

        inbox.labSeedConversation(roomID: b, summary: raum(b), rows: [])
        let modellB = try #require(inbox.conversation)
        let inB = zeige(b, wechsel, inbox)
        #expect(modellB !== modellA)
        #expect(modellB.replyingTo == nil)
        #expect(modellB.bearbeitung == nil)
        #expect(inB.eingabe.text.isEmpty)

        // A reply chosen in A, then the switch: B's composer shows no reference either.
        modellA.bearbeitenAbbrechen()
        modellA.replyingTo = fremde
        #expect(modellB.replyingTo == nil)
        #expect(inbox.draft(for: a) == "Entwurf A")
    }
    #endif

    /// Anything of the room presented above the chat.
    private func zeigtBlatt(_ stand: ChatRaumStand) -> Bool {
        stand.showEmoji || stand.showGIF || stand.showAnhang || stand.showKontakt || stand.showStandort
            || stand.showUmfrage || stand.showCamera || stand.composerAnhang != nil || stand.anhangEntwurf != nil
            || stand.showGallery || stand.showProfile || stand.showSummary
    }

    @Test func anOpenSheetAndItsAttachmentDraftEndWithTheSwitch() {
        let suite = Testsuite.name("raumwechsel-blatt")
        defer { Testsuite.entferne(suite) }
        let inbox = posteingang(suite)
        let wechsel = ChatRaumWechsel<ChatRaumStand>()
        final class Zaehler { var freigaben = 0 }
        let zaehler = Zaehler()
        let datei = URL(fileURLWithPath: "/erfunden/bild.png")

        let inA = zeige(a, wechsel, inbox)
        #expect(!zeigtBlatt(inA))
        inA.showKontakt = true
        inA.showSearch = true
        inA.searchText = "erfunden"
        inA.anhangEntwurf = AnhangEntwurf(urls: [datei]) { zaehler.freigaben += 1 }
        inA.anhangText = "Unterschrift A"
        inA.composerAnhang = AnhangEntwurf(urls: [datei]) { zaehler.freigaben += 1 }
        #expect(zeigtBlatt(inA))

        let inB = zeige(b, wechsel, inbox)
        #expect(!zeigtBlatt(inB), "no sheet, popover or preview of A stands above B")
        #expect(!inB.showSearch && inB.searchText.isEmpty && inB.anhangText.isEmpty)
        #expect(zaehler.freigaben == 2, "both attachment drafts of A gave their files back")
        #expect(inA.istVerlassen && !inB.istVerlassen)

        // The body runs again for B: A is not left a second time, B stays.
        #expect(zeige(b, wechsel, inbox) === inB)
        #expect(zaehler.freigaben == 2)

        let zurueck = zeige(a, wechsel, inbox)
        #expect(!zeigtBlatt(zurueck) && !zurueck.showSearch)
        #expect(inB.istVerlassen)
    }
}

/// The first page of a chat opened for the first time gets a new scroll view; nothing else does (`ErsteSeite`).
@Suite struct ErsteSeiteTests {
    private let start = ErsteSeite.Bild(anzahl: 6, neueste: "$e-4999")
    private let seite = ErsteSeite.Bild(anzahl: 55, neueste: "$e-4999")

    private func neu(warGefuellt: Bool = false, folgt: Bool = true, ruht: Bool = true,
                     vorher: ErsteSeite.Bild? = nil, jetzt: ErsteSeite.Bild? = nil,
                     nach: Duration? = .milliseconds(130)) -> Bool {
        ErsteSeite.neueAnsicht(warGefuellt: warGefuellt, folgt: folgt, ruht: ruht, vorher: vorher ?? start,
                               jetzt: jetzt ?? seite, seitErstemBild: nach)
    }

    @Test func dieErsteSeiteUeberEinemKurzenStartBekommtEineNeueAnsicht() {
        #expect(neu())
    }

    @Test func einStapelDerSeineZeilenKenntBleibt() {
        #expect(!neu(warGefuellt: true))
    }

    @Test func werEinePositionHaeltOderRolltBehaeltSeineAnsicht() {
        #expect(!neu(folgt: false))
        #expect(!neu(ruht: false))
    }

    @Test func eineSpaeteSeiteLaesstDieZeilenStehen() {
        #expect(neu(nach: ErsteSeite.frist - .milliseconds(1)))
        #expect(!neu(nach: ErsteSeite.frist))
        #expect(!neu(nach: .seconds(5)))
        #expect(!neu(nach: nil))
    }

    @Test func nurAeltereZeilenZaehlen() {
        // The first rows of an empty timeline, the same rows again, a live message, fewer rows.
        #expect(!neu(vorher: .init(anzahl: 0, neueste: nil), jetzt: start))
        // Nothing was on screen yet, whatever its newest row is called.
        #expect(!neu(vorher: .init(anzahl: 0, neueste: seite.neueste)))
        #expect(!neu(vorher: seite, jetzt: seite))
        #expect(!neu(jetzt: .init(anzahl: 7, neueste: "$e-5000")))
        #expect(!neu(vorher: seite, jetzt: start))
    }
}
