import Foundation

/// The action buttons a bot attached to a message, as the bridges put them into the event
/// (`fi.mau.telegram.bot_buttons`, `fi.mau.whatsapp.bot_buttons`; docs/bot-buttons-20261119/).
///
/// Telegram presses a callback by a reply that holds only the button number (mautrix/telegram#1116); a reply
/// keyboard button and a WhatsApp quick reply send their own text. Links and copy buttons stay on the device.
public struct BotTastatur: Hashable, Sendable {
    public enum Netz: String, Sendable { case telegram, whatsapp }

    public enum Art: String, Sendable {
        /// Buttons under the message (Telegram inline keyboard, WhatsApp buttons).
        case inline
        /// Telegram reply keyboard: it replaces the keyboard until the bot hides or replaces it.
        case antwort = "reply"
        /// WhatsApp list: one button opens the rows.
        case liste = "list"
    }

    public let netz: Netz
    public let art: Art
    /// The list button's label (WhatsApp list); nil otherwise.
    public let titel: String?
    public let reihen: [[BotKnopf]]
    /// A Telegram reply keyboard that disappears after one use.
    public let einmalig: Bool
    /// The message removes the bot's reply keyboard.
    public let verbergen: Bool
    /// The plain text the bridge appended to the body for clients without buttons.
    public let ersatztext: String?

    public var knoepfe: [BotKnopf] { reihen.flatMap { $0 } }

    public init(netz: Netz, art: Art, titel: String? = nil, reihen: [[BotKnopf]], einmalig: Bool = false,
                verbergen: Bool = false, ersatztext: String? = nil) {
        self.netz = netz
        self.art = art
        self.titel = titel
        self.reihen = reihen
        self.einmalig = einmalig
        self.verbergen = verbergen
        self.ersatztext = ersatztext
    }
}

public struct BotKnopf: Hashable, Sendable, Identifiable {
    public enum Art: String, Sendable {
        case rueckruf = "callback"
        case spiel = "game"
        case link = "url"
        case text
        case kopieren = "copy"
        case nichtUnterstuetzt = "unsupported"
    }

    /// The bridge's number for the button, counted across rows from 1.
    public let nummer: Int
    public let art: Art
    public let text: String
    public let url: URL?
    public let kopierText: String?
    /// A list row's second line (WhatsApp).
    public let beschreibung: String?
    /// A list row's section title (WhatsApp).
    public let abschnitt: String?

    public var id: Int { nummer }

    public init(nummer: Int, art: Art, text: String, url: URL? = nil, kopierText: String? = nil,
                beschreibung: String? = nil, abschnitt: String? = nil) {
        self.nummer = nummer
        self.art = art
        self.text = text
        self.url = url
        self.kopierText = kopierText
        self.beschreibung = beschreibung
        self.abschnitt = abschnitt
    }
}

/// What a tap on a button does.
public enum BotKnopfAktion: Hashable, Sendable {
    /// Reply to the bot's message with the button number; the bridge turns it into the callback query.
    case nummerAntworten(nummer: Int, aufEvent: String)
    /// Send the button's text as an ordinary message.
    case textSenden(String)
    case oeffnen(URL)
    case kopieren(String)
    /// The button cannot be pressed from here.
    case keine
}

public enum BotKnoepfe {
    static let schluessel: [(String, BotTastatur.Netz)] = [
        ("fi.mau.telegram.bot_buttons", .telegram),
        ("fi.mau.whatsapp.bot_buttons", .whatsapp),
    ]

    /// Schemes a link button may open. Anything else (javascript:, file:, app schemes) stays shut.
    static let erlaubteSchemata: Set<String> = ["http", "https", "tel", "mailto", "tg"]

    /// The keyboard in a raw event (`latestJson`/`originalJson`). An edit carries its state in `m.new_content`;
    /// an edit without buttons there removed them. Nil when the event has none.
    public static func tastatur(inEvent json: String?) -> BotTastatur? {
        guard let json, json.contains("bot_buttons"),
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let content = root["content"] as? [String: Any] ?? root
        let wirksam = content["m.new_content"] as? [String: Any] ?? content
        for (schluessel, netz) in schluessel {
            if let roh = wirksam[schluessel] as? [String: Any] {
                return tastatur(roh, netz: netz)
            }
        }
        return nil
    }

    static func tastatur(_ roh: [String: Any], netz: BotTastatur.Netz) -> BotTastatur? {
        let art = (roh["keyboard"] as? String).flatMap(BotTastatur.Art.init(rawValue:)) ?? .inline
        let reihen: [[BotKnopf]] = (roh["rows"] as? [[Any]] ?? []).map { reihe in
            reihe.compactMap { ($0 as? [String: Any]).flatMap(knopf) }
        }.filter { !$0.isEmpty }
        let verbergen = roh["hide"] as? Bool ?? false
        guard !reihen.isEmpty || verbergen else { return nil }
        let titel = (roh["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let ersatz = (roh["fallback"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return BotTastatur(netz: netz, art: art, titel: titel, reihen: reihen,
                           einmalig: roh["single_use"] as? Bool ?? false, verbergen: verbergen, ersatztext: ersatz)
    }

    static func knopf(_ roh: [String: Any]) -> BotKnopf? {
        guard let nummer = roh["number"] as? Int, nummer > 0,
              let text = roh["text"] as? String, !text.isEmpty else { return nil }
        var art = (roh["type"] as? String).flatMap(BotKnopf.Art.init(rawValue:)) ?? .nichtUnterstuetzt
        var url: URL?
        if art == .link {
            url = (roh["url"] as? String).flatMap(URL.init(string:))
            if let schema = url?.scheme?.lowercased(), erlaubteSchemata.contains(schema) {} else {
                url = nil
                art = .nichtUnterstuetzt
            }
        }
        let kopierText = roh["copy_text"] as? String
        if art == .kopieren, (kopierText ?? "").isEmpty { art = .nichtUnterstuetzt }
        return BotKnopf(nummer: nummer, art: art, text: text, url: url, kopierText: kopierText,
                        beschreibung: (roh["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        abschnitt: (roh["section"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The body without the text the bridge appended for the buttons; the buttons show instead.
    public static func textOhneErsatz(_ body: String, tastatur: BotTastatur?) -> String {
        guard let ersatz = tastatur?.ersatztext else { return body }
        // The mapped body already went through `SDKMapping.cleanBody`, which also drops the bridge's hint lines
        // ("Use the WhatsApp app…") from the fallback part, so the cleaned fallback is looked for as well.
        for kandidat in [ersatz, SDKMapping.cleanBody(ersatz)] where !kandidat.isEmpty {
            guard let bereich = body.range(of: kandidat, options: .backwards) else { continue }
            var rest = body
            rest.removeSubrange(bereich)
            return rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body
    }

    /// A caption's HTML without the button paragraph the Telegram bridge appends (`<p data-telegram-bot-buttons>`).
    public static func htmlOhneErsatz(_ html: String?, tastatur: BotTastatur?) -> String? {
        guard let html, tastatur != nil, html.contains("data-telegram-bot-buttons") else { return html }
        return html.replacingOccurrences(of: #"<p data-telegram-bot-buttons[^>]*>.*?</p>"#, with: "",
                                         options: .regularExpression)
    }

    /// The keyboard only when the sender is the bridge ghost of its own network on this homeserver. Anyone else in
    /// the room could otherwise put forged native buttons (links, `tg://` …) under a message.
    public static func nurVonBridge(_ tastatur: BotTastatur?, absender: String, eigeneID: String) -> BotTastatur? {
        guard let tastatur else { return nil }
        let server = eigeneID.split(separator: ":", maxSplits: 1).last.map(String.init)
        let netz = Network.detect(userIDs: [absender], homeserver: server)
        return netz == (tastatur.netz == .telegram ? .telegram : .whatsapp) ? tastatur : nil
    }

    /// What tapping `knopf` on the message `eventID` does.
    public static func aktion(_ knopf: BotKnopf, tastatur: BotTastatur, eventID: String?) -> BotKnopfAktion {
        switch knopf.art {
        case .rueckruf, .spiel:
            // Only Telegram has callbacks; the bridge needs the message to answer to.
            guard tastatur.netz == .telegram, let eventID else { return .keine }
            return .nummerAntworten(nummer: knopf.nummer, aufEvent: eventID)
        case .text:
            return .textSenden(knopf.text)
        case .link:
            return knopf.url.map(BotKnopfAktion.oeffnen) ?? .keine
        case .kopieren:
            return knopf.kopierText.map(BotKnopfAktion.kopieren) ?? .keine
        case .nichtUnterstuetzt:
            return .keine
        }
    }

    /// The reply keyboard in force at the end of `nachrichten` (oldest first): the newest bot message that sets or
    /// hides one decides, as on Telegram. A single-use keyboard ends with the first own message after it.
    public static func aktiveAntworttastatur(_ nachrichten: [ChatMessage]) -> (nachricht: ChatMessage, tastatur: BotTastatur)? {
        var eigeneDanach = false
        for nachricht in nachrichten.reversed() {
            if nachricht.isOwn {
                eigeneDanach = true
                continue
            }
            guard let tastatur = nachricht.botTastatur, tastatur.art == .antwort else { continue }
            if tastatur.verbergen || tastatur.reihen.isEmpty { return nil }
            if tastatur.einmalig, eigeneDanach { return nil }
            return (nachricht, tastatur)
        }
        return nil
    }
}

/// The marker on an own button press, so the chat shows the button's label instead of the bare number.
public enum BotKnopfDruck {
    public static let schluessel = "org.example.pling.bot_button"

    /// The `m.room.message` content of a press: the number as body (what the bridge reads), the label for Pling.
    public static func inhalt(nummer: Int, text: String, aufEvent: String) -> [String: Any] {
        [
            "msgtype": "m.text",
            "body": String(nummer),
            schluessel: ["number": nummer, "text": text],
            "m.relates_to": ["m.in_reply_to": ["event_id": aufEvent]],
        ]
    }

    /// The label of an own press in a raw event; nil for every other message.
    public static func text(inEvent json: String?) -> String? {
        guard let json, json.contains(schluessel),
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let content = root["content"] as? [String: Any] ?? root
        return (content[schluessel] as? [String: Any])?["text"] as? String
    }
}

extension BotKnoepfe {
    /// The button already used on a WhatsApp message: WhatsApp greys its buttons out after one answer. The answer is
    /// the first own message after it that carries a button's text. Telegram keeps inline buttons until the bot
    /// edits them, so this is nil there.
    public static func benutzterKnopf(_ nachricht: ChatMessage, in nachrichten: [ChatMessage]) -> BotKnopf? {
        guard let tastatur = nachricht.botTastatur, tastatur.netz == .whatsapp,
              let start = nachrichten.firstIndex(where: { $0.id == nachricht.id }) else { return nil }
        for spaeter in nachrichten[nachrichten.index(after: start)...] where spaeter.isOwn {
            let text = spaeter.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if let knopf = tastatur.knoepfe.first(where: { $0.art == .text && $0.text == text }) { return knopf }
        }
        return nil
    }
}

extension ConversationModel {
    /// The chat's messages, oldest first, for the bot button rules.
    public var botNachrichten: [ChatMessage] {
        rows.compactMap { if case .message(let m) = $0 { m } else { nil } }
    }
}
