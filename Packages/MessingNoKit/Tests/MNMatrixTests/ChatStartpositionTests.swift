import CoreGraphics
import Foundation
import MNCore
import Testing
@testable import MNMatrix

/// Where a chat stands when it opens or comes forward again (issue #79): at its first unread message when there is
/// one, otherwise at its newest message; also after a chat switch and while media load late. The views feed these
/// rules (`ChatStartposition`, `Markenhalt`, `ChatEnde`), so the cases run them the way the views do. Invented rows.
private struct Ansicht {
    var start = ChatStartposition()
    var halt = Markenhalt()
    var ende = ChatEnde()
    /// Jumps to the end the view made.
    var endeSpruenge = 0
    /// Runs of the hold at the marker that started.
    var haltLaeufe = 0
    var zeilen = 0

    /// The rows changed: the start rule decides, then the hold asks for the rows of this moment.
    mutating func zeilen(_ anzahl: Int, marke: Bool, fokus: Bool = false, nutzerRollt: Bool = false) {
        zeilen = anzahl
        switch start.zeilen(leer: anzahl == 0, fokus: fokus, startetAnMarke: marke) {
        case .ansEnde:
            ende.ansEnde()
            endeSpruenge += 1
        case .loslassen:
            ende.loslassen()
        case .nichts:
            break
        }
        halte(marke: marke && !fokus, nutzerRollt: nutzerRollt)
    }

    /// One run of the hold, all its rounds.
    mutating func halte(marke: Bool, nutzerRollt: Bool = false) {
        guard halt.darfLaufen(aktiv: marke, offen: start.offen, zeilen: zeilen, nutzerRollt: nutzerRollt) else { return }
        haltLaeufe += 1
        halt.gelandet()
    }

    /// The reader scrolls by gesture.
    mutating func leserRollt() {
        start.abschliessen()
        halt.leserRollt()
    }

    /// A message of this device arrived at the end.
    mutating func eigeneNachricht(_ anzahl: Int, marke: Bool) {
        start.abschliessen()
        ende.ansEnde()
        endeSpruenge += 1
        zeilen(anzahl, marke: marke)
    }

    /// A warm chat came forward with a marker in place.
    mutating func markenSprung() {
        if start.markenSprung() == .loslassen { ende.loslassen() }
        halt.neuerSprung()
        halte(marke: true)
    }

    /// The scroll view reports a geometry; true when the chat must be brought to its end now.
    mutating func geometrie(_ versatz: CGFloat, _ inhalt: CGFloat, sicht: CGFloat = 600) -> Bool {
        ende.lage(ChatFolgen.Lage(versatz: versatz, inhalt: inhalt, unten: inhalt - versatz - sicht), neueste: "n\(zeilen)")
    }

    /// A warm chat came forward with nothing to stand at but its end.
    mutating func endeSprung() {
        if start.endeSprung() == .ansEnde {
            ende.ansEnde()
            endeSpruenge += 1
        }
    }
}

@MainActor
@Suite struct ChatStartpositionTests {
    // MARK: Opening

    @Test func nichtsUngelesenOeffnetAmEndeUndFolgt() {
        var ansicht = Ansicht()
        ansicht.zeilen(0, marke: false)
        #expect(ansicht.endeSpruenge == 0)
        ansicht.zeilen(30, marke: false)
        #expect(ansicht.endeSpruenge == 1)
        #expect(ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 0)
        // An older page or a receipt changes the rows: one decision per open, no second jump.
        ansicht.zeilen(80, marke: false)
        #expect(ansicht.endeSpruenge == 1)
    }

    @Test func nachDerRueckfederungFolgenDieNaechstenScheibenBisZumEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(6, marke: false)
        // Mac lab #92. The view stood 34 pt past the end, then the first page grew by 90 pt.
        _ = ansicht.geometrie(203, 847, sicht: 678)
        let feder = ansicht.geometrie(169, 937, sicht: 678)
        #expect(feder)
        ansicht.zeilen(56, marke: false)
        let seite = ansicht.geometrie(169, 5219, sicht: 678)
        #expect(seite)
        _ = ansicht.geometrie(4575, 5219, sicht: 678)
        let zurueck = ansicht.geometrie(4400, 5309, sicht: 678)
        #expect(!zurueck)
        #expect(!ansicht.ende.folgt)
    }

    /// The reproduced case of issue #79 (build 1904, 20.11.2026): the timeline is built with its rows already in
    /// place, so there is no change of rows to decide on. It decides at once, and the older rows that the slices put
    /// above the first picture then bring the chat to its end again instead of leaving it at the top.
    @Test func eineZeitleisteMitVorhandenenZeilenStehtNachIhremAufbauAmEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(42, marke: false)
        #expect(ansicht.endeSpruenge == 1)
        #expect(ansicht.ende.folgt)
        // First picture: six rows, shorter than the view. Then the slices grow the content from its top.
        let erstesBild = ansicht.geometrie(0, 600)
        let ersteScheibe = ansicht.geometrie(0, 780)
        let nachgezogen = ansicht.geometrie(180, 780)
        let zweiteScheibe = ansicht.geometrie(180, 990)
        #expect(!erstesBild)
        #expect(ersteScheibe)
        #expect(!nachgezogen)
        #expect(zweiteScheibe)
    }

    /// What the installed build did: no decision, so the rule stayed with a reader who holds the position. The same
    /// slices then pull nothing, and the chat stands at the top of its loaded rows with the newest message below.
    @Test func ohneEntscheidungBleibtDerChatUeberSeinemEnde() {
        var ende = ChatEnde()
        let ueberlauf = ende.lage(ChatFolgen.Lage(versatz: 0, inhalt: 780, unten: 180), neueste: "n42")
        let weiter = ende.lage(ChatFolgen.Lage(versatz: 0, inhalt: 990, unten: 390), neueste: "n42")
        #expect(!ueberlauf)
        #expect(!weiter)
        #expect(!ende.folgt)
        #expect(ende.knopfZeigen(unten: 390, nutzerRollt: false))
    }

    @Test func ungelesenOeffnetAnDerMarkeUndFolgtDemEndeNicht() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true)
        #expect(ansicht.endeSpruenge == 0)
        #expect(!ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 1)
    }

    /// The newest rows are on screen first; the marker finds its place when the page with the first unread message
    /// arrives. The chat then goes to the marker and gives up the end it followed until then.
    @Test func dieMarkeNachDenErstenZeilenLoestDasEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(30, marke: false)
        #expect(ansicht.ende.folgt)
        ansicht.zeilen(81, marke: true)
        #expect(!ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 1)
    }

    /// A chat opened at one message: a search hit, or the message of a notification (the tap on a push).
    @Test func eineGefundeneNachrichtBehaeltIhrenEigenenSprung() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true, fokus: true)
        #expect(ansicht.endeSpruenge == 0)
        #expect(!ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 0)
    }

    /// The rows around the message of a push arrive in several steps, with and without a marker among them: none of
    /// them takes the chat to its end or to the marker, away from the message it was opened for.
    @Test func eineAusDerMitteilungGeoeffneteNachrichtBleibtBeimNachladenStehen() {
        var ansicht = Ansicht()
        ansicht.zeilen(1, marke: false, fokus: true)
        ansicht.zeilen(41, marke: false, fokus: true)
        ansicht.zeilen(92, marke: true, fokus: true)
        ansicht.zeilen(91, marke: false, fokus: true)
        #expect(ansicht.endeSpruenge == 0)
        #expect(!ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 0)
    }

    // MARK: After the opening (issues #77 and #79)

    @Test func nachTastaturOderScrollbalkenKeineRueckkehrZurMarke() {
        var start = ChatStartposition()
        _ = start.markenSprung()
        start.bewegung(versatz: 200, wachstum: 0) // the opening jump
        start.gelandet()
        start.bewegung(versatz: 100, wachstum: 100) // a row above grows
        #expect(start.offen)
        start.bewegung(versatz: -42, wachstum: 0)
        let korrigiert = start.markeVerschoben(vorher: 22, jetzt: 71, letzteVorher: "134", letzteJetzt: "134", nutzerRollt: false)
        #expect(!korrigiert)
        _ = start.markenSprung()
        start.bewegung(versatz: -42, wachstum: 0)
        #expect(start.offen)
    }

    @Test func nurEineSpaetVorangestellteSeiteKorrigiertDieStartmarke() {
        var start = ChatStartposition()
        func verschoben(letzte: String = "134", rollt: Bool = false) -> Bool {
            start.markeVerschoben(vorher: 20, jetzt: 69, letzteVorher: "134", letzteJetzt: letzte, nutzerRollt: rollt)
        }
        #expect(!verschoben())
        _ = start.zeilen(leer: false, fokus: false, startetAnMarke: true)
        #expect(verschoben())
        #expect(!verschoben(letzte: "135"))
        #expect(!verschoben(rollt: true))
        start.abschliessen()
        #expect(!verschoben())
    }

    /// The reported regression: a chat stood at its marker, the reader touched nothing, and every message that
    /// arrived started the hold again and pulled the chat back up to the marker.
    @Test func eineAnkommendeNachrichtZiehtNichtZurMarkeZurueck() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true)
        #expect(ansicht.haltLaeufe == 1)
        ansicht.zeilen(42, marke: true)
        ansicht.zeilen(43, marke: true)
        #expect(ansicht.haltLaeufe == 1)
    }

    /// Issue #77: an own message brings the chat to its end, and the hold must not take it back.
    @Test func eineEigeneNachrichtBleibtAmEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true)
        ansicht.eigeneNachricht(42, marke: true)
        #expect(ansicht.endeSpruenge == 1)
        #expect(ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 1)
    }

    /// Batches that arrive faster than the hold's rounds cancel its run: the next batch starts it again until one
    /// run got through.
    @Test func derHaltWiederholtSichBisErEinmalDurchlief() {
        var halt = Markenhalt()
        #expect(halt.darfLaufen(aktiv: true, offen: true, zeilen: 41, nutzerRollt: false))
        // Cancelled by the next batch before its last round: not landed.
        #expect(halt.laeuft)
        #expect(halt.darfLaufen(aktiv: true, offen: true, zeilen: 91, nutzerRollt: false))
        halt.gelandet()
        #expect(!halt.darfLaufen(aktiv: true, offen: true, zeilen: 92, nutzerRollt: false))
    }

    @Test func derLeserUebernimmtUndNichtsSpringtMehr() {
        var ansicht = Ansicht()
        ansicht.zeilen(30, marke: false)
        ansicht.leserRollt()
        // The marker becomes provable only now: the reader stays where they are, the follow is theirs.
        ansicht.zeilen(81, marke: true)
        #expect(ansicht.haltLaeufe == 0)
        #expect(ansicht.ende.folgt)
    }

    @Test func ohneZeilenUndWaehrendDerLeserRolltLaeuftKeinHalt() {
        let halt = Markenhalt()
        #expect(!halt.darfLaufen(aktiv: true, offen: true, zeilen: 0, nutzerRollt: false))
        #expect(!halt.darfLaufen(aktiv: true, offen: true, zeilen: 41, nutzerRollt: true))
        #expect(!halt.darfLaufen(aktiv: false, offen: true, zeilen: 41, nutzerRollt: false))
        #expect(!halt.darfLaufen(aktiv: true, offen: false, zeilen: 41, nutzerRollt: false))
    }

    // MARK: A chat switch (warm chats)

    /// The reader scrolled up to old messages, left the chat and comes back with nothing unread: the chat stands at
    /// its end again, not where its hidden view was left.
    @Test func einWarmerChatOhneUngelesenesStehtWiederAmEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(120, marke: false)
        ansicht.leserRollt()
        _ = ansicht.geometrie(0, 4000)
        ansicht.ende.loslassen()
        #expect(!ansicht.ende.folgt)
        ansicht.endeSprung()
        #expect(ansicht.endeSpruenge == 2)
        #expect(ansicht.ende.folgt)
        // Standing above the end, the follow now asks for it.
        let zieht = ansicht.geometrie(0, 4000)
        #expect(zieht)
    }

    /// A warm chat with an old marker comes forward with nothing unread and gets a new view (it was left for another
    /// part of the app, so its view went). The model's jump to the end came before that view existed, and the first
    /// rows it sees still carry the old marker. The rebuild takes the marker away: the chat goes to its end.
    @Test func einWarmerChatMitNeuerAnsichtFolgtDemEndeSobaldDieAlteMarkeGeht() {
        var ansicht = Ansicht()
        ansicht.zeilen(81, marke: true)
        #expect(!ansicht.ende.folgt)
        ansicht.zeilen(80, marke: false)
        #expect(ansicht.endeSpruenge == 1)
        #expect(ansicht.ende.folgt)
        // And from there it is an open chat at its end: the next message moves nothing back up.
        ansicht.zeilen(81, marke: false)
        #expect(ansicht.endeSpruenge == 1)
    }

    /// Once the reader moved the chat, a marker that goes moves nothing.
    @Test func eineMarkeDieGehtZiehtDenLeserNichtAnsEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(81, marke: true)
        ansicht.leserRollt()
        ansicht.zeilen(80, marke: false)
        #expect(ansicht.endeSpruenge == 0)
        #expect(!ansicht.ende.folgt)
    }

    /// One view shows another chat (iPhone): the hold that landed for the chat before is not the new chat's.
    @Test func einAndererChatInDerselbenAnsichtBekommtSeinenEigenenHalt() {
        var halt = Markenhalt()
        halt.leserRollt()
        #expect(!halt.darfLaufen(aktiv: true, offen: true, zeilen: 41, nutzerRollt: false))
        halt = Markenhalt()
        #expect(halt.darfLaufen(aktiv: true, offen: true, zeilen: 41, nutzerRollt: false))
    }

    @Test func einWarmerChatMitUngelesenemStehtWiederAnDerMarke() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true)
        ansicht.leserRollt()
        #expect(ansicht.haltLaeufe == 1)
        ansicht.markenSprung()
        #expect(ansicht.haltLaeufe == 2)
        #expect(!ansicht.ende.folgt)
        // And once more it is over after it landed.
        ansicht.zeilen(42, marke: true)
        #expect(ansicht.haltLaeufe == 2)
    }

    /// A return whose marker is asked for also runs when the opening was over long ago (own message, jump button).
    @Test func derVerlangteSprungLaeuftAuchNachAbgeschlossenerOeffnung() {
        var halt = Markenhalt()
        halt.gelandet()
        halt.neuerSprung()
        #expect(halt.darfLaufen(aktiv: true, offen: false, zeilen: 41, nutzerRollt: false))
    }

    @Test func dasModellMeldetDenSprungAnsEndeOhneUngelesenes() async {
        let modell = ConversationModel(labRoomID: "!start:labor", summary: nil, rows: [])
        modell.ruhen()
        await modell.aufwachen(ungelesen: 0).value
        #expect(modell.endeSprung == 1)
        #expect(modell.markenSprung == 0)
    }

    /// Unread by the count, but no message to put the marker in front of: the chat stands at its end as a fresh open
    /// would, and says so once the pages are through.
    @Test func dasModellMeldetDenSprungAnsEndeOhnePlatzFuerDieMarke() async {
        let modell = ConversationModel(labRoomID: "!start:labor", summary: nil, rows: [])
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 3)
        #expect(modell.endeSprung == 0)
        await lauf.value
        #expect(modell.endeSprung == 1)
        #expect(modell.markenSprung == 0)
    }

    @Test func bildpauseZaehltNurDenRestVonFuenfzigMillisekunden() {
        let jetzt = ContinuousClock.now
        #expect(ConversationModel.restlicheBildpause(seit: jetzt - .milliseconds(15), jetzt: jetzt) == .milliseconds(35))
        #expect(ConversationModel.restlicheBildpause(seit: jetzt - .milliseconds(50), jetzt: jetzt) == nil)
        #expect(ConversationModel.restlicheBildpause(seit: jetzt - .seconds(1), jetzt: jetzt) == nil)
    }

    /// The new marker is in the published rows at the moment the view receives the jump,
    /// even when the previous build was published less than a frame ago.
    @Test func einWarmerChatVeroeffentlichtDieMarkeVorDemSprung() async {
        let modell = ConversationModel(labRoomID: "!start:labor", summary: nil, rows: [])
        let basis = Date(timeIntervalSince1970: 1_790_000_000)
        func posten(_ anzahl: Int, eigen: Bool) -> [Zeilenposten] {
            (1 ... anzahl).map { nummer in
                let zeit = basis.addingTimeInterval(Double(nummer) * 60)
                let nachricht = ChatMessage(id: "m\(nummer)", eventID: "m\(nummer)",
                                            senderID: eigen ? "@ich:example.org" : "@mira:example.org",
                                            senderName: eigen ? "Ich" : "Mira", body: "Text \(nummer)", kind: .text,
                                            timestamp: zeit, isOwn: eigen)
                return Zeilenposten(row: .message(nachricht), day: Calendar.current.startOfDay(for: zeit))
            }
        }
        // A first return publishes rows without a marker: only own messages.
        modell.labSetzePosten(posten(2, eigen: true))
        modell.ruhen()
        await modell.aufwachen(ungelesen: 3).value
        #expect(modell.markenSprung == 0)
        #expect(modell.endeSprung == 1)
        // The next one finds the marker in a build right behind that publication.
        modell.labSetzePosten(posten(20, eigen: false))
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 3)
        #expect(modell.markeAusstehend)
        await lauf.value
        #expect(modell.startetAnMarke)
        #expect(modell.rows.contains { $0.id == "read-marker" })
        #expect(modell.markenSprung == 1)
        #expect(modell.endeSprung == 1)
        #expect(modell.markeAusstehend)
    }

    /// Left again before the marker was decided: the chat rests, nothing jumps behind the open chat's back.
    @Test func einChatDerWiederGehtMeldetKeinenSprung() async {
        let modell = ConversationModel(labRoomID: "!start:labor", summary: nil, rows: [])
        modell.ruhen()
        let lauf = modell.aufwachen(ungelesen: 2)
        modell.ruhen()
        await lauf.value
        #expect(modell.endeSprung == 0)
        #expect(modell.markenSprung == 0)
    }

    // MARK: Media that load late

    /// At the end: a picture or a row of bot buttons grows after the open, and the chat is brought to its end again.
    @Test func nachladendeMedienHaltenEinenGelesenenChatAmEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(30, marke: false)
        let amEnde = ansicht.geometrie(1400, 2000)
        // A picture in view gets its height: the content grows, the offset stays.
        let bild = ansicht.geometrie(1400, 2240)
        let nachgezogen = ansicht.geometrie(1640, 2240)
        // Bot buttons under the newest message.
        let knoepfe = ansicht.geometrie(1640, 2300)
        #expect(!amEnde)
        #expect(bild)
        #expect(!nachgezogen)
        #expect(knoepfe)
        #expect(ansicht.ende.folgt)
    }

    /// At the marker: growth below it moves nothing, the first unread message stays at the top.
    @Test func nachladendeMedienZiehenEinenChatAnDerMarkeNichtAnsEnde() {
        var ansicht = Ansicht()
        ansicht.zeilen(41, marke: true)
        let anDerMarke = ansicht.geometrie(800, 4000)
        let gewachsen = ansicht.geometrie(800, 4240)
        #expect(!anDerMarke)
        #expect(!gewachsen)
        #expect(!ansicht.ende.folgt)
        #expect(ansicht.haltLaeufe == 1)
    }
}
