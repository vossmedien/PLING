import Foundation
import MNAccess

/// What App Intents and Siri may do with the inbox beyond the list's own actions (A-40). Kept apart from
/// `InboxModel.swift`, so the shortcut rules do not grow the model's main file.
extension InboxModel {
    /// "Als gelesen markieren" from a shortcut: only in Pling. The user decided (3.11.2026) that Siri never sends a
    /// read receipt to a service, so this takes the same local path as reading a chat in the list — watermark,
    /// badge, delivered notifications — and no public receipt. Since 8.11.2026 it tells the user's own devices with a
    /// private receipt (`markiereStillGelesen`), which no service sees. `false` for an unknown room.
    /// `ereignis` is the newest message the caller read (Siri); nil means the server's newest message now. `frist`
    /// bounds the server look-up (Siri: what is left of its step); nil takes `stillesLesenFrist`.
    @discardableResult
    public func markiereNurInPlingGelesen(_ roomID: String, bis ereignis: String? = nil,
                                          frist: Duration? = nil) async -> Bool {
        await markiereStillGelesen(roomID, bis: ereignis, frist: frist)
    }

    /// A-38: Siri reads through the MCP's silent path — `/messages` and a focused timeline without read receipts — never
    /// through the chat view. In the background the paused client is borrowed for this read only (Review S2).
    public func siriLesen<T>(_ arbeit: (any MessageReadPort) async -> T) async -> T {
        let port = SilentReadAdapter(source: mcpReadSource())
        return await imGeliehenenClient { await arbeit(port) }
    }
}
