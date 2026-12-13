import MNMatrix

/// The session restore runs once per process. The scene's task and an App Intent that launched the app without a
/// scene (A-40) both ask for it; whoever comes second waits for the same run instead of starting a second one.
@MainActor
enum PhoneStart {
    private static var lauf: Task<Void, Never>?

    static func restoreEinmal(_ inbox: InboxModel) async {
        if lauf == nil { lauf = Task { await inbox.restore() } }
        await lauf?.value
    }
}
