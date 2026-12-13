import CoreFoundation
import Foundation

/// Whether the main thread rests: the time between a run-loop wake-up and its next wait, as `deliver.sh` reads it
/// from a `sample` (`main_thread_resting`, at least 90 % waiting). Used to stagger the web accounts after the start.
///
/// The wake-up is stamped by the first observer (`CFIndex.min`) and the wait by the last (`CFIndex.max`): Core
/// Animation's commit (order 2 000 000) and AppKit's display cycle run in `beforeWaiting` too, and a single observer
/// at order 0 counted them as rest (Review W3-A S1).
@MainActor
public final class HauptthreadRuhe {
    /// Busy at most this share of the window counts as resting: half the 10 % the start check allows, so the next
    /// page does not wake while the previous one still holds the main thread just under that line.
    public static let hoechstensBeschaeftigt = 0.1 / 2

    private var beschaeftigt: TimeInterval = 0
    private var wach: CFAbsoluteTime?
    private var beobachter: [CFRunLoopObserver] = []

    public init() {
        beobachter = [(CFRunLoopActivity.afterWaiting, CFIndex.min), (.beforeWaiting, CFIndex.max)].map { aktivitaet, ordnung in
            let neu = CFRunLoopObserverCreateWithHandler(nil, aktivitaet.rawValue, true, ordnung) { [weak self] _, aktivitaet in
                MainActor.assumeIsolated { self?.melde(aktivitaet) }
            }!
            CFRunLoopAddObserver(CFRunLoopGetMain(), neu, .commonModes)
            return neu
        }
    }

    isolated deinit {
        for neu in beobachter { CFRunLoopRemoveObserver(CFRunLoopGetMain(), neu, .commonModes) }
    }

    private func melde(_ aktivitaet: CFRunLoopActivity) {
        let jetzt = CFAbsoluteTimeGetCurrent()
        if aktivitaet == .afterWaiting {
            wach = jetzt
        } else if let wach {
            beschaeftigt += jetzt - wach
            self.wach = nil
        }
    }

    /// Busy time so far, with the iteration that is running right now (the one that resumes `warten`).
    private var bisJetzt: TimeInterval { beschaeftigt + (wach.map { CFAbsoluteTimeGetCurrent() - $0 } ?? 0) }

    /// Returns once a whole `fenster` was busy at most `hoechstensBeschaeftigt`, or after `hoechstens`.
    /// Ceiling: a page that never settles (an endless animation) costs every following account this wait; the
    /// upgrade path is to wake on the page's own load state (`WKWebView.isLoading`) instead of the main thread.
    public func warten(fenster: Duration = .seconds(1), hoechstens: Duration = .seconds(15)) async {
        let ende = ContinuousClock.now + hoechstens
        let sekunden = Double(fenster.components.seconds) + Double(fenster.components.attoseconds) / 1e18
        while ContinuousClock.now < ende {
            let vorher = bisJetzt
            try? await Task.sleep(for: fenster)
            if Task.isCancelled { return }
            if (bisJetzt - vorher) / sekunden <= Self.hoechstensBeschaeftigt { return }
        }
    }
}
