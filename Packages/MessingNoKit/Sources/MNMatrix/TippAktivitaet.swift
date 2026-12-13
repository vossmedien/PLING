import Foundation

/// Whether the user is actively typing in an input field right now. `GlitchSystem.tippenNotiert()` updates this
/// timestamp on every keystroke with zero allocations, and `InboxModel.planeRefresh()` briefly defers room-list
/// redraws while typing so background sync bursts do not stall keystrokes on `@MainActor`.
///
/// The pause is bounded by `hoechstDauer` (~1 s) per waiting refresh so continuous typing never freezes the inbox.
@MainActor
public final class TippAktivitaet {
    public static let shared = TippAktivitaet()

    /// Trailing quiet window after the last keystroke during which room-list refreshes are deferred.
    public static let standardFenster: Duration = .milliseconds(450)
    /// Hard ceiling per waiting refresh so continuous typing never stalls room-list updates indefinitely.
    public static let standardHoechstDauer: Duration = .seconds(1)

    public let fenster: Duration
    public let hoechstDauer: Duration
    private var letzterAnschlag: ContinuousClock.Instant?

    public init(fenster: Duration = standardFenster, hoechstDauer: Duration = standardHoechstDauer) {
        self.fenster = fenster
        self.hoechstDauer = hoechstDauer
    }

    /// Records one keystroke without allocating a timer or task.
    public func notieren(jetzt: ContinuousClock.Instant = .now) {
        letzterAnschlag = jetzt
    }

    /// Clears active typing immediately (e.g. when no input field holds focus anymore).
    public func beenden() {
        letzterAnschlag = nil
    }

    /// True while the last keystroke is younger than `fenster`.
    public func istAktiv(jetzt: ContinuousClock.Instant = .now) -> Bool {
        guard let letzterAnschlag else { return false }
        return jetzt - letzterAnschlag < fenster
    }

    /// True when a refresh waiting since `seit` should defer for active typing, capped at `hoechstDauer`.
    public func pausiertRefresh(seit: ContinuousClock.Instant, jetzt: ContinuousClock.Instant = .now) -> Bool {
        restpause(seit: seit, jetzt: jetzt) > .zero
    }

    /// The remaining quiet window, bounded even if another key arrives on every wakeup.
    public func restpause(seit: ContinuousClock.Instant, jetzt: ContinuousClock.Instant = .now) -> Duration {
        guard let letzterAnschlag else { return .zero }
        return max(.zero, min(letzterAnschlag + fenster, seit + hoechstDauer) - jetzt)
    }
}
