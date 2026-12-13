import Foundation
import MNAccess
import MNMatrix

/// The binding both apps register: the shared `InboxModel` plus the two things only the host knows — how to start
/// the session when an intent launched the process, and how to bring a chat to the front.
@MainActor
public final class InboxKurzbefehle: KurzbefehlAnbindung {
    private let inbox: InboxModel
    private let start: @MainActor () async -> Void
    private let oeffnen: @MainActor (String) -> Void
    /// Called after a successful send from a shortcut into a chat that is not open; the iPhone donates the outgoing
    /// interaction there (A-36). The open chat's send reports through `InboxModel.onSendeergebnis`, which donates
    /// already, so it is left out here to donate once.
    public var nachDemSenden: (@MainActor (SiriKandidat) -> Void)?

    public init(inbox: InboxModel, start: @escaping @MainActor () async -> Void,
                oeffnen: @escaping @MainActor (String) -> Void) {
        self.inbox = inbox
        self.start = start
        self.oeffnen = oeffnen
    }

    public func bereitmachen() async { await start() }

    public var zustand: KurzbefehlZustand {
        switch inbox.state {
        case .signedOut: return inbox.hasStoredSession ? .laedt : .abgemeldet
        case .ready: return .bereit
        // Rows from the local store are enough to address a chat while the sync still connects.
        case .connecting, .offline: return inbox.rooms.isEmpty ? .laedt : .bereit
        }
    }

    public var verzeichnis: SiriVerzeichnis { SiriVerzeichnis(rooms: inbox.rooms) }

    public var ungelesen: [UngelesenerChat] {
        inbox.badgeChats.map { room in
            UngelesenerChat(roomID: room.id, anzeigename: room.displayName, netzwerk: room.network,
                            istGruppe: !room.isDirect, anzahl: max(room.unread, 1))
        }
    }

    public func sende(_ text: String, an roomID: String, frist: Duration) async -> Sendestand {
        let ziel = verzeichnis.kandidaten.first { $0.roomID == roomID }
        let offen = roomID == inbox.selectedRoomID
        let ausgang = await inbox.sende(text, toRoom: roomID, frist: frist)
        if ausgang == .gesendet, let ziel, !offen { nachDemSenden?(ziel) }
        return ausgang
    }

    public func oeffne(_ roomID: String) { oeffnen(roomID) }

    public func markiereGelesen(_ roomID: String, bis ereignis: String?, frist: Duration) async -> Bool {
        await inbox.markiereNurInPlingGelesen(roomID, bis: ereignis, frist: frist)
    }

    public var eigeneKennung: String? { inbox.userID }

    public func lies<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T { await inbox.siriLesen(arbeit) }
}
