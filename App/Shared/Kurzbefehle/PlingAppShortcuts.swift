import AppIntents
import MNIntents

/// A-41: one App Shortcuts provider for the Mac and the iPhone, German phrases. Every phrase names the app, as the
/// system requires. Ceiling: Apple allows 1000 phrases including every chat value; three phrases take a chat and
/// `KurzbefehlAblauf.vorschlagsgrenze` (40) chats are offered, so this stays near 130.
struct PlingAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendeNachrichtIntent(), phrases: [
            "Nachricht mit \(.applicationName) senden",
            "Neue Nachricht mit \(.applicationName)",
            "Schreibe \(\.$chat) mit \(.applicationName)",
        ], shortTitle: "Nachricht senden", systemImageName: "paperplane")
        AppShortcut(intent: StandortSendenIntent(), phrases: [
            "Standort mit \(.applicationName) senden",
            "Schicke \(\.$chat) meinen Standort mit \(.applicationName)",
        ], shortTitle: "Standort senden", systemImageName: "location")
        AppShortcut(intent: UngeleseneIntent(), phrases: [
            "Ungelesene Chats in \(.applicationName)",
            "Was ist neu in \(.applicationName)",
        ], shortTitle: "Ungelesen", systemImageName: "tray")
        AppShortcut(intent: ChatOeffnenIntent(), phrases: [
            "Öffne \(\.$target) in \(.applicationName)",
        ], shortTitle: "Chat öffnen", systemImageName: "bubble.left")
        AppShortcut(intent: MessingNoFocusFilter(), phrases: ["Pling Profil in \(.applicationName)"],
                    shortTitle: "Profil", systemImageName: "line.3.horizontal.decrease.circle")
    }
}
