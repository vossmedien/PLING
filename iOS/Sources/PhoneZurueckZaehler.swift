import MNMatrix
import SwiftUI

/// The open iPhone chat's count beside the back arrow, as WhatsApp shows it: how many *other* chats are unread
/// (issue #32). No rule of its own: the chats are exactly the ones the app badge counts (`BadgeRule.state` with the
/// same inputs as `InboxModel.badgeCount`), counted as chats and without the open one. Nothing at 0, "99+" from 100.
extension View {
    /// Hangs the count on the chat's leading bar item (the avatar), drawn outside it at the back arrow's upper
    /// right corner. It takes no room in the bar: an item of its own needs a full 44 pt slot and pushed the gallery
    /// and the chat actions into the overflow menu, and inside the avatar's capsule "12" wrapped (lab, #32).
    func phoneZurueckZaehler(roomID: String) -> some View {
        overlay(alignment: .topLeading) {
            PhoneZurueckZaehler(roomID: roomID).fixedSize().offset(x: PhoneZurueckZaehler.versatz, y: -8)
        }
    }
}

struct PhoneZurueckZaehler: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    let roomID: String

    /// From the avatar's leading edge to the back arrow's corner: the capsule's inset and the gap between the two
    /// capsules of the iOS 26 bar. Earlier systems have no capsules, there the number stands between the two.
    static var versatz: CGFloat {
        if #available(iOS 26.0, *) { -24 } else { -12 }
    }

    /// The badge's counted chats without the open one. Read in `body`, so every change of the rooms, the snoozes,
    /// the focus profile or a silence updates the number while the chat stays open.
    static func andereUngelesene(_ inbox: InboxModel, ohne roomID: String) -> Int {
        let policy = inbox.notificationPolicy
        let gezaehlt = BadgeRule.state(inbox.rooms, profile: inbox.preferences.activeProfile?.networks,
                                       snoozed: { inbox.preferences.isSnoozed($0) },
                                       silenced: policy.mutedNetworks,
                                       everythingSilenced: policy.isEverythingMuted()).rooms
        return gezaehlt.subtracting([roomID]).count
    }

    static func sprache(_ anzahl: Int) -> String {
        "Zurück, \(anzahl) \(anzahl == 1 ? "ungelesener Chat" : "ungelesene Chats")"
    }

    var body: some View {
        let anzahl = Self.andereUngelesene(inbox, ohne: roomID)
        if anzahl > 0 {
            // No touch target of its own: it lies on the back arrow's corner, whose tap it must not take, and a
            // view drawn outside its bar item gets no touch anyway. VoiceOver reads it as the way back and may use
            // it as one.
            UnreadBadge(count: anzahl)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.sprache(anzahl))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { dismiss() }
                .accessibilityIdentifier("chat.zurueck.zaehler")
        }
    }
}
