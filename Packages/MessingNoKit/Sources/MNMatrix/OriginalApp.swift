import Foundation

/// What the user wants the service's own app to do. The label never promises more than the link reaches.
public enum OriginalAppAktion: String, CaseIterable, Sendable {
    case oeffnen
    case anruf
    case videoanruf

    public var titel: String {
        switch self {
        case .oeffnen: "Öffnen"
        case .anruf: "Anruf"
        case .videoanruf: "Videoanruf"
        }
    }
}

/// Where the link is opened. iOS takes universal links, the Mac app takes its registered scheme; the two differ for
/// WhatsApp and Signal (docs/APP-WECHSEL.md).
public enum OriginalAppPlattform: Sendable {
    case ios
    case mac
}

/// One ready-to-open link plus the sentence that keeps it honest.
public struct OriginalAppZiel: Equatable, Sendable {
    public let url: URL
    /// Display name of the service, e.g. "WhatsApp".
    public let dienst: String
    public let aktion: OriginalAppAktion
    /// True only when the URL opens the chat itself, not just the app.
    public let erreichtChat: Bool
    /// True only for a link that starts the call without another tap. No service documents such a link today.
    public let loestAnrufAus: Bool
    /// Shown in the chat after the app comes back: what the user still has to do, or what the service does not do.
    public let hinweis: String?
    /// Overrides the action's default label, e.g. a Slack huddle instead of a call.
    public var titel: String? = nil

    public var beschriftung: String {
        if let titel { return titel }
        switch aktion {
        case .oeffnen: return "In \(dienst) öffnen"
        case .anruf: return "Anruf in \(dienst)"
        case .videoanruf: return "Videoanruf in \(dienst)"
        }
    }

    public var symbol: String {
        switch aktion {
        case .oeffnen: "arrow.up.forward.app"
        case .anruf: "phone"
        case .videoanruf: "video"
        }
    }
}

/// The one place that turns a service plus a bridge identifier into a URL. Inputs are the room's known facts only:
/// no message text, no display name, no guessed contact.
///
/// Direct chat links exist where the service documents a link type that the bridge data can fill: WhatsApp's
/// `wa.me` phone link, Signal's `signal.me` phone link and Slack's channel/user templates from
/// `network.id`/`channel.id`. Groups, unknown identifiers and every other service open the app only; an
/// unambiguous Slack channel is a room, not a person, and may open even when the room counts as a group.
/// No service documents a link that starts a one-to-one call, so call entries open the chat or the app and say so.
public enum OriginalAppKatalog {
    /// Services the briefing covers, in the order the menu shows them.
    public static let dienste: [Network] = [.whatsapp, .signal, .telegram, .slack, .messenger, .instagram]

    public static func unterstuetzt(_ netzwerk: Network) -> Bool {
        dienste.contains(netzwerk)
    }

    /// All actions for one chat. An empty result means the service has no original app in this catalog.
    public static func aktionen(netzwerk: Network, kennung: String?, plattform: OriginalAppPlattform,
                                istGruppe: Bool) -> [OriginalAppZiel] {
        OriginalAppAktion.allCases.compactMap {
            ziel(netzwerk: netzwerk, kennung: kennung, plattform: plattform, aktion: $0, istGruppe: istGruppe)
        }
    }

    public static func ziel(netzwerk: Network, kennung: String?, plattform: OriginalAppPlattform,
                            aktion: OriginalAppAktion, istGruppe: Bool) -> OriginalAppZiel? {
        guard let app = app(netzwerk) else { return nil }
        let chat = chatZiel(netzwerk: netzwerk, app: app, kennung: kennung, plattform: plattform)
        // A Slack channel link is a room, not a person: it may open even when the room counts as a group. Every
        // other group stays app-only, so a group can never become a one-to-one chat.
        let istSlackKanal = netzwerk == .slack && kennung?.split(separator: "|").last?.hasPrefix("C") == true
        let zielChat = (!istGruppe || istSlackKanal) ? chat : nil
        switch aktion {
        case .oeffnen:
            let url = zielChat?.url ?? app.oeffnen
            let hinweis: String?
            if let zielChat {
                hinweis = zielChat.hinweis
            } else {
                let ort = app.name == "Slack" && istGruppe ? "Kanal" : "Chat"
                let was = app.name == "Slack" ? "Huddle" : "Anruf oder Videoanruf"
                hinweis = "In \(app.name) den \(ort) wählen und den \(was) dort starten."
            }
            return OriginalAppZiel(url: url, dienst: app.name, aktion: .oeffnen, erreichtChat: zielChat != nil,
                                   loestAnrufAus: false, hinweis: hinweis)
        case .anruf, .videoanruf:
            // A call entry only exists when the chat itself is reached. Otherwise the single open entry says
            // plain "open" and the user starts the call in the service, never through a guessed target.
            guard let zielChat else { return nil }
            let titel = app.name == "Slack"
                ? (aktion == .videoanruf ? "Video-Huddle in Slack" : "Huddle in Slack")
                : nil
            return OriginalAppZiel(url: zielChat.url, dienst: app.name, aktion: aktion, erreichtChat: true,
                                   loestAnrufAus: false,
                                   hinweis: anrufHinweis(app: app, aktion: aktion, istGruppe: istGruppe),
                                   titel: titel)
        }
    }

    /// Slack calls are huddles; the other services call from the chat's own controls.
    private static func anrufHinweis(app: App, aktion: OriginalAppAktion, istGruppe: Bool) -> String {
        if app.name == "Slack" {
            let ort = istGruppe ? "Kanal" : "Chat"
            return "In Slack den \(ort) öffnen und oben den Huddle starten."
        }
        let was = aktion == .videoanruf ? "Video" : "Anrufen"
        return "In \(app.name) den Chat öffnen und oben auf \(was) tippen."
    }

    /// The identifier a direct chat link needs, from the room's own bridge data. Only an unambiguous peer counts:
    /// a group or a room with several candidate ghosts returns nil, so no link can reach the wrong person.
    /// Slack additionally takes `network.id` (team) and `channel.id` from `m.bridge`; a `C…` channel needs no peer.
    public static func kennung(heroes: [String], serviceMembers: [String], inviter: String?,
                               netzwerk: Network, topic: String?, teamID: String? = nil,
                               channelID: String? = nil) -> String? {
        guard let prefix = netzwerk.ghostPrefix else { return nil }
        let ausgeschlossen = Set(serviceMembers + [inviter].compactMap { $0 })
        let kandidaten = heroes.filter { $0 != inviter && !ausgeschlossen.contains($0) }
            .filter { localpart($0).lowercased().hasPrefix(prefix) }
        if netzwerk == .slack, let team = teamID, isSlackID(team, prefix: "T") {
            if let channelID, isSlackID(channelID, prefix: "C") {
                return "\(team)|\(channelID)"
            }
            guard kandidaten.count == 1, let ghost = kandidaten.first else { return nil }
            let suffix = String(localpart(ghost).dropFirst(prefix.count))
            guard isSlackID(suffix, prefix: "U") else { return nil }
            return "\(team)|\(suffix)"
        }
        guard kandidaten.count == 1, let ghost = kandidaten.first else { return nil }
        let suffix = String(localpart(ghost).dropFirst(prefix.count))
        switch netzwerk {
        case .whatsapp:
            return telefonnummern(suffix)
        case .signal:
            // The ghost carries the UUID, not the number. The bridge can put the number into the DM topic
            // (`number_in_topic`, on by default): "Signal private chat with +1555…".
            return signalNummer(ausThema: topic)
        default:
            // Telegram's ghost is a numeric id; Meta's ghost is a PSID/IGSID. Neither fills a documented chat link,
            // so the app opens without a chat.
            return nil
        }
    }

    /// `+1 555 0100` and `15550100` both become `15550100`; anything else is rejected.
    public static func telefonnummern(_ text: String) -> String? {
        let erlaubt: (Character) -> Bool = {
            isASCIIDigit($0) || $0 == "+" || $0 == " " || $0 == "-" || $0 == "(" || $0 == ")"
        }
        let digits = text.filter { isASCIIDigit($0) }
        guard text.allSatisfy(erlaubt),
              (6 ... 15).contains(digits.count), digits.first != "0" else { return nil }
        return digits
    }

    /// The bridge writes `Signal private chat with +1555…` when `number_in_topic` is on.
    public static func signalNummer(ausThema thema: String?) -> String? {
        guard let thema, let range = thema.lowercased().range(of: "signal private chat with ") else { return nil }
        return signalNummer(String(thema[range.upperBound...]))
    }

    /// Accepts only a full international number with a leading `+`; the identifier itself never comes from a message.
    public static func signalNummer(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("+") else { return nil }
        let ziffern = trimmed.dropFirst()
        guard !ziffern.isEmpty, ziffern.allSatisfy(isASCIIDigit), (6 ... 15).contains(ziffern.count) else { return nil }
        return "+" + ziffern
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private struct App {
        let name: String
        let oeffnen: URL
    }

    private struct Chat {
        let url: URL
        /// Nil when the service documents this link; a sentence when only the scheme is known and the app's own
        /// behaviour is a user check.
        let hinweis: String?
    }

    private static func app(_ netzwerk: Network) -> App? {
        switch netzwerk {
        case .whatsapp: App(name: "WhatsApp", oeffnen: URL(string: "whatsapp://")!)
        case .signal:
            App(name: "Signal", oeffnen: URL(string: "sgnl://")!)
        case .x:
            App(name: "X", oeffnen: URL(string: "twitter://")!)
        case .reddit:
            App(name: "Reddit", oeffnen: URL(string: "reddit://")!)
        case .telegram: App(name: "Telegram", oeffnen: URL(string: "tg://")!)
        case .slack: App(name: "Slack", oeffnen: URL(string: "slack://open")!)
        case .messenger: App(name: "Messenger", oeffnen: URL(string: "fb-messenger://")!)
        case .instagram: App(name: "Instagram", oeffnen: URL(string: "instagram://")!)
        case .discord, .linkedin, .nextcloudtalk, .matrix: nil
        }
    }

    private static func chatZiel(netzwerk: Network, app: App, kennung: String?, plattform: OriginalAppPlattform) -> Chat? {
        guard let kennung, !kennung.isEmpty else { return nil }
        switch netzwerk {
        case .whatsapp:
            guard let nummer = telefonnummern(kennung) else { return nil }
            let url = plattform == .ios
                ? "https://wa.me/\(nummer)"
                : "whatsapp://send?phone=\(nummer)"
            let hinweis = plattform == .ios ? nil : "Falls WhatsApp den Chat nicht direkt zeigt, ihn dort wählen."
            return URL(string: url).map { Chat(url: $0, hinweis: hinweis) }
        case .signal:
            guard let nummer = signalNummer(kennung) else { return nil }
            let url = plattform == .ios
                ? "https://signal.me/#p/\(nummer)"
                : "sgnl://signal.me/#p/\(nummer)"
            return URL(string: url).map {
                Chat(url: $0, hinweis: "Falls Signal den Chat nicht direkt zeigt, ihn dort wählen.")
            }
        case .telegram:
            let user = kennung.hasPrefix("@") ? String(kennung.dropFirst()) : kennung
            guard isTelegramUsername(user) else { return nil }
            let url = plattform == .ios
                ? "https://t.me/\(user)"
                : "tg://resolve?domain=\(user)"
            return URL(string: url).map { Chat(url: $0, hinweis: nil) }
        case .slack:
            // `team|C123` or `team|U123`: only the documented slack:// templates, never a workspace subdomain.
            let teile = kennung.split(separator: "|", maxSplits: 1).map(String.init)
            guard teile.count == 2, isSlackID(teile[0], prefix: "T"), isSlackID(teile[1], prefix: nil) else { return nil }
            let (team, id) = (teile[0], teile[1])
            let url: String
            if id.hasPrefix("C") { url = "slack://channel?team=\(team)&id=\(id)" }
            else if id.hasPrefix("U") || id.hasPrefix("D") { url = "slack://user?team=\(team)&id=\(id)" }
            else { return nil }
            return URL(string: url).map { Chat(url: $0, hinweis: nil) }
        default:
            // Messenger and Instagram document no chat link that a PSID/IGSID or a username from the bridge could fill.
            return nil
        }
    }

    private static func localpart(_ mxid: String) -> String {
        mxid.drop { $0 == "@" }.split(separator: ":").first.map(String.init) ?? mxid
    }

    private static func isTelegramUsername(_ text: String) -> Bool {
        (3 ... 32).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func isSlackID(_ text: String, prefix: Character?) -> Bool {
        guard let prefix else {
            return text.count >= 2 && text.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        }
        return text.first == prefix && text.count >= 2
            && text.dropFirst().allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }
}
