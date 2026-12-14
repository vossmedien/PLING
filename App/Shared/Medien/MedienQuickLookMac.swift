#if os(macOS)
import AppKit
import Quartz
import SwiftUI

/// QuickLook on the Mac renders PDF, Office, audio, text and unknown files in place. Active content never
/// reaches it: the viewer reads it as text instead.
///
/// QuickLook aborts the app in `-[QLPreviewView deactivate]` (build 1922, #83) whenever `close()` reaches a
/// view that is not active, and on a `previewItem` set after `close()`. A view is active only while it is in a
/// window: not yet before it gets there, not after a first `close()`, not after it left the window. So each view
/// shows exactly one item, the handle closes it at most once and only while it is active, and after a close the
/// next file gets a fresh view. Closing during SwiftUI's teardown is never tried: by then it left the window.
struct MedienQuickLook: View {
    let url: URL
    let handle: QuickLookHandle

    var body: some View {
        // A closed view never takes an item again: the identity changes with each close.
        MedienQuickLookFlaeche(url: url, handle: handle)
            .id(QuickLookIdentitaet(url: url, lauf: handle.lauf))
    }
}

private struct QuickLookIdentitaet: Hashable {
    let url: URL
    let lauf: Int
}

private struct MedienQuickLookFlaeche: NSViewRepresentable {
    let url: URL
    let handle: QuickLookHandle

    func makeNSView(context: Context) -> QuickLookAnsicht {
        let view = QuickLookAnsicht(frame: .zero, style: .normal) ?? QuickLookAnsicht()
        view.autostarts = true
        view.previewItem = url as NSURL
        handle.uebernehmen(view)
        return view
    }

    /// The identity carries the URL, so a view never sees a second item.
    func updateNSView(_ view: QuickLookAnsicht, context: Context) {}

    static func dismantleNSView(_ view: QuickLookAnsicht, coordinator: ()) {
        // Gone from SwiftUI: nothing reaches this view any more, not even a task that is still running.
        view.handle?.abgebaut(view)
    }
}

/// Follows QuickLook's own activation: it activates when the view enters a window and deactivates when it
/// leaves one, when that window closes (a sheet torn down from outside), or when the view is closed.
final class QuickLookAnsicht: QLPreviewView {
    private(set) var aktiv = false
    weak var handle: QuickLookHandle?

    override func viewWillMove(toWindow neues: NSWindow?) {
        super.viewWillMove(toWindow: neues)
        let mitteilungen = NotificationCenter.default
        if let window { mitteilungen.removeObserver(self, name: NSWindow.willCloseNotification, object: window) }
        if let neues {
            mitteilungen.addObserver(self, selector: #selector(fensterSchliesst),
                                     name: NSWindow.willCloseNotification, object: neues)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        aktiv = window != nil
    }

    @objc private func fensterSchliesst(_ mitteilung: Notification) {
        aktiv = false
    }

    /// Closes only an active view, and only once per activation. Returns whether it closed.
    func schliessenWennAktiv() -> Bool {
        guard aktiv, window != nil else { return false }
        aktiv = false
        close()
        return true
    }
}

/// Lets the viewer close QuickLook before SwiftUI removes it; QuickLook keeps audio and decoding running
/// until `close()`.
@MainActor
@Observable
final class QuickLookHandle {
    /// Changes after each close, so the next file is shown in a fresh view.
    private(set) var lauf = 0
    @ObservationIgnored private weak var ansicht: QuickLookAnsicht?

    /// Whether the shown view is active, i.e. a close would reach QuickLook.
    var istAktiv: Bool { ansicht?.aktiv == true }

    func uebernehmen(_ view: QuickLookAnsicht) {
        view.handle = self
        ansicht = view
    }

    func abgebaut(_ view: QuickLookAnsicht) {
        if ansicht === view { ansicht = nil }
    }

    /// Closes the shown view at most once; a view that never became active, or no longer is, is left alone.
    func schliessen() {
        guard let view = ansicht else { return }
        ansicht = nil
        lauf += 1
        if view.schliessenWennAktiv() {
            MedienPruefung.melden("quicklook geschlossen")
        } else {
            MedienPruefung.melden("quicklook nicht aktiv, nicht geschlossen")
        }
    }
}
#endif
