import AppKit
import MNCore
import MNMatrix

/// The measurement run's way to switch chats in the installed app (`Scripts/perf/chatwechsel-app.sh`).
///
/// Only while `Chatwechselmessung.schalter` is on: a distributed notification
/// `org.example.pling.messung.chatwechsel` whose object is a chat's short hash (`Chatwechselmessung.kurz`)
/// runs exactly what a press on that chat's row runs (`ChatListView.entryRow`). Pressing through the accessibility
/// API instead adds SwiftUI's focus update for the pressed element, a third of the measured block (16.11.2026), which
/// a mouse click never pays; a posted mouse click would activate the app, and an active app reads the chat.
/// Unknown hashes, invites and a switched-off flag do nothing. It can only open a chat the list already shows.
/// `…messung.chatliste` writes the visible chats as hashes with service, unread count and mute flag
/// (`Messung/chatliste.jsonl`), so the run can choose chats without ever seeing a name.
@MainActor
enum ChatwechselMesshaken {
    static let name = Notification.Name("org.example.pling.messung.chatwechsel")
    static let listeName = Notification.Name("org.example.pling.messung.chatliste")
    private static var beobachter: NSObjectProtocol?
    private static var listenBeobachter: NSObjectProtocol?

    struct Liste: Encodable {
        struct Chat: Encodable { let raum: String; let dienst: String; let ungelesen: Int; let stumm: Bool; let status: Bool }
        let zeit: Double
        let chats: [Chat]
    }

    static func installieren(_ model: AppModel) {
        guard beobachter == nil else { return }
        beobachter = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) {
            [weak model] note in
            let kennung = note.object as? String
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: Chatwechselmessung.schalter), let model, let kennung,
                      let raum = model.inbox.rooms.first(where: { !$0.isInvite && Chatwechselmessung.kurz($0.id) == kennung })
                else { return }
                model.selectedIMChatID = nil
                model.inbox.imOnly = false
                model.inbox.selectRoom(id: raum.id)
            }
        }
        listenBeobachter = DistributedNotificationCenter.default().addObserver(forName: listeName, object: nil,
                                                                               queue: .main) { [weak model] _ in
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: Chatwechselmessung.schalter), let model else { return }
                Chatwechselmessung.vorbereiten()
                let chats = model.inbox.visibleRooms.prefix(60).filter { !$0.isInvite }.map {
                    Liste.Chat(raum: Chatwechselmessung.kurz($0.id), dienst: $0.network.displayName,
                               ungelesen: $0.badgeUnread, stumm: $0.isMuted, status: $0.isStatusFeed)
                }
                Chatwechselmessung.schreibe(Liste(zeit: Date().timeIntervalSince1970, chats: Array(chats)),
                                            datei: "chatliste.jsonl")
            }
        }
    }
}
