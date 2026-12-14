#if os(macOS)
import AppKit

/// Width of the Mac timeline's message column, the input of the album width (`AlbumRasterLayout.breite`).
///
/// It comes from the scroll view's own width, never from the laid-out content. A classic scroll bar (mouse attached,
/// or "always show scroll bars") takes its width from the content while it shows, and it shows only while the content
/// is taller than the view. The column measured inside the content (a `GeometryReader`, until build 1922) therefore
/// changed with the bar, the album's width and height with the column, and the bar with the height: in a chat whose
/// height lay within those few points of the view's, the bar went on and off without end and Pling hung at start
/// (build 1910, #79, sample hang-37720: `_setVerticalScrollerHidden:` and `NSClipView setFrameSize:` in every turn,
/// the measurement at ConversationView.swift:1012/1013). Here the bar's room is always set aside, so the column is the
/// same with and without the bar and nothing feeds back.
enum Zeitleistenspalte {
    /// Room of a classic vertical scroll bar; an overlay bar takes none.
    static var balken: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    /// Column width for a scroll view `rollbereich` wide whose content has `rand` padding on each side.
    static func breite(rollbereich: CGFloat, rand: CGFloat, balken: CGFloat = Zeitleistenspalte.balken) -> CGFloat {
        max(0, rollbereich - 2 * rand - balken)
    }
}
#endif
