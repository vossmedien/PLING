import Foundation

/// The order the rail shows by default: the services of the user's Singlebox list, top to bottom. Only the order is
/// taken over. A service the list names but this installation does not have is never created, suggested or counted
/// — it simply has no slot to place. The assignment runs over the stable service ID of the data basis
/// (`Network.serviceID`, `Account.serviceID`), never over a display name, so a renamed account keeps its place.
public enum RailStandardordnung {
    /// Service IDs in the order the default rail shows them. A web service carries its catalog ID ("chatgpt"); a
    /// bridge carries its network's catalog ID ("nextcloud" for `nextcloudtalk`). Several accounts of one service
    /// keep their order among themselves: the list names the service, not the account.
    ///
    /// The list is the user's Singlebox rail of 4.11.2026 without its folders: Pling keeps its own folders, and only
    /// the order is taken over (user decision 4.11.2026). "Eigene Webseite" (`custom`) is deliberately absent: its
    /// service ID covers every self-chosen address, so a place for it would drag unrelated pages along.
    public static let dienste: [String] = [
        "chatgpt", "poe",                                  // Singlebox: Ordner AI
        "whatsapp", "telegram", "nextcloud", "teams", "mattermost", "webex", "fiverr",
        "instagram", "messenger",                          // Singlebox: Ordner Social Media
        "linkedin", "xing",                                // Singlebox: Ordner Job-Netzwerke
        "slack",                                           // Singlebox: Ordner Slack (Arbeitsbereiche)
        "discord", "kleinanzeigen",
    ]

    /// The place of one service in the default order. Nil for a service the list does not name and for "Eigene
    /// Webseite": those follow the named ones in the order they have today.
    public static func rang(fuer dienstID: String?) -> Int? {
        dienstID.flatMap { dienste.firstIndex(of: $0) }
    }
}
