import Foundation
import UserNotifications

/// What a notification offers besides opening: a message can be answered in place, everything else (a reaction hint,
/// a web notice, the daily digest) stays plain. One rule for the Mac's local notifications, the iPhone app and the
/// notification service extension, which compiles this file directly (project.yml), so the three cannot drift.
public enum MitteilungsAktionen {
    public static let antwortKategorie = "messingno.reply"
    public static let einfachKategorie = "messingno.plain"
    public static let antwortAktion = "messingno.reply.action"

    /// The category of a notification. Only a message of a known room can be answered: a reaction is no message from
    /// that person, and without a room the reply would have no place to go. Whoever hides sender or text in the
    /// preview chose privacy: writing into a chat the notification does not name would be a blind reply, so
    /// `antwortErlaubt` (only the full preview) is false there and the notification stays plain.
    public static func kategorie(raum: String?, reaktion: Bool, antwortErlaubt: Bool = true) -> String {
        guard let raum, !raum.isEmpty, !reaktion, antwortErlaubt else { return einfachKategorie }
        return antwortKategorie
    }

    /// The categories the app registers at every start, before any notification can arrive. On the iPhone a reply
    /// from the lock screen needs the device unlocked first: whoever holds a locked phone must not write into a chat.
    /// Announcements over AirPods need no option here: `allowAnnouncement` and the `.announcement` authorization are
    /// ignored since iOS 15 (SDK: „Announcement option is ignored“), the system announces communication notifications
    /// by the user's own setting (docs/MITTEILUNGEN.md, „Antworten und Ansagen“).
    public static func kategorien() -> Set<UNNotificationCategory> {
        #if os(iOS)
        let optionen: UNNotificationActionOptions = [.authenticationRequired]
        #else
        let optionen: UNNotificationActionOptions = []
        #endif
        let antworten = UNTextInputNotificationAction(identifier: antwortAktion, title: "Antworten", options: optionen,
                                                      textInputButtonTitle: "Senden", textInputPlaceholder: "Nachricht")
        return [
            UNNotificationCategory(identifier: antwortKategorie, actions: [antworten], intentIdentifiers: []),
            UNNotificationCategory(identifier: einfachKategorie, actions: [], intentIdentifiers: []),
        ]
    }

    /// The reply a notification response asks for, nil for anything else (a tap, a dismissal, an empty text, a
    /// reaction hint). The text is trimmed; it is the user's own and never logged.
    public static func antwort(aktion: String, text: String?, raum: String?, reaktion: Bool) -> (raum: String, text: String)? {
        guard aktion == antwortAktion, !reaktion, let raum, !raum.isEmpty else { return nil }
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : (raum, text)
    }

    /// What the device shows when a reply did not go out: no message text, a tap opens the chat to try again. The
    /// system has already closed the reply field, so this is the only place the failure can be seen.
    public static let fehlschlagTitel = "Antwort nicht gesendet"
    public static let fehlschlagText = "Tippe, um den Chat zu öffnen und es erneut zu versuchen."
    /// No answer from the server in time: the reply stays queued and may still go out, so it is not called failed.
    public static let unterwegsTitel = "Antwort wird noch gesendet"
    public static let unterwegsText = "Der Server hat sie noch nicht bestätigt. Tippe, um im Chat nachzusehen."
    /// The same reply was typed again after the first one went out late; nothing was sent twice.
    public static let schonGesendetTitel = "Antwort schon gesendet"
    public static let schonGesendetText = "Dieselbe Antwort ging eben schon raus. Tippe, um den Chat zu öffnen."
}
