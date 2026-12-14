import Foundation
import MNCore

/// Which chats stay warm after the user left them (16.11.2026).
///
/// A chat switch used to build the whole timeline again: a new model, then every visible bubble and its layout in one
/// turn of the main thread. In the installed app that was the block the user felt, 180 to 700 ms with real chats
/// (`docs/design/chatwechsel/PLAN.md`, Paket 4). A warm chat keeps its model with its live timeline, and the view keeps
/// its built rows (`ConversationView`); switching back only shows it again.
///
/// - Only a plain open stays warm: no message to jump to (`focusEventID`), no silent open (assistant, warm-up), no
///   status feed, not a chat that already ended.
/// - Only a plain open reuses a warm chat. A search hit, a notification or the assistant's jump get their own model,
///   as before.
/// - At most `grenze` chats, the open one included; the oldest one leaves and keeps its small window
///   (`InboxModel.merkeFenster`).
/// - In the background a warm chat reads nothing (`ConversationModel.ruhen`); coming back it places the read marker
///   for the room's unread count of that moment (`ConversationModel.aufwachen`).
public enum WarmeChats {
    /// `defaults write org.example.pling messingno.messung.ohneWarmeChats -bool true` turns the warm chats off
    /// (limit 1: every switch takes the old path), so `Scripts/perf/chatwechsel-app.sh --ohne-warm` measures the
    /// before and after on the same installed build and the same chats. Read at every switch.
    public static let ohneSchalter = "messingno.messung.ohneWarmeChats"
    /// Mac only: the iPhone shows one chat at a time and keeps its old path (limit 1).
    public static var grenze: Int {
        #if os(macOS)
        UserDefaults.standard.bool(forKey: ohneSchalter) ? 1 : 4
        #else
        1
        #endif
    }

    public static func bleibtWarm(focusEventID: String?, silentOpen: Bool, nurVorwaermen: Bool, abgebrochen: Bool,
                                  statusFeed: Bool) -> Bool {
        focusEventID == nil && !silentOpen && !nurVorwaermen && !abgebrochen && !statusFeed
    }

    public static func wiederverwendbar(focusEventID: String?, silentOpen: Bool, fromNotification: Bool) -> Bool {
        focusEventID == nil && !silentOpen && !fromNotification
    }

    /// The list after `neu` became the open chat: it moves to the end, and from the front everything beyond `grenze`
    /// leaves. Returns the kept list and the chats that left.
    public static func nachOeffnen<Chat: AnyObject>(_ liste: [Chat], neu: Chat, grenze: Int = WarmeChats.grenze) -> (bleibt: [Chat], geht: [Chat]) {
        var bleibt = liste.filter { $0 !== neu }
        bleibt.append(neu)
        let zuviel = max(0, bleibt.count - grenze)
        return (Array(bleibt.dropFirst(zuviel)), Array(bleibt.prefix(zuviel)))
    }
}

extension InboxModel {
    /// The open chat loses the selection: it stays warm in the background, or stops as before.
    func verlasse(_ alt: ConversationModel) {
        if WarmeChats.grenze > 1, warmeChats.contains(where: { $0 === alt }), bleibtWarm(alt) {
            alt.ruhen()
            return
        }
        warmeChats.removeAll { $0 === alt }
        beende(alt)
    }

    /// The warm chat for a plain open of `roomID`, if there is one.
    func warmesModell(fuer roomID: String, focusEventID: String?, silentOpen: Bool,
                      fromNotification: Bool) -> ConversationModel? {
        guard WarmeChats.grenze > 1,
              WarmeChats.wiederverwendbar(focusEventID: focusEventID, silentOpen: silentOpen,
                                          fromNotification: fromNotification) else { return nil }
        return warmeChats.last { $0.roomID == roomID && bleibtWarm($0) }
    }

    /// Shows a warm chat again: it becomes the open chat, the newest of the list, takes the room's summary of this
    /// moment and places its read marker. All of it in the switch itself, nothing deferred.
    func zeigeWarm(_ warm: ConversationModel, ungelesen: Int, hatUngelesen: Bool = false) {
        let aktuell = rooms.first { $0.id == warm.roomID }
        warm.uebernimm(summary: aktuell, reaktionEventID: aktuell.flatMap(aktuelleReaktion(fuer:))?.eventID)
        conversation = warm
        nimmWarmAuf(warm)
        warm.aufwachen(ungelesen: ungelesen, hatUngelesen: hatUngelesen || ungelesen > 0)
    }

    /// Records `model` as the newest warm chat; the oldest beyond the limit stops, and so does an older model of the
    /// same room (a notification opens its own one, review W6).
    func nimmWarmAuf(_ model: ConversationModel) {
        guard bleibtWarm(model) else { return }
        let doppelt = warmeChats.filter { $0 !== model && $0.roomID == model.roomID }
        let (bleibt, geht) = WarmeChats.nachOeffnen(warmeChats.filter { warm in !doppelt.contains { $0 === warm } },
                                                    neu: model)
        warmeChats = bleibt
        for alt in doppelt + geht where alt !== conversation { beende(alt) }
    }

    /// A warm chat whose room left the list (left, forgotten, removed) ends without leaving a window behind: the
    /// removal paths clear `chatFenster` themselves, and the window must not come back (review W4).
    func warmeChatsAbgleichen() {
        guard warmeChats.contains(where: { $0 !== conversation }) else { return }
        let weg = warmeChats.filter { warm in warm !== conversation && !rooms.contains { $0.id == warm.roomID } }
        guard !weg.isEmpty else { return }
        warmeChats.removeAll { warm in weg.contains { $0 === warm } }
        for alt in weg {
            alt.abbrechen()
            alt.raeumeMedienAuf()
        }
    }

    /// Ends every warm chat (sign-out, reset).
    func beendeWarmeChats() {
        let alle = warmeChats
        warmeChats = []
        alle.forEach(beende)
    }

    private func bleibtWarm(_ model: ConversationModel) -> Bool {
        WarmeChats.bleibtWarm(focusEventID: model.focusEventID, silentOpen: model.silentOpen,
                              nurVorwaermen: model.nurVorwaermen,
                              abgebrochen: model.istAbgebrochen || model.oeffnenGescheitert,
                              statusFeed: model.summary?.isStatusFeed == true)
    }

    /// The old path of a chat that leaves: its window stays for an instant reopen, loading stops, and the files it
    /// decrypted for a viewer go. A warm chat keeps them while it rests (its GIFs play from them) and drops them here.
    private func beende(_ model: ConversationModel) {
        merkeFenster(model)
        model.abbrechen()
        model.raeumeMedienAuf()
    }
}
