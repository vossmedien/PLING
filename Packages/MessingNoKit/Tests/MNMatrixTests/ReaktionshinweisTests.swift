import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Reaction hints: what counts as a live reaction on an own message, when it stays silent, the wording, the grouping
/// and the memory that survives a restart. Only invented ids and text.
@Suite("Reaktionshinweis")
struct ReaktionshinweisTests {
    private let eigen = "@ich:mn.test"
    private let ziel = Reaktionsziel(eventID: "$eigene", istEigene: true, bezug: "„Schick mir die PDF…“")

    private func ereignis(_ key: String = "❤️", sender: String = "@tobi:mn.test", ziel: String = "$eigene",
                          rel: String = "m.annotation") -> Reaktionsereignis? {
        let json = #"{"m.relates_to":{"rel_type":"\#(rel)","event_id":"\#(ziel)","key":"\#(key)"}}"#
        return Reaktionsereignis(contentJSON: json, eventID: "$r1", sender: sender, timestamp: 1_700_000_000_000)
    }

    @Test("Eine Annotation mit Emoji und Ziel wird gelesen")
    func liestAnnotation() throws {
        let event = try #require(ereignis())
        #expect(event.emoji == "❤️")
        #expect(event.zielEventID == "$eigene")
        #expect(event.sender == "@tobi:mn.test")
        #expect(event.timestamp == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test("Entfernen, Ersetzen und fremde Relationen ergeben kein Ereignis")
    func entfernenUndErsetzen() {
        #expect(ereignis("", rel: "m.annotation") == nil) // leerer Schlüssel: Entfernen über eine Bridge
        #expect(ereignis("❤️", rel: "m.replace") == nil)
        #expect(ereignis("❤️", ziel: "") == nil)
        #expect(Reaktionsereignis(contentJSON: "{}", eventID: "$r", sender: "@a:b", timestamp: 0) == nil)
    }

    @Test("Reaktion auf eine eigene Nachricht ergibt einen Hinweis")
    func eigeneNachricht() throws {
        let lage = ReaktionshinweisLage()
        #expect(ReaktionshinweisRegel.grund(try #require(ereignis()), eigenUserID: eigen, ziel: ziel, lage: lage) == nil)
    }

    @Test("Eigene Reaktion und fremde Nachricht bleiben still")
    func eigeneReaktionUndFremdeNachricht() throws {
        #expect(ReaktionshinweisRegel.grund(try #require(ereignis(sender: eigen)), eigenUserID: eigen, ziel: ziel,
                                            lage: .init()) == .eigeneReaktion)
        let fremd = Reaktionsziel(eventID: "$fremd", istEigene: false, bezug: "„Hallo“")
        #expect(ReaktionshinweisRegel.grund(try #require(ereignis()), eigenUserID: eigen, ziel: fremd,
                                            lage: .init()) == .zielNichtEigen)
        #expect(ReaktionshinweisRegel.grund(try #require(ereignis()), eigenUserID: eigen, ziel: nil,
                                            lage: .init()) == .zielUnbekannt)
    }

    @Test("Stumm, archiviert, zurückgestellt, pausiert und Richtlinie schalten den Hinweis aus")
    func stilleLagen() throws {
        let event = try #require(ereignis())
        let faelle: [(ReaktionshinweisLage, ReaktionshinweisGrund)] = [
            (.init(stumm: true), .stumm), (.init(archiviert: true), .archiviert),
            (.init(zurueckgestellt: true), .zurueckgestellt), (.init(pausiert: true), .pausiert),
            (.init(richtlinieErlaubt: false), .richtlinie),
        ]
        for (lage, grund) in faelle {
            #expect(ReaktionshinweisRegel.grund(event, eigenUserID: eigen, ziel: ziel, lage: lage) == grund)
        }
    }

    @Test("Offener Chat mit sichtbarer Nachricht zeigt keinen Toast")
    func offenerChat() throws {
        #expect(ReaktionshinweisRegel.grund(try #require(ereignis()), eigenUserID: eigen, ziel: ziel,
                                            lage: .init(chatSichtbar: true)) == .chatSichtbar)
    }

    @Test("Schalter und Gedächtnis gehen allen anderen Gründen vor")
    func schalterUndGedaechtnis() throws {
        let event = try #require(ereignis())
        #expect(ReaktionshinweisRegel.grund(event, eigenUserID: eigen, ziel: ziel,
                                            lage: .init(reaktionenAn: false)) == .ausgeschaltet)
        #expect(ReaktionshinweisRegel.grund(event, eigenUserID: eigen, ziel: ziel,
                                            lage: .init(stumm: true, bereitsGesehen: true)) == .bereitsGesehen)
    }

    @Test("Einzelner Hinweis nennt Person, Emoji und Bezug")
    func einzeltext() {
        let hinweis = Reaktionshinweis(id: "$r", roomID: "!a:mn.test", roomName: "Tobi", network: .whatsapp,
                                       person: "Tobi", emoji: "❤️", bezug: "„Schick mir die PDF…“",
                                       zielEventID: "$eigene", timestamp: Date())
        #expect(ReaktionshinweisText.einzel(hinweis) == "Tobi ❤️ auf „Schick mir die PDF…“")
        #expect(ReaktionshinweisText.darstellung([hinweis]).titel == "Tobi ❤️")
        #expect(ReaktionshinweisText.darstellung([hinweis]).unterzeile == "auf „Schick mir die PDF…“")
    }

    @Test("Mehrere Reaktionen werden zu einer Zeile zusammengefasst")
    func sammlung() {
        func hinweis(_ id: String, _ raum: String, _ person: String, _ emoji: String) -> Reaktionshinweis {
            Reaktionshinweis(id: id, roomID: raum, roomName: raum, network: .matrix, person: person, emoji: emoji,
                             bezug: "„Hallo“", zielEventID: "$e\(id)", timestamp: Date())
        }
        let zwei = [hinweis("1", "!a", "Tobi", "❤️"), hinweis("2", "!a", "Anna", "👍")]
        #expect(ReaktionshinweisText.sammlung(zwei) == "2 Reaktionen in 1 Chat")
        let drei = zwei + [hinweis("3", "!b", "Ben", "😂")]
        #expect(ReaktionshinweisText.sammlung(drei) == "3 Reaktionen in 2 Chats")
        #expect(ReaktionshinweisText.darstellung(drei).unterzeile == "Tobi ❤️ · Anna 👍 · Ben 😂")
    }

    @Test("Bezug kürzt Text und benennt Medien")
    func bezug() {
        #expect(ReaktionshinweisText.bezug(kind: .image("a.jpg"), body: "") == "dein Foto")
        #expect(ReaktionshinweisText.bezug(kind: .audio("a.m4a"), body: "") == "deine Sprachnachricht")
        #expect(ReaktionshinweisText.bezug(kind: .file("a.pdf"), body: "") == "deine Datei")
        let lang = String(repeating: "Wort ", count: 30)
        let kurz = ReaktionshinweisText.bezug(kind: .text, body: lang)
        #expect(kurz.hasPrefix("„Wort Wort"))
        #expect(kurz.hasSuffix("…“"))
        #expect(kurz.count <= 46)
        // `Fremdtext` turns line breaks into spaces and trims the edges; it does not collapse inner runs. The shared
        // rule wins over a second, reaction-only reformatting.
        #expect(ReaktionshinweisText.bezug(kind: .text, body: "  Hallo\n\nWelt  ") == "„Hallo  Welt“")
    }

    @Test("Fremdtext: RLO, Steuerzeichen und Überlänge im Bezug")
    func bezugSaeubert() {
        let roh = "Hallo\u{202E} Welt\u{0007} " + String(repeating: "x", count: 80)
        let bezug = ReaktionshinweisText.bezug(kind: .text, body: roh)
        #expect(!bezug.contains("\u{202E}"))
        #expect(!bezug.contains("\u{0007}"))
        #expect(bezug.hasPrefix("„Hallo Welt"))
        #expect(bezug.hasSuffix("…“"))
        #expect(bezug.count <= Fremdtext.reaktionBezugGrenze + 3) // two quotes and the ellipsis
    }

    @Test("Fremdtext: Personenname und Emoji-Key")
    func nameUndEmojiSaeubert() {
        #expect(InboxModel.cleanedName("Tobi\u{202E}\u{0007}") == "Tobi")
        #expect(InboxModel.cleanedName(String(repeating: "A", count: 80)).count == Fremdtext.reaktionNameGrenze)
        #expect(InboxModel.cleanedName("\u{202E}") == "Jemand")

        func key(_ wert: String) -> Reaktionsereignis? {
            let json = #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$e","key":"\#(wert)"}}"#
            return Reaktionsereignis(contentJSON: json, eventID: "$r", sender: "@t:mn.test", timestamp: 1_700_000_000_000)
        }
        #expect(key("❤️")?.emoji == "❤️")
        #expect(key("👍🏽")?.emoji == "👍🏽")
        #expect(key("like") == nil) // mehr als ein Graphem-Cluster
        #expect(key(":partyparrot:")?.emoji == ":partyparrot:") // Kurzname eines Dienstes (Slack)
        #expect(key("mxc://mn.test/abc")?.emoji == "✨") // eigenes Bild-Emoji (Telegram, Discord)
        #expect(key(":<script>:") == nil)
        #expect(key(String(repeating: "❤", count: 20)) == nil) // überlang
        let rlo = #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$e","key":"\u202E\u0007"}}"#
        #expect(Reaktionsereignis(contentJSON: rlo, eventID: "$r", sender: "@t:mn.test", timestamp: 0) == nil)
    }

    @Test("Nur frische Reaktionen nach dem Sync-Ready zählen")
    func frisch() {
        let bereit = Date(timeIntervalSince1970: 1_000)
        let jetzt = Date(timeIntervalSince1970: 1_100)
        #expect(ReaktionshinweisRegel.istFrisch(Date(timeIntervalSince1970: 1_010), syncBereit: bereit, jetzt: jetzt))
        #expect(!ReaktionshinweisRegel.istFrisch(Date(timeIntervalSince1970: 990), syncBereit: bereit, jetzt: jetzt))
        #expect(!ReaktionshinweisRegel.istFrisch(Date(timeIntervalSince1970: 500), syncBereit: bereit, jetzt: jetzt))
        #expect(!ReaktionshinweisRegel.istFrisch(Date(timeIntervalSince1970: 1_010), syncBereit: bereit,
                                                  jetzt: Date(timeIntervalSince1970: 1_200)))
    }

    @Test("Die Systemmitteilung bereinigt den Personennamen")
    func pushNameSaeubert() {
        let inhalt = ReaktionshinweisPush.inhalt(person: "Tobi\u{202E}\u{0007}", emoji: "❤️", zielMsgtype: nil,
                                                 zielBody: "Hallo", source: nil, roomID: "!a", zielEventID: "$m")
        #expect(inhalt.title == "Tobi ❤️")
    }

    @Test("Der Sprung zielt auf die Nachricht, nicht auf das Reaktionsereignis")
    func sprungziel() {
        let hinweis = Reaktionshinweis(id: "$reaktion", roomID: "!a:mn.test", roomName: "Tobi", network: .signal,
                                       person: "Tobi", emoji: "👍", bezug: "dein Foto",
                                       zielEventID: "$nachricht", timestamp: Date())
        #expect(hinweis.zielEventID == "$nachricht")
        #expect(hinweis.id == "$reaktion")
    }

    @Test("Gedächtnis überlebt einen Neustart und bleibt begrenzt")
    func gedaechtnis() {
        let suite = Testsuite.name("reaktionen.test")
        let defaults = Testsuite.defaults(name: suite)
        defer { Testsuite.entferne(suite) }
        let erst = ReaktionshinweisGedaechtnis(defaults: defaults)
        #expect(!erst.enthaelt("$r1"))
        erst.merke("$r1")
        #expect(erst.enthaelt("$r1"))
        // A new process reads the same list: a restart cannot repeat the hint.
        #expect(ReaktionshinweisGedaechtnis(defaults: defaults).enthaelt("$r1"))
        for i in 0..<(ReaktionshinweisGedaechtnis.grenze + 20) { erst.merke("$r\(i)") }
        #expect(!erst.enthaelt("$r1")) // oldest fell out
        #expect(erst.enthaelt("$r\(ReaktionshinweisGedaechtnis.grenze + 19)"))
        erst.leeren()
        #expect(!erst.enthaelt("$r0"))
    }

    @Test("Die Einstellung reist im Account-Data-Ereignis und bleibt für ältere Builds lesbar")
    func einstellungImKonto() throws {
        var policy = NotificationPolicy()
        #expect(policy.reactionsEnabled)
        policy.reactionsEnabled = false
        let data = try policy.encoded()
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["off_services"] as? [String])?.contains("~reactions:off") == true)
        let gelesen = try #require(NotificationPolicy(encoded: data))
        #expect(!gelesen.reactionsEnabled)
        // An older build keeps the value and reads it as nothing: the newer build still finds its switch.
        let alt = try JSONSerialization.data(withJSONObject: ["version": 1, "updated_at": 1,
                                                             "off_services": ["~reactions:off"], "off_kinds": []])
        #expect(NotificationPolicy(encoded: alt)?.reactionsEnabled == false)
        #expect(NotificationPolicy().isDefault)
        #expect(!policy.isDefault)
    }

    @Test("Die Systemmitteilung spricht nur für eigene Ziele und nie in stummen Chats")
    func pushErlaubt() {
        #expect(ReaktionshinweisPush.erlaubt(reaktionSender: "@tobi:mn.test", zielSender: eigen, eigen: eigen,
                                             reaktionenAn: true, stumm: false))
        #expect(!ReaktionshinweisPush.erlaubt(reaktionSender: eigen, zielSender: eigen, eigen: eigen,
                                              reaktionenAn: true, stumm: false))
        #expect(!ReaktionshinweisPush.erlaubt(reaktionSender: "@tobi:mn.test", zielSender: "@fremd:mn.test", eigen: eigen,
                                              reaktionenAn: true, stumm: false))
        #expect(!ReaktionshinweisPush.erlaubt(reaktionSender: "@tobi:mn.test", zielSender: eigen, eigen: eigen,
                                              reaktionenAn: false, stumm: false))
        #expect(!ReaktionshinweisPush.erlaubt(reaktionSender: "@tobi:mn.test", zielSender: eigen, eigen: eigen,
                                              reaktionenAn: true, stumm: true))
        #expect(!ReaktionshinweisPush.erlaubt(reaktionSender: "@tobi:mn.test", zielSender: nil, eigen: eigen,
                                              reaktionenAn: true, stumm: false))
    }

    @Test("Inhalt der Systemmitteilung nennt Person, Emoji, Bezug und das Sprungziel")
    func pushInhalt() {
        let inhalt = ReaktionshinweisPush.inhalt(person: "Tobi", emoji: "❤️", zielMsgtype: "m.image", zielBody: nil,
                                                 source: "WhatsApp · Direkt", roomID: "!a:mn.test", zielEventID: "$m")
        #expect(inhalt.title == "Tobi ❤️")
        #expect(inhalt.subtitle == "WhatsApp · Direkt")
        #expect(inhalt.body == "auf dein Foto")
        #expect(inhalt.roomID == "!a:mn.test")
        #expect(inhalt.eventID == "$m") // the message, not the reaction
    }

    @Test("Die globale Pushregel trifft nur Reaktionen auf eigene Nachrichten")
    func pushregel() throws {
        let rule = PushRuleSync.reactionRule(userID: eigen)
        let conditions = try #require(rule["conditions"] as? [[String: Any]])
        #expect(conditions.contains { $0["kind"] as? String == "event_match" && $0["pattern"] as? String == "m.reaction" })
        let related = try #require(conditions.first { $0["kind"] as? String == "im.nheko.msc3664.related_event_match" })
        #expect(related["rel_type"] as? String == "m.annotation")
        #expect(related["key"] as? String == "sender")
        #expect(related["pattern"] as? String == eigen)
        let actions = try #require(rule["actions"] as? [Any])
        #expect(actions.contains { $0 as? String == "notify" })
    }

    @Test("Bestand prüft Inhalt, Schalter und Abwesenheit der Reaktionsregel")
    func bestand() throws {
        func daten(_ rule: [String: Any]?) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["global": ["override": rule.map { [$0] } ?? []]])
        }
        var passend = PushRuleSync.reactionRule(userID: eigen)
        passend["rule_id"] = PushRuleSync.reactionsRuleID
        passend["enabled"] = true
        #expect(try PushRuleSync.bestand(daten(passend), userID: eigen).reactions)

        var falsch = passend
        falsch["conditions"] = [["kind": "event_match", "key": "type", "pattern": "m.room.message"]]
        let falschBestand = try PushRuleSync.bestand(daten(falsch), userID: eigen)
        #expect(falschBestand.reactionsVorhanden && !falschBestand.reactionsPasst && !falschBestand.reactions)

        var aus = passend
        aus["enabled"] = false
        let ausBestand = try PushRuleSync.bestand(daten(aus), userID: eigen)
        #expect(ausBestand.reactionsVorhanden && ausBestand.reactionsPasst && !ausBestand.reactionsAktiv
                && !ausBestand.reactions)

        #expect(!(try PushRuleSync.bestand(daten(nil), userID: eigen).reactions))
        let request = try #require(PushRuleSync.reactionRequest(homeserver: "https://hs.invalid", accessToken: "x",
                                                                userID: eigen, enabled: false))
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.lastPathComponent == "org.example.pling.reactions")
    }
}
