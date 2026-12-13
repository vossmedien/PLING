import MNCore
import SwiftUI
import UIKit

/// The iPhone side of the shared anchor rule (`Leseanker`), the same as the Mac's `LesepositionHalten`: reads the
/// scroll view's visible top and scrolls by the correction. Until 7.11.2026 the iPhone kept the distance to the end
/// for every size change (`defaultScrollAnchor(.bottom)`), so a reaction or a picture below moved the text a reader
/// who had scrolled up was reading (audit S10).
struct LesepositionHaltenPhone: UIViewRepresentable {
    let stand: Leseankerstand
    let haelt: Bool

    func makeUIView(context: Context) -> Sonde { Sonde() }

    func updateUIView(_ sonde: Sonde, context: Context) {
        stand.haelt = haelt
        sonde.verbinde(stand)
    }

    final class Sonde: UIView {
        private weak var stand: Leseankerstand?
        private weak var scroll: UIScrollView?
        private var beobachtung: NSKeyValueObservation?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        func verbinde(_ neu: Leseankerstand) {
            guard stand !== neu else { return }
            stand = neu
            neu.sichtOben = { [weak self] in
                guard let scroll = self?.scrollView() else { return nil }
                return scroll.contentOffset.y + scroll.adjustedContentInset.top
            }
            neu.verschiebe = { [weak self] in self?.verschiebe(um: $0) }
            // The distance SwiftUI's `visibleRect` reports: composer and keyboard (the bottom inset) excluded.
            neu.sichtUnten = { [weak self] in
                guard let scroll = self?.scrollView() else { return nil }
                return scroll.contentSize.height
                    - (scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            beobachtung = nil
            guard window != nil, let scroll = scrollView() else { return }
            // The reader's scrolling moves the anchor to the row in sight; it never corrects by itself.
            beobachtung = scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.stand?.messen()
                    self?.stand?.gerollt()
                }
            }
        }

        private func scrollView() -> UIScrollView? {
            if let scroll { return scroll }
            var ansicht = superview
            while let aktuell = ansicht, !(aktuell is UIScrollView) { ansicht = aktuell.superview }
            scroll = ansicht as? UIScrollView
            return scroll
        }

        private func verschiebe(um korrektur: CGFloat) {
            guard let scroll = scrollView() else { return }
            let inset = scroll.adjustedContentInset
            let ende = scroll.contentSize.height + inset.bottom - scroll.bounds.height
            let y = Leseanker.versatz(scroll.contentOffset.y, plus: korrektur, minimum: -inset.top, maximum: ende)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }
}
