import MatrixRustSDK

final class SyncStateListener: SyncServiceStateObserver, @unchecked Sendable {
    private let onChange: @Sendable (SyncServiceState) -> Void
    init(_ onChange: @escaping @Sendable (SyncServiceState) -> Void) { self.onChange = onChange }
    func onUpdate(state: SyncServiceState) { onChange(state) }
}

final class AuthErrorListener: ClientDelegate, @unchecked Sendable {
    private let onAuthError: @Sendable (_ softLogout: Bool) -> Void
    init(_ onAuthError: @escaping @Sendable (_ softLogout: Bool) -> Void) { self.onAuthError = onAuthError }
    func didReceiveAuthError(isSoftLogout: Bool) { onAuthError(isSoftLogout) }
    func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}

/// A room's timeline can already be gone when its send succeeds (back on iPhone).
/// The client listener survives that switch. A local echo, failure or cancellation is never a receipt.
final class SendevorschauListener: SendQueueRoomUpdateListener, Sendable {
    private let bestaetigt: @Sendable (String, String, String) -> Void
    init(_ bestaetigt: @escaping @Sendable (String, String, String) -> Void) { self.bestaetigt = bestaetigt }

    func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
        guard case .sentEvent(let txn, let event) = update else { return }
        bestaetigt(roomId, event, txn)
    }
}

/// Timeline and queue may report the same confirmation in either order. Keep only the last
/// 64 identities in this account session. A direct send without either id still triggers a look.
struct SendevorschauAbgleich {
    private var letzte: [(raum: String, event: String?, txn: String?)] = []

    mutating func fehlgeschlagen(_ raum: String) {
        letzte.removeAll { $0.raum == raum }
    }

    mutating func neu(_ raum: String, event: String?, txn: String?) -> Bool {
        guard event != nil || txn != nil else { return true }
        if let i = letzte.firstIndex(where: { eintrag in
            eintrag.raum == raum && ((event != nil && eintrag.event == event) || (txn != nil && eintrag.txn == txn))
        }) {
            if let event { letzte[i].event = event }
            if let txn { letzte[i].txn = txn }
            return false
        }
        if letzte.count == 64 { letzte.removeFirst() }
        letzte.append((raum, event, txn))
        return true
    }
}
