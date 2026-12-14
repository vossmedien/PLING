import Foundation

/// What a "für alle löschen" may still achieve on the service behind a chat.
///
/// The limits belong to the network, not to Matrix: a redaction is forwarded by the bridge, and the service then
/// decides. They are kept as data so both apps show the same honest wording and a test can prove it.
///
/// Sources (read 2.11.2026):
/// - WhatsApp FAQ "How to delete messages": delete for everyone within 2 days and 12 hours.
/// - Signal Support "Delete messages": delete for everyone within 24 hours.
/// - Telegram Bot API `deleteMessage`: no time limit; the bridge forwards the redaction.
/// - Matrix specification, `m.room.redaction`: no time limit (the server may refuse by power level).
/// - Messenger, Instagram and Slack publish no comparable limit for the bridge path. The app therefore does not
///   invent one; the bridge's answer decides and its error is shown.
public enum Redaktionsgrenze {
    public enum Grenze: Equatable, Sendable {
        case unbegrenzt
        case innerhalb(TimeInterval)
        case unbekannt
    }

    public enum Zustand: Equatable, Sendable {
        case erlaubt
        case abgelaufen(String)

        public var istErlaubt: Bool { self == .erlaubt }
    }

    public static func grenze(fuer netz: Network) -> Grenze {
        switch netz {
        case .whatsapp: .innerhalb(2 * 24 * 60 * 60 + 12 * 60 * 60)
        case .signal: .innerhalb(24 * 60 * 60)
        case .telegram, .matrix: .unbegrenzt
        case .messenger, .instagram, .slack, .x, .reddit, .discord, .linkedin, .nextcloudtalk: .unbekannt
        }
    }

    /// `alter` is the time since the message was sent. Only the sender's own message is limited by these rules;
    /// an admin redacting someone else's message follows the room's power levels.
    public static func zustand(fuer netz: Network, alter: TimeInterval) -> Zustand {
        switch grenze(fuer: netz) {
        case .unbegrenzt, .unbekannt:
            return .erlaubt
        case .innerhalb(let frist):
            guard alter > frist else { return .erlaubt }
            return .abgelaufen(text(fuer: netz, frist: frist))
        }
    }

    public static func text(fuer netz: Network, frist: TimeInterval) -> String {
        let stunden = Int(frist / 3600)
        let dauer: String
        if stunden % 24 == 0 {
            dauer = stunden == 24 ? "24 Stunden" : "\(stunden / 24) Tagen"
        } else if stunden > 24 {
            dauer = "\(stunden / 24) Tagen und \(stunden % 24) Stunden"
        } else {
            dauer = "\(stunden) Stunden"
        }
        return "\(netz.displayName) löscht eigene Nachrichten für alle nur innerhalb von \(dauer). "
            + "Diese Nachricht ist älter; der Dienst wird sie nicht mehr löschen."
    }
}

/// The permission part of the decision, without SDK types so it stays testable.
///
/// Own messages follow `canRedactOwn`; foreign ones need the admin right (`canRedactOther`). A message that is
/// still uploading cannot be redacted by event id yet and a redacted row has nothing left to remove.
public enum Redaktionsrechte {
    public static func erlaubt(eigen: Bool, kannEigene: Bool, kannFremde: Bool,
                               bereitsGeloescht: Bool, wirdGesendet: Bool) -> Bool {
        if bereitsGeloescht || wirdGesendet { return false }
        return eigen ? kannEigene : kannFremde
    }
}

/// The confirmation wording, shared by Mac, iPhone and the lab so all three say the same thing.
public enum Loeschtexte {
    public static func bestaetigung(netz: Network, eigen: Bool) -> String {
        if !eigen {
            return "Du löschst die Nachricht einer anderen Person. Das geht nur mit Moderationsrechten. "
                + "Ob \(netz.displayName) sie entfernt, meldet die Bridge im Chat."
        }
        if netz == .matrix {
            return "Die Nachricht wird für alle im Raum gelöscht."
        }
        return "Die Nachricht wird auch beim Gegenüber gelöscht. \(netz.displayName) entscheidet; "
            + "eine Ablehnung erscheint als Hinweis im Chat."
    }

    public static func titel(eigen: Bool) -> String {
        eigen ? "Für alle löschen?" : "Nachricht löschen?"
    }
}

