import Foundation

/// The one shared overview path. Pure code, no model, no network.
///
/// The build walks every loaded message and parses dates, so callers run it off the main thread
/// (`Task.detached`) and only hand the finished value back to the main actor.
public struct ChatOverviewService: Sendable {
    public init() {}
    public func overview(of chat: SummaryChat) -> ChatOverview {
        OverviewBuilder().build(chat)
    }
}
