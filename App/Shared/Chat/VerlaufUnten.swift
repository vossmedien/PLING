import SwiftUI

extension View {
    /// Puts a history that is shorter than its scroll view at the bottom, next to the composer, by layout alone.
    ///
    /// The content is at least as tall as the scroll view's visible area and stands at its bottom; a longer history
    /// keeps its own height. This replaces `defaultScrollAnchor(.bottom, for: .alignment)` in every history view.
    /// That anchor commits a new scroll offset whenever the content crosses the height of the view. Right after a chat
    /// switch a lazy timeline holds a few rows with estimated heights, and its height swings around the view's: each
    /// swing committed an offset that asked for an immediate update, inside AppKit's display cycle (window drag
    /// margins → hit test → graph update). After as many passes as the window has views AppKit threw
    /// `NSGenericException` and Pling ended (16.11.2026, build 1762, `Scripts/chatwechsel-labor.sh`). Here nothing
    /// scrolls: the visible height is a layout input (`containerRelativeFrame`), not state written from geometry.
    ///
    /// The spacer has no width, so the content keeps its own width and horizontal placement in the scroll view. It is
    /// one point shorter than the visible area: a short chat stays strictly shorter than its view, so it never scrolls
    /// and the rules that ask "does the content fill the view" (`ChatSichtbarkeit.aelterLaden`, `warGefuellt`) keep
    /// their answer whatever the rounding of the frame; a short chat with older messages still pages by itself. The
    /// point lies inside the bottom padding of every history.
    func verlaufUnten() -> some View {
        ZStack(alignment: .bottom) {
            Color.clear.frame(width: 0).containerRelativeFrame(.vertical) { laenge, _ in max(0, laenge - 1) }
            self
        }
    }
}
