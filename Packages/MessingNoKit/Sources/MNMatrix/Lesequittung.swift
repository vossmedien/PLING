import Foundation

/// One person's read receipt on a message: who read it and when.
///
/// Matrix puts a receipt on the newest event a person has seen, so every message above it counts as read too
/// (`ReadSpread`). The timestamp is the receipt's own time; a bridge that forwards no time leaves it out.
public struct Lesequittung: Hashable, Sendable, Identifiable {
    public let userID: String
    public let timestamp: Date?

    public var id: String { userID }

    public init(userID: String, timestamp: Date?) {
        self.userID = userID
        self.timestamp = timestamp
    }
}

/// A member of the open chat as the info view needs it: nothing but what is shown.
public struct ChatMitglied: Hashable, Sendable, Identifiable {
    public let userID: String
    public let name: String
    public let avatarURL: String?
    /// Bridge bot, relay or the user's own puppet: shown nowhere as a reader of the user's messages.
    public let istDienstnutzer: Bool

    public var id: String { userID }

    public init(userID: String, name: String, avatarURL: String? = nil, istDienstnutzer: Bool = false) {
        self.userID = userID
        self.name = name
        self.avatarURL = avatarURL
        self.istDienstnutzer = istDienstnutzer
    }
}

/// One line of the info view: a person, the name to show and the receipt's time.
public struct Lesezeile: Hashable, Sendable, Identifiable {
    public let userID: String
    public let name: String
    public let avatarURL: String?
    public let zeit: Date?

    public var id: String { userID }

    public init(userID: String, name: String, avatarURL: String? = nil, zeit: Date? = nil) {
        self.userID = userID
        self.name = name
        self.avatarURL = avatarURL
        self.zeit = zeit
    }
}

/// What the info sheet of one own message shows. Built when the sheet opens, never per row.
public struct LeseInfo: Equatable, Sendable {
    /// "Gelesen von", newest receipt first.
    public let gelesen: [Lesezeile]
    /// Group chats only: the members whose receipt is still missing.
    public let offen: [Lesezeile]
    public let istGruppe: Bool

    public var hatGelesen: Bool { !gelesen.isEmpty }
    public var hatOffen: Bool { !offen.isEmpty }

    public init(gelesen: [Lesezeile], offen: [Lesezeile], istGruppe: Bool) {
        self.gelesen = gelesen
        self.offen = offen
        self.istGruppe = istGruppe
    }
}

/// The rule whether a receipt belongs in the app's view of "who read this".
///
/// A reader list only ever names people: the own account is the sender, bridge bots and the user's own puppets
/// act for the service instead of reading. Ghosts of other people are real contacts and stay, with their
/// bridge display name.
public enum Lesequittungsregel {
    public static func sichtbar(_ quittungen: [Lesequittung], eigeneKennung: String,
                                dienstNutzer: Set<String> = []) -> [Lesequittung] {
        quittungen.filter { $0.userID != eigeneKennung && !dienstNutzer.contains($0.userID) }
    }

    /// Readers of one message, newest receipt first; people without a receipt time come last by name.
    public static func gelesen(_ quittungen: [Lesequittung], mitglieder: [String: ChatMitglied],
                              eigeneKennung: String, fallbackName: (String) -> String) -> [Lesezeile] {
        let dienst = Set(mitglieder.values.filter(\.istDienstnutzer).map(\.userID))
        return sichtbar(quittungen, eigeneKennung: eigeneKennung, dienstNutzer: dienst)
            .map { quittung in
                let mitglied = mitglieder[quittung.userID]
                return Lesezeile(userID: quittung.userID,
                                 name: mitglied?.name ?? fallbackName(quittung.userID),
                                 avatarURL: mitglied?.avatarURL,
                                 zeit: quittung.timestamp)
            }
            .sorted { links, rechts in
                switch (links.zeit, rechts.zeit) {
                case let (l?, r?): return l == r ? links.name < rechts.name : l > r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return links.name < rechts.name
                }
            }
    }

    /// The whole info view of one own message. `istGruppe` limits "Noch nicht gelesen": in a direct chat the
    /// member list is the contact, and an absent receipt is no list of names.
    public static func info(quittungen: [Lesequittung], mitglieder: [String: ChatMitglied], eigeneKennung: String,
                            istGruppe: Bool, fallbackName: (String) -> String) -> LeseInfo {
        let gelesen = gelesen(quittungen, mitglieder: mitglieder, eigeneKennung: eigeneKennung,
                              fallbackName: fallbackName)
        guard istGruppe else { return LeseInfo(gelesen: gelesen, offen: [], istGruppe: false) }
        let gelesenIDs = Set(gelesen.map(\.userID))
        let offen = mitglieder.values
            .filter { $0.userID != eigeneKennung && !$0.istDienstnutzer && !gelesenIDs.contains($0.userID) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { Lesezeile(userID: $0.userID, name: $0.name, avatarURL: $0.avatarURL) }
        return LeseInfo(gelesen: gelesen, offen: offen, istGruppe: true)
    }

    /// One check is "sent". Two colored checks only when someone else really read it: Matrix has no delivery
    /// receipt of its own, and a bridge that forwards none must not produce a made-up state.
    public static func haken(_ message: ChatMessage, eigeneKennung: String,
                             dienstNutzer: Set<String> = []) -> Lesehaken {
        guard message.angezeigtEigen else { return .fremd }
        guard message.sendState == .sent else { return .unterwegs }
        return sichtbar(message.readBy, eigeneKennung: eigeneKennung, dienstNutzer: dienstNutzer).isEmpty
            ? .gesendet : .gelesen
    }
}

/// What the two checks at an own message say. Bridges forward read receipts for some networks only, so there is no
/// separate "delivered": whoever could confirm delivery confirms reading.
public enum Lesehaken: Equatable, Sendable {
    /// Someone else read the message up to here.
    case gelesen
    /// Sent, no receipt yet (or the bridge forwards none).
    case gesendet
    /// Still on its way or failed: the view shows its own clock or warning instead.
    case unterwegs
    /// Not an own message.
    case fremd
}
