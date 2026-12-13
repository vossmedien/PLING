#if os(macOS)
import MatrixRustSDK

/// Hands the SDK's sync states to the service core, in the order the SDK reports them.
final class CockpitSyncBeobachter: SyncServiceStateObserver, @unchecked Sendable {
    private let melde: @Sendable (SyncServiceState) -> Void

    init(_ melde: @escaping @Sendable (SyncServiceState) -> Void) { self.melde = melde }

    func onUpdate(state: SyncServiceState) { melde(state) }
}

/// Tells the service core that the server refused its session (token revoked, device removed, password reset).
final class CockpitAnmeldungBeobachter: ClientDelegate, @unchecked Sendable {
    private let melde: @Sendable (_ soft: Bool) -> Void

    init(_ melde: @escaping @Sendable (_ soft: Bool) -> Void) { self.melde = melde }

    func didReceiveAuthError(isSoftLogout: Bool) { melde(isSoftLogout) }
    func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}
#endif
