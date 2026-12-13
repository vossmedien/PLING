import MNMatrix
import MNSummary

/// Copies the open chat on the main actor, then builds fingerprint and overview off it. Both happen
/// once per click and never on the main thread.
struct ChatSummaryRequest: Sendable {
    let roomID: String
    let overview: ChatOverview
    let basis: String

    @MainActor
    static func make(conversation: ConversationModel, roomID: String) async -> ChatSummaryRequest? {
        guard conversation.roomID == roomID else { return nil }
        let snapshot = conversation.overviewSnapshot
        return await Task.detached(priority: .userInitiated) {
            let chat = OverviewSnapshotBuilder.chat(snapshot)
            return ChatSummaryRequest(roomID: roomID,
                                      overview: ChatOverviewService().overview(of: chat),
                                      basis: OverviewSnapshotBuilder.fingerprint(snapshot))
        }.value
    }
}
