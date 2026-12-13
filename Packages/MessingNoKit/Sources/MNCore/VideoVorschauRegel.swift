import CoreGraphics
import Foundation

/// Pure rules for a video's still in the chat history: when a row may ask for it, how long it has to stay visible,
/// and the surface size that never jumps between the loading, error and picture states.
///
/// The same values feed the Mac, the iPhone and the album grid, so a still cannot appear at a different size on one
/// of them. The real limit lives in `VideoBild.maxVorschauBytes`; this type only carries the timing and geometry.
public enum VideoVorschauRegel {
    /// A row has to stay visible this long before its film may be fetched. A quick scroll past the row never starts
    /// a download; the view cancels the waiting task when the row leaves the screen.
    public static let sichtbarWartezeit: Duration = .seconds(1)

    /// Widest surface of a video bubble in the list. The video is scaled down into this box, never up.
    public static let maxBreite: CGFloat = 320
    /// Tallest surface of a video bubble. A portrait film is capped here instead of growing past the row.
    public static let maxHoehe: CGFloat = 320
    /// Used while the event carries no width/height: a calm landscape frame.
    public static let standardVerhaeltnis: CGFloat = 16.0 / 9.0
    /// Smallest height a surface keeps, so a very wide film still shows a usable picture.
    public static let mindestHoehe: CGFloat = 120

    /// The fixed surface for a video row. `nil` or broken dimensions fall back to 16:9, so the area is the same
    /// before the video arrived as after; the play badge and the metadata never move it.
    public static func masse(video breite: CGFloat?, hoehe: CGFloat?,
                             maxBreite: CGFloat = maxBreite,
                             maxHoehe: CGFloat = maxHoehe) -> CGSize {
        guard let breite, let hoehe, breite > 0, hoehe > 0, breite.isFinite, hoehe.isFinite else {
            let b = maxBreite.rounded(.down)
            return CGSize(width: b, height: max(mindestHoehe, (b / standardVerhaeltnis).rounded()))
        }
        let skala = min(1, maxBreite / breite, maxHoehe / hoehe)
        let b = max(1, (breite * skala).rounded(.down))
        let h = max(1, (hoehe * skala).rounded(.down))
        return CGSize(width: b, height: h)
    }

    /// The surface for a row with a known video size; the video info is what the event declares.
    public static func masse(fuer groesse: CGSize?, maxBreite: CGFloat = maxBreite,
                             maxHoehe: CGFloat = maxHoehe) -> CGSize {
        masse(video: groesse?.width, hoehe: groesse?.height, maxBreite: maxBreite, maxHoehe: maxHoehe)
    }

    /// Waits for the visibility window and only then runs the loader. A cancelled wait returns `nil` without ever
    /// calling the loader, which is the rule behind "a fast scroll loads no film".
    public static func nachSichtbarkeit<T: Sendable>(_ wartezeit: Duration = sichtbarWartezeit,
                                                     _ laden: @Sendable () async -> T?) async -> T? {
        do {
            try await Task.sleep(for: wartezeit)
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return await laden()
    }
}
