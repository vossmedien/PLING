import Foundation
import Testing
@testable import MNMatrix

/// #67: a story reaction showed up as a bare „😍“ in a chat of its own, with a second, empty notification for the
/// bridge's invite. The fixtures below have the shape of the two real WhatsApp status reactions of 13 Nov 2026
/// (mautrix-whatsapp `9454743`), with invented ids and names; the bodies are the ones the patched bridge writes.
@Suite struct StoryBezugTests {
    static let eigen = "@nutzer:mn.test"

    /// The event the unpatched bridge sent: an emoji and nothing else. This is the shape that said nothing.
    static var ohnePatch: [String: Any] { [
        "type": "m.room.message", "sender": "@whatsapp_lid-1000:mn.test",
        "content": ["msgtype": "m.text", "body": "😍", "m.mentions": [String: Any](),
                    "com.beeper.linkpreviews": [Any]()],
    ] }

    /// The same reaction from the patched bridge.
    static var mitPatch: [String: Any] { [
        "type": "m.room.message", "sender": "@whatsapp_lid-1000:mn.test",
        "content": ["msgtype": "m.text", "body": "Reacted 😍 to your story\n\n😍", "m.mentions": [String: Any](),
                    "com.beeper.relation_preview_type": "story_reaction", "com.beeper.raw_reaction": "😍",
                    "com.beeper.relation_snippet": "Reacted 😍 to your story",
                    "org.example.pling.story": ["owner": "self", "id": "3AE81F50", "kind": "image",
                                                      "thumbnail": "mxc://mn.test/abcDEF123"]],
    ] }

    /// The bridge bot's invite that opened a new chat for the reacting person (`.m.rule.invite_for_me` pushed it).
    static var einladung: [String: Any] { [
        "type": "m.room.member", "sender": "@whatsappbot:mn.test", "state_key": eigen,
        "content": ["membership": "invite", "fi.mau.will_auto_accept": true, "com.beeper.exclude_from_timeline": true],
    ] }

    // MARK: Words

    @Test("Eine Reaktion auf die eigene Story spricht: Person (Titel), Emoji und Story-Bezug")
    func pushSagtWasPassiertIst() {
        let gelesen = Mitteilungsereignis.lies(Self.mitPatch)
        #expect(gelesen.isMessage)
        #expect(gelesen.body == "Hat mit 😍 auf deine Story reagiert")
        #expect(gelesen.storyBild == "mxc://mn.test/abcDEF123")
    }

    @Test("Ein Vorschaubild nur bei erkanntem Story-Bezug und vom eigenen Server des Absenders")
    func bildNurMitBezug() {
        var ohneKopf = Self.mitPatch
        var inhalt = ohneKopf["content"] as! [String: Any]
        inhalt["body"] = "Schau mal"
        ohneKopf["content"] = inhalt
        #expect(Mitteilungsereignis.lies(ohneKopf).storyBild == nil)
        var fremd = Self.mitPatch
        fremd["sender"] = "@jemand:anderer.test"
        #expect(Mitteilungsereignis.lies(fremd).storyBild == nil)
    }

    @Test("Rückfall: ohne Bezug bleibt es beim nackten Emoji, ein normales Emoji wird nie zur Story")
    func gewoehnlichesEmojiBleibt() {
        #expect(Mitteilungsereignis.lies(Self.ohnePatch).body == "😍")
        #expect(StoryBezug.erkenne("😍") == nil)
        #expect(StoryBezug.erkenne("Ich habe auf deine Story reagiert") == nil)
        #expect(StoryBezug.erkenne("Reacted 😍 to your message") == nil)
    }

    @Test("Liste und Mac-Mitteilung nennen den Story-Bezug")
    func listeNenntBezug() {
        #expect(SDKMapping.preview(.text, body: "Reacted 😍 to your story\n\n😍") == "Hat mit 😍 auf deine Story reagiert")
        #expect(SDKMapping.preview(.text, body: "Replied to your story\n\nWo ist das?")
                == "Antwort auf deine Story: Wo ist das?")
        #expect(SDKMapping.preview(.text, body: "😍") == "😍")
    }

    @Test("Chatzeile: Zitat nennt die Story, die Blase zeigt Emoji bzw. Antwort")
    func chatzeile() throws {
        let reaktion = try #require(StoryBezug.erkenne("Reacted 😍 to your story\n\n😍"))
        #expect(StoryBezug.zitat(reaktion) == "Reaktion auf deine Story")
        #expect(StoryBezug.text(reaktion) == "😍")
        let antwort = try #require(StoryBezug.erkenne("Replied to their story\n\nSchön!"))
        #expect(!antwort.eigeneStory)
        #expect(StoryBezug.zitat(antwort) == "Antwort auf eine Story")
        #expect(StoryBezug.text(antwort) == "Schön!")
    }

    @Test("Instagram-Schreibweisen (mautrix-meta) werden ebenso erkannt")
    func instagram() throws {
        #expect(StoryBezug.vorschau("Reacted ❤️ to your story\n\n❤️") == "Hat mit ❤️ auf deine Story reagiert")
        #expect(StoryBezug.vorschau("You reacted 🔥 to their story\n\n🔥") == "Reaktion mit 🔥 auf eine Story")
        // Without an emoji in the line the one after the blank line counts.
        #expect(StoryBezug.vorschau("Reacted to your story\n\n👍🏽") == "Hat mit 👍🏽 auf deine Story reagiert")
        #expect(StoryBezug.vorschau("Replied to your story") == "Antwort auf deine Story")
    }

    @Test("Fremdtext im Emoji wird gesäubert und begrenzt")
    func fremdtext() {
        #expect(StoryBezug.vorschau("Reacted \u{202E}😍 to your story")?.contains("\u{202E}") == false)
        #expect(StoryBezug.erkenne("Reacted  to your story") == nil)
        #expect(StoryBezug.erkenne("Reactedxyz to your story") == nil)
        #expect(StoryBezug.erkenne("Reacted to your story\n\nein ganzer Satz statt eines Emojis") == nil)
        // The bubble keeps everything after the marker line.
        let erkannt = StoryBezug.erkenne("Reacted 😍 to your story\n\n😍")
        #expect(erkannt.map(StoryBezug.text) == "😍")
    }

    // MARK: One notification

    @Test("Rückfall doppelte Mitteilung: die Regel hält die Bridge-Einladung zurück, nicht die Nachricht")
    func einladungsregel() throws {
        let rule = PushRuleSync.einladungRule(userID: Self.eigen)
        let conditions = try #require(rule["conditions"] as? [[String: Any]])
        #expect((rule["actions"] as? [Any])?.isEmpty == true)
        #expect(Self.trifft(conditions, Self.einladung))
        #expect(!Self.trifft(conditions, Self.mitPatch))
        // An invite from a person, and a bridge invite for somebody else, still push.
        var person = Self.einladung
        person["sender"] = "@anna:mn.test"
        #expect(!Self.trifft(conditions, person))
        // Without double puppeting the invite is a new chat's only notification: other bots keep it (review #67).
        var instagram = Self.einladung
        instagram["sender"] = "@instagrambot:mn.test"
        #expect(!Self.trifft(conditions, instagram))
        var fremd = Self.einladung
        fremd["state_key"] = "@whatsapp_lid-1000:mn.test"
        #expect(!Self.trifft(conditions, fremd))
    }

    @Test("Bestand erkennt die Einladungsregel nur vollständig und eingeschaltet")
    func einladungBestand() throws {
        func daten(_ rule: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["global": ["override": [rule]]])
        }
        var passend = PushRuleSync.einladungRule(userID: Self.eigen)
        passend["rule_id"] = PushRuleSync.einladungRuleID
        passend["enabled"] = true
        #expect(try PushRuleSync.bestand(daten(passend), userID: Self.eigen).einladung)
        var aus = passend
        aus["enabled"] = false
        #expect(!(try PushRuleSync.bestand(daten(aus), userID: Self.eigen).einladung))
        var alt = passend
        alt["conditions"] = [["kind": "event_match", "key": "type", "pattern": "m.room.member"]]
        #expect(!(try PushRuleSync.bestand(daten(alt), userID: Self.eigen).einladung))
        // The rule is no room rule.
        #expect(try PushRuleSync.bestand(daten(passend), userID: Self.eigen).rooms.isEmpty)
    }

    @Test("Die Einladungsregel wird geschrieben und eingeschaltet, eine passende bleibt")
    func einladungSchreiben() async throws {
        let protokoll = Protokoll()
        let transport: PushRuleSync.Transport = { request in
            protokoll.add("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(await PushRuleSync.runEinladung(homeserver: "https://hs.invalid", accessToken: "x", userID: Self.eigen,
                                                bestand: .init(), with: transport))
        #expect(protokoll.zeilen == ["PUT /_matrix/client/v3/pushrules/global/override/\(PushRuleSync.einladungRuleID)",
                                     "PUT /_matrix/client/v3/pushrules/global/override/\(PushRuleSync.einladungRuleID)/enabled"])
        var steht = PushRuleSync.Bestand()
        steht.einladung = true
        #expect(await PushRuleSync.runEinladung(homeserver: "https://hs.invalid", accessToken: "x", userID: Self.eigen,
                                                bestand: steht, with: transport))
        #expect(protokoll.zeilen.count == 2)
    }

    // MARK: Helpers

    /// `event_match` as the homeserver evaluates it: dotted key into the event, glob with `*` and `?`, whole value.
    static func trifft(_ conditions: [[String: Any]], _ event: [String: Any]) -> Bool {
        conditions.allSatisfy { bedingung in
            guard bedingung["kind"] as? String == "event_match", let key = bedingung["key"] as? String,
                  let muster = bedingung["pattern"] as? String else { return false }
            var wert: Any? = event
            for teil in key.split(separator: ".") { wert = (wert as? [String: Any])?[String(teil)] }
            guard let text = wert as? String else { return false }
            let regex = "^" + NSRegularExpression.escapedPattern(for: muster)
                .replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".") + "$"
            return text.range(of: regex, options: .regularExpression) != nil
        }
    }

    final class Protokoll: @unchecked Sendable {
        private let lock = NSLock()
        private var liste: [String] = []
        func add(_ zeile: String) { lock.withLock { liste.append(zeile) } }
        var zeilen: [String] { lock.withLock { liste } }
    }
}
