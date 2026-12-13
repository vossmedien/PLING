import Foundation

/// Whether a list is being scrolled right now. The lists set it through `glitchScrollwaechter`, and the inbox
/// defers a room-list redraw until the finger stops: a sync update that re-sorts and re-diffs 500 rows under a
/// moving finger is exactly the one dropped frame the user sees. Data, badges and notifications are not deferred.
@MainActor
public final class ScrollActivity {
    public static let shared = ScrollActivity()
    public private(set) var active = false
    private var auslauf: Task<Void, Never>?

    public init() {}

    /// `false` keeps the list quiet for a short grace period: consecutive swipes have brief idle moments, and a
    /// refresh landing in one of them is the same dropped frame as during the swipe.
    public func setzen(_ an: Bool) {
        auslauf?.cancel()
        auslauf = nil
        if an {
            active = true
            return
        }
        auslauf = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.active = false
        }
    }
}
