import Foundation
import MNCore
import MNTestSupport
import Testing
@testable import MNMatrix

private let deutsch = Locale(identifier: "de_DE")
private let englisch = Locale(identifier: "en_US")
private let ich = "@ich:mn.test"

private func reaktion(_ emoji: String = "👍", person: String = "Anna", senderID: String = "@anna:mn.test",
                      isOwn: Bool = false, zitat: String? = "Bis morgen", at seconds: TimeInterval = 2000,
                      eventID: String? = nil) -> LetzteReaktion {
    LetzteReaktion(emoji: emoji, person: person, senderID: senderID, isOwn: isOwn, zitat: zitat,
                   date: Date(timeIntervalSince1970: seconds), eventID: eventID)
}

private func nachricht(_ text: String = "Bis morgen", at seconds: TimeInterval = 1000, eventID: String? = "$a",
                       reaktion: LetzteReaktion? = nil) -> LastMessage {
    LastMessage(date: Date(timeIntervalSince1970: seconds), preview: text, sender: "Du", isOwn: true,
                eventID: eventID, reaktion: reaktion)
}

private func raum(direkt: Bool, reaktion: LetzteReaktion?) -> RoomSummary {
    var room = RoomSummary(id: "!r", name: "Wandergruppe", network: .whatsapp, preview: "Bis morgen", lastSender: "Du",
                           timestamp: Date(timeIntervalSince1970: 1000), isDirect: direkt)
    room.reaktion = reaktion
    return room
}

/// Issue #35: a reaction that is the newest interaction is the row's line, in the issue's wording.
@Suite struct ReaktionsvorschauTextTests {
    @Test func jederTextStehtAufDeutschUndEnglisch() {
        for schluessel in ChatlisteText.schluessel {
            let de = ChatlisteText.wert(schluessel, sprache: deutsch)
            let en = ChatlisteText.wert(schluessel, sprache: englisch)
            #expect(de != schluessel && !de.isEmpty, "Deutsch fehlt: \(schluessel)")
            #expect(en != schluessel && !en.isEmpty, "Englisch fehlt: \(schluessel)")
            #expect(de != en, "Nicht übersetzt: \(schluessel)")
        }
    }

    @Test func eineFremdeReaktionNenntInDerGruppeDenNamen() {
        #expect(Reaktionsvorschau.zeile(reaktion(), direkt: false, sprache: deutsch) == "Anna hat mit 👍 reagiert: „Bis morgen“")
        #expect(Reaktionsvorschau.zeile(reaktion(), direkt: false, sprache: englisch) == "Anna reacted with 👍: “Bis morgen”")
    }

    @Test func dieEigeneReaktionSagtDu() {
        let eigene = reaktion("❤️", person: "Christian", senderID: ich, isOwn: true)
        #expect(Reaktionsvorschau.zeile(eigene, direkt: false, sprache: deutsch) == "Du hast mit ❤️ reagiert: „Bis morgen“")
        #expect(Reaktionsvorschau.zeile(eigene, direkt: true, sprache: englisch) == "You reacted with ❤️: “Bis morgen”")
    }

    @Test func derDirektchatBrauchtKeinenNamen() {
        #expect(Reaktionsvorschau.zeile(reaktion(), direkt: true, sprache: deutsch) == "Hat mit 👍 reagiert: „Bis morgen“")
        #expect(Reaktionsvorschau.zeile(reaktion(), direkt: true, sprache: englisch) == "Reacted with 👍: “Bis morgen”")
        // One line: a long name gives way to its first name, the reaction stays readable.
        #expect(Reaktionsvorschau.zeile(reaktion(person: "Maximiliane Hohenstaufen-Westerkamp", zitat: nil), direkt: false,
                                        sprache: deutsch) == "Maximiliane hat mit 👍 reagiert")
        #expect(Reaktionsvorschau.kurz("Anna Beispiel") == "Anna Beispiel")
        #expect(Reaktionsvorschau.kurz("Donaudampfschifffahrtskapitän") == "Donaudampfschi…")
        // A person whose name is unknown is never invented.
        #expect(Reaktionsvorschau.zeile(reaktion(person: ""), direkt: false, sprache: deutsch) == "Hat mit 👍 reagiert: „Bis morgen“")
    }

    @Test func ohneZitatEndetDerSatzNachDerReaktion() {
        #expect(Reaktionsvorschau.zeile(reaktion(zitat: nil), direkt: false, sprache: deutsch) == "Anna hat mit 👍 reagiert")
        #expect(Reaktionsvorschau.zeile(reaktion(zitat: ""), direkt: true, sprache: englisch) == "Reacted with 👍")
    }

    @Test func dasZitatIstGekuerztUndGesaeubert() {
        let lang = String(repeating: "Wort ", count: 30)
        let auszug = Reaktionsvorschau.auszug(lang)
        #expect(auszug?.count == Fremdtext.reaktionBezugGrenze + 1)
        #expect(auszug?.hasSuffix("…") == true)
        #expect(Reaktionsvorschau.auszug("Zeile eins\nZeile\u{202E} zwei") == "Zeile eins Zeile zwei")
        #expect(Reaktionsvorschau.auszug(" \n ") == nil)
        #expect(Reaktionsvorschau.person("Anna Beispiel (WA)") == "Anna Beispiel")
        #expect(Reaktionsvorschau.person(String(repeating: "N", count: 90)).count == Fremdtext.reaktionNameGrenze)
    }
}

/// What the row shows: the reaction instead of the message, and the message again when the reaction is gone.
@Suite struct ReaktionsvorschauZeileTests {
    @Test func dieZeileZeigtDieReaktionStattDerLetztenNachricht() {
        let gruppe = raum(direkt: false, reaktion: reaktion())
        #expect(gruppe.rowLine == Reaktionsvorschau.zeile(reaktion(), direkt: false))
        #expect(gruppe.previewLine == gruppe.rowLine)
        #expect(raum(direkt: true, reaktion: reaktion()).rowLine == Reaktionsvorschau.zeile(reaktion(), direkt: true))
    }

    @Test func ohneReaktionBleibtDieLetzteNachricht() {
        #expect(raum(direkt: false, reaktion: nil).rowLine == "Du: Bis morgen")
        #expect(raum(direkt: true, reaktion: nil).rowLine == "Bis morgen")
    }

    @Test func zeitZaehlerUndEinordnungBleibenDieDerNachricht() {
        var ohne = raum(direkt: false, reaktion: nil)
        ohne.unread = 1
        var mit = ohne
        mit.reaktion = reaktion()
        #expect(mit.timestamp == ohne.timestamp)
        #expect(mit.unread == ohne.unread && mit.hasUnread == ohne.hasUnread)
        #expect(mit.section == ohne.section)
        #expect(mit.activity == ohne.activity)
        // A reaction that is newer than the other room's message does not lift its room above it.
        var neuererRaum = RoomSummary(id: "!z", name: "Später", network: .whatsapp, preview: "x",
                                      timestamp: Date(timeIntervalSince1970: 1500))
        neuererRaum.unread = 1
        let jetzt = Date()
        let sortiert = InboxOrder.sorted([mit, neuererRaum], section: \.section, date: { $0.anzeigezeit(jetzt: jetzt) }, id: \.id)
        #expect(sortiert.map(\.id) == ["!z", "!r"])
    }

    @Test func nurAbsenderLaesstKeinenNachrichtentextImZitat() {
        var gruppe = raum(direkt: false, reaktion: reaktion(zitat: "Geheimer Text"))
        gruppe.wendeReaktionsregelAn(zeigtText: false, eigeneGhosts: [])
        #expect(gruppe.reaktion?.zitat == nil)
        #expect(!gruppe.rowLine.contains("Geheimer Text"))
        #expect(gruppe.rowLine == Reaktionsvorschau.zeile(reaktion(zitat: nil), direkt: false))

        var offen = raum(direkt: false, reaktion: reaktion(zitat: "Geheimer Text"))
        offen.wendeReaktionsregelAn(zeigtText: true, eigeneGhosts: [])
        #expect(offen.reaktion?.zitat == "Geheimer Text")
    }

    @Test func dieDatenschutzwahlDesDienstesEntscheidet() {
        var policy = NotificationPolicy()
        policy.setPreview(.absender, for: .whatsapp)
        #expect(policy.preview(for: .whatsapp) != .text)
        #expect(policy.preview(for: .signal) == .text)
        policy.previewDefault = .nichts
        #expect(policy.preview(for: .signal) != .text)
    }

    @Test func eineReaktionUnterDemEigenenGhostIstDieEigene() {
        var gruppe = raum(direkt: false, reaktion: reaktion(person: "Christian", senderID: "@whatsapp_49:mn.test"))
        gruppe.wendeReaktionsregelAn(zeigtText: true, eigeneGhosts: ["@whatsapp_49:mn.test"])
        #expect(gruppe.reaktion?.isOwn == true)
        #expect(gruppe.rowLine == Reaktionsvorschau.zeile(reaktion(isOwn: true), direkt: false))
    }

    @Test func einladungUndStatusfeedZeigenKeineReaktion() {
        var einladung = raum(direkt: false, reaktion: reaktion())
        einladung.isInvite = true
        #expect(einladung.rowLine == "Einladung")
        var feed = raum(direkt: false, reaktion: reaktion())
        feed.isStatusFeed = true
        #expect(feed.reaktionszeile == nil)
    }

    @Test func derSchluesselhinweisBleibtVorDerReaktion() {
        var ohneSchluessel = raum(direkt: false, reaktion: reaktion())
        ohneSchluessel.keyFailure = .unknown
        #expect(ohneSchluessel.reaktionszeile == nil)
        #expect(ohneSchluessel.previewLine == ohneSchluessel.previewText)
    }
}

/// Where the reaction comes from: the newest page of the look-up, and the room list's message decides how long it stays.
@Suite struct ReaktionsvorschauQuelleTests {
    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func annotation(_ id: String, key: Any? = "👍", ziel: String = "$a", ts: Int = 2_000_000,
                            sender: String = "@anna:mn.test", redacted: Bool = false) -> [String: Any] {
        var relation: [String: Any] = ["rel_type": "m.annotation", "event_id": ziel]
        if let key { relation["key"] = key }
        var event: [String: Any] = ["event_id": id, "type": "m.reaction", "sender": sender, "origin_server_ts": ts,
                                    "content": redacted ? [:] : ["m.relates_to": relation]]
        if redacted { event["unsigned"] = ["redacted_because": ["type": "m.room.redaction"]] }
        return event
    }

    private let text: [String: Any] = ["event_id": "$a", "type": "m.room.message", "sender": "@ich:mn.test",
                                       "origin_server_ts": 1_000_000, "content": ["body": "Bis morgen"]]

    @Test func dieNeuesteSeiteFragtAuchNachReaktionenDieSeitenDahinterNicht() throws {
        func filter(from: String?) throws -> String {
            let request = try LastMessageEvents.request(homeserver: "https://mn.test", roomID: "!a", accessToken: "t", from: from)
            let url = try #require(request.url)
            return try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "filter" }?.value)
        }
        #expect(try filter(from: nil).contains("m.reaction"))
        #expect(try filter(from: nil).contains("m.room.message"))
        #expect(try !filter(from: "s1").contains("m.reaction"))
    }

    @Test func eineReaktionNachDerLetztenNachrichtIstDieNeuesteInteraktion() throws {
        let page = try LastMessageEvents.decode(json(["chunk": [annotation("$r"), text]]))
        #expect(page.neuesteReaktion == Reaktionsereignis(eventID: "$r", sender: "@anna:mn.test", emoji: "👍", zielEventID: "$a",
                                                         timestamp: Date(timeIntervalSince1970: 2000)))
        #expect(page.eventIDs == ["$a"]) // the reaction is still no message of its own
    }

    @Test func eineNeuereNachrichtErsetztDieReaktion() throws {
        var neuer = text
        neuer["event_id"] = "$b"
        neuer["origin_server_ts"] = 3_000_000
        let page = try LastMessageEvents.decode(json(["chunk": [neuer, annotation("$r"), text]]))
        #expect(page.neuesteReaktion == nil)
        #expect(page.eventIDs == ["$b", "$a"])
    }

    @Test func eineZurueckgenommeneReaktionFaelltAufDieLetzteNachrichtZurueck() throws {
        let page = try LastMessageEvents.decode(json(["chunk": [annotation("$r", redacted: true), text]]))
        #expect(page.neuesteReaktion == nil)
        #expect(page.eventIDs == ["$a"])
        #expect(page.redactedEventIDs == ["$r"])
    }

    @Test func nurDieAllerneuesteReaktionZaehlt() throws {
        // A bridge relays a removal as an empty key: the older reaction behind it must not come back.
        let leer = try LastMessageEvents.decode(json(["chunk": [annotation("$weg", key: ""), annotation("$alt", key: "❤️"), text]]))
        #expect(leer.neuesteReaktion == nil)
        let zwei = try LastMessageEvents.decode(json(["chunk": [annotation("$neu", key: "🎉", ts: 3_000_000), annotation("$alt", key: "❤️"), text]]))
        #expect(zwei.neuesteReaktion?.emoji == "🎉")
        // A text key is no emoji this app shows.
        let wort = try LastMessageEvents.decode(json(["chunk": [annotation("$w", key: "Zustimmung"), text]]))
        #expect(wort.neuesteReaktion == nil)
    }

    @Test func eineBearbeitungVorDerReaktionAendertNichts() throws {
        let edit: [String: Any] = ["event_id": "$e", "type": "m.room.message", "sender": "@ich:mn.test", "origin_server_ts": 2_500_000,
                                   "content": ["m.relates_to": ["rel_type": "m.replace", "event_id": "$a"]]]
        let page = try LastMessageEvents.decode(json(["chunk": [edit, annotation("$r"), text]]))
        #expect(page.neuesteReaktion?.eventID == "$r")
    }

    @Test func dieReaktionNenntPersonEigenUndZitat() {
        let ereignis = Reaktionsereignis(eventID: "$r", sender: "@anna:mn.test", emoji: "👍", zielEventID: "$a",
                                         timestamp: Date(timeIntervalSince1970: 2000))
        let fremd = LetzteReaktion(ereignis, name: "Anna Beispiel (WA)", ownUserID: ich, ziel: nachricht())
        #expect(fremd == reaktion(person: "Anna Beispiel", eventID: "$r"))
        // Without a name from the server the localpart stands in, never an invented name.
        #expect(LetzteReaktion(ereignis, name: nil, ownUserID: ich, ziel: nachricht()).person == "anna")
        #expect(LetzteReaktion(ereignis, name: "Ich", ownUserID: "@anna:mn.test", ziel: nachricht()).isOwn)
        // A target that could not be read, or one without key, leaves no quote.
        #expect(LetzteReaktion(ereignis, name: "Anna", ownUserID: ich, ziel: nil).zitat == nil)
        var ohneSchluessel = nachricht("")
        ohneSchluessel.keyFailure = .unknown
        #expect(LetzteReaktion(ereignis, name: "Anna", ownUserID: ich, ziel: ohneSchluessel).zitat == nil)
    }

    @Test func dieRaumlisteBehaeltIhreNachrichtUndBekommtDieReaktionDazu() {
        let gelistet = nachricht(eventID: nil)
        let gefunden = nachricht(reaktion: reaktion())
        guard case .message(let gezeigt) = LatestFact.message(gelistet).completed(by: gefunden) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(gezeigt.reaktion == reaktion())
        #expect(gezeigt.date == gelistet.date && gezeigt.preview == gelistet.preview)
        // Without a listed message the look-up's own result counts, reaction included.
        #expect(LatestFact.none.completed(by: gefunden) == .message(gefunden))
    }

    @Test func eineReaktionNachDerGelistetenNachrichtBleibtDieNeuesteInteraktion() {
        // The room list names a message newer than the look-up's message, but the reaction came after both.
        let gelistet = nachricht("Dazwischen", at: 1500, eventID: nil)
        guard case .message(let gezeigt) = LatestFact.message(gelistet).completed(by: nachricht(reaktion: reaktion(at: 2000)))
        else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(gezeigt.preview == "Dazwischen" && gezeigt.reaktion == reaktion(at: 2000))
    }

    @Test func eineNeuereGelisteteNachrichtVerdraengtDieGefundeneReaktion() {
        // The look-up ran before the new message: the room list already names it, the reaction is no longer newest.
        let neu = nachricht("Neue Nachricht", at: 3000, eventID: nil)
        #expect(LatestFact.message(neu).completed(by: nachricht(reaktion: reaktion())) == .message(neu))
    }

    @Test func nachDerRuecknahmeFindetDerBlickNurNochDieNachricht() {
        let gelistet = nachricht(eventID: nil)
        guard case .message(let gezeigt) = LatestFact.message(gelistet).completed(by: nachricht(reaktion: nil)) else {
            Issue.record("keine Nachricht")
            return
        }
        #expect(gezeigt.reaktion == nil)
    }
}

/// A reaction moves no marker, so the room asks for another look itself.
@Suite @MainActor struct ReaktionsvorschauBlickTests {
    private actor Zaehler {
        private(set) var laeufe = 0
        private var wartende: [CheckedContinuation<Void, Never>] = []
        private var offen = false

        func lauf() async -> LastMessageOutcome {
            laeufe += 1
            if !offen { await withCheckedContinuation { wartende.append($0) } }
            return .nothing
        }

        func oeffne() {
            offen = true
            wartende.forEach { $0.resume() }
            wartende = []
        }
    }

    /// Every finished pass, buffered: a pass that ends before the test asks is not lost.
    private func durchgaenge(_ resolver: LastMessageResolver<String>) -> AsyncStream<Void> {
        AsyncStream { strom in resolver.onChange = { strom.yield() } }
    }

    @Test func eineReaktionLoestEinenWeiterenBlickAus() async {
        let zaehler = Zaehler()
        await zaehler.oeffne()
        let resolver = LastMessageResolver<String> { _ in await zaehler.lauf() }
        let fertig = durchgaenge(resolver)
        let marke = LastMessageMarker(.none, unread: 0)
        resolver.look(at: [.init(id: "r", marker: marke, source: "r")])
        #expect(await Warten.ereignis(in: fertig) != nil)
        #expect(await zaehler.laeufe == 1)
        resolver.look(at: [.init(id: "r", marker: marke, source: "r")]) // the same marker asks for nothing
        resolver.lookAgain("r")
        #expect(await Warten.ereignis(in: fertig) != nil)
        #expect(await zaehler.laeufe == 2)
    }

    @Test func mehrereReaktionenWaehrendEinesBlicksSindEinWeitererBlick() async {
        let zaehler = Zaehler()
        let resolver = LastMessageResolver<String> { _ in await zaehler.lauf() }
        let fertig = durchgaenge(resolver)
        resolver.look(at: [.init(id: "r", marker: LastMessageMarker(.none, unread: 0), source: "r")])
        for _ in 0..<5 { resolver.lookAgain("r") }
        await zaehler.oeffne()
        #expect(await Warten.ereignis(in: fertig) != nil)
        #expect(await zaehler.laeufe == 2)
    }

    @Test func einUnbekannterRaumBekommtKeinenBlick() async {
        let zaehler = Zaehler()
        let resolver = LastMessageResolver<String> { _ in await zaehler.lauf() }
        resolver.lookAgain("fremd")
        #expect(await zaehler.laeufe == 0)
    }
}
