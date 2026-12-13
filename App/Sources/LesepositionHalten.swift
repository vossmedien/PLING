import AppKit
import MNCore
import SwiftUI

/// The Mac side of the shared anchor rule (`Leseanker`): reads the clip view's top and scrolls by the correction, so
/// growth above the visible area (an older page, a reaction, a picture, a decryption) leaves the text under the
/// reader where it is. SwiftUI leaves the offset alone on size changes (`defaultScrollAnchor(nil, for: .sizeChanges)`),
/// and `scrollPosition(id:)` costs up to 1.2 s per frame at 10 000 rows. Until 7.11.2026 this view only made up for
/// older pages, from the document height (audit S10).
struct LesepositionHalten: NSViewRepresentable {
    let stand: Leseankerstand
    let haelt: Bool

    func makeNSView(context: Context) -> Sonde { Sonde() }

    func updateNSView(_ sonde: Sonde, context: Context) {
        stand.haelt = haelt
        sonde.verbinde(stand)
    }

    final class Sonde: NSView {
        private weak var stand: Leseankerstand?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func verbinde(_ neu: Leseankerstand) {
            guard stand !== neu else { return }
            stand = neu
            neu.sichtOben = { [weak self] in self?.enclosingScrollView?.contentView.bounds.origin.y }
            neu.verschiebe = { [weak self] in self?.verschiebe(um: $0) }
            neu.sichtUnten = { [weak self] in
                guard let ansicht = self?.enclosingScrollView, let inhalt = ansicht.documentView else { return nil }
                return inhalt.frame.height - ansicht.contentView.bounds.maxY
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let clip = enclosingScrollView?.contentView else { return }
            // The reader's scrolling moves the anchor to the row in sight; it never corrects by itself.
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(gerollt), name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc private func gerollt() {
            stand?.messen()
            stand?.gerollt()
        }

        private func verschiebe(um korrektur: CGFloat) {
            guard let ansicht = enclosingScrollView else { return }
            var ausschnitt = ansicht.contentView.bounds.origin
            let ende = (ansicht.documentView?.frame.height ?? 0) - ansicht.contentView.bounds.height
            ausschnitt.y = Leseanker.versatz(ausschnitt.y, plus: korrektur, minimum: 0, maximum: ende)
            ansicht.contentView.scroll(to: ausschnitt)
            ansicht.reflectScrolledClipView(ansicht.contentView)
        }
    }
}
