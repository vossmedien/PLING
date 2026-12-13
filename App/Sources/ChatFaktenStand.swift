import Foundation
import MNMatrix
import Observation

/// The open chat's `ChatActionFacts`, stored and written only when they change. Every bubble needs them for its reaction
/// rule; read straight from the inbox, each visible bubble followed `inbox.rooms` and re-ran for every sync update of
/// any chat. Same pattern as `AppModel.menuBarUnread`.
///
/// Every `verfolge` starts a new generation. A tracking chain of an earlier one ends at its next change instead of
/// registering again, so N chat switches never leave N chains each re-reading on every change.
@MainActor @Observable
final class ChatFaktenStand {
    private(set) var fakten: ChatActionFacts?
    @ObservationIgnored private var verfolgt: (inbox: InboxModel, roomID: String)?
    @ObservationIgnored private var generation = 0
    #if DEBUG
    /// How often the facts were read from the inbox; a test counts it instead of timing the chains.
    @ObservationIgnored private(set) var abgleiche = 0
    #endif

    func verfolge(inbox: InboxModel, roomID: String) {
        generation &+= 1
        verfolgt = (inbox, roomID)
        abgleichen(generation)
    }

    private func abgleichen(_ kette: Int) {
        guard kette == generation, let (inbox, roomID) = verfolgt else { return }
        #if DEBUG
        abgleiche += 1
        #endif
        let neu = withObservationTracking { inbox.chatActionFacts(roomID) } onChange: { [weak self] in
            Task { @MainActor in self?.abgleichen(kette) }
        }
        if neu != fakten { fakten = neu }
    }

    /// The stand's facts once it follows this room; before that (first body pass) the inbox answers directly.
    /// `MN_SYNC_ALT=1` (debug lab only) reads the inbox every time, the old path, for the before measurement.
    static func fakten(_ stand: ChatFaktenStand?, inbox: InboxModel, roomID: String) -> ChatActionFacts? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_SYNC_ALT"] == "1" { return inbox.chatActionFacts(roomID) }
        #endif
        if let stand, stand.verfolgt?.roomID == roomID { return stand.fakten }
        return inbox.chatActionFacts(roomID)
    }
}
