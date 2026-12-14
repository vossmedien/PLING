import MNMatrix
import SwiftUI

/// The chat actions of one room as menu entries. Only actions the service or the app really performs are shown, and a
/// change that stays in MessingNo says so in its own line (docs/CHAT-AKTIONEN.md).
struct ChatAktionMenu: View {
    let inbox: InboxModel
    let room: RoomSummary
    /// The row is shown in "Neu" even if its own unread count already fell (the open chat is held there).
    var inNew = false

    var body: some View {
        // Placement in "Neu" and the menu come from one source: a visible Neu row always offers "Als gelesen
        // markieren", a normal read row does not.
        let sichtbar = inbox.chatActions(for: room.id).filter {
            $0.action != .markRead || ChatActionCapability.showsMarkRead(hasUnread: room.hasUnread, inNew: inNew)
        }
        ForEach(sichtbar, id: \.action) { capability in
            Button {
                inbox.requestChatAction(capability.action, on: room.id)
            } label: {
                Label(titel(capability), systemImage: capability.action.symbol)
            }
            .accessibilityLabel(voiceOver(capability))
            .accessibilityHint(capability.note)
            .accessibilityIdentifier("chat.aktion.\(capability.action.rawValue)")
        }
    }

    /// The reach stands in the title, so a local change is visible before the user picks it. Marking as read is a
    /// network effect (the contact gets the receipt), so it says that too.
    private func titel(_ capability: ChatActionCapability) -> String {
        "\(capability.action.title)\(zusatz(capability))"
    }

    private func voiceOver(_ capability: ChatActionCapability) -> String {
        "\(capability.action.title)\(zusatz(capability))"
    }

    private func zusatz(_ capability: ChatActionCapability) -> String {
        if let reach = capability.reachLabel { return " (\(reach))" }
        if capability.action == .markRead, capability.reach == .network { return " (sendet Lesebestätigung)" }
        return ""
    }
}

/// The confirmation for leave, unfollow, block, unblock and delete, and the notice afterwards. One modifier for Mac
/// and iPhone, so both name service and chat and neither runs a bulk action.
struct ChatAktionDialog: ViewModifier {
    let inbox: InboxModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                inbox.pendingChatAction.map { ChatActionPrompt.title($0.action, roomName: $0.roomName, network: $0.network) } ?? "Chat-Aktion",
                isPresented: Binding(get: { inbox.pendingChatAction != nil },
                                     set: { if !$0 { inbox.dismissPendingChatAction() } }),
                presenting: inbox.pendingChatAction
            ) { pending in
                Button(pending.action.title, role: .destructive) {
                    // The dismissal clears the stored action before this task runs, so the button carries its own.
                    Task { await inbox.confirmChatAction(pending) }
                }
                .accessibilityIdentifier("chat.aktion.bestaetigen")
                Button("Abbrechen", role: .cancel) { inbox.cancelPendingChatAction() }
                    .keyboardShortcut(.cancelAction)
            } message: { pending in
                Text(ChatActionPrompt.message(pending.action, roomName: pending.roomName, network: pending.network,
                                              facts: inbox.chatActionFacts(pending.roomID) ?? fallback(pending)))
            }
            .alert(item: Binding(get: { inbox.chatActionNotice },
                                 set: { inbox.chatActionNotice = $0 })) { notice in
                Alert(title: Text(notice.title), message: Text(notice.text), dismissButton: .default(Text("OK")))
            }
    }

    /// The room can vanish between the choice and the answer; the dialog still has to name it.
    private func fallback(_ pending: PendingChatAction) -> ChatActionFacts {
        ChatActionFacts(network: pending.network, isDirect: false, isGroup: true, isStatusFeed: false, isFollowed: false)
    }
}

extension View {
    func chatAktionenDialog(_ inbox: InboxModel) -> some View {
        modifier(ChatAktionDialog(inbox: inbox))
    }
}
