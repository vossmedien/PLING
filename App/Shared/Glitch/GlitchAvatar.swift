import SwiftUI

/// Initials avatar with a stable color per room/user.
///
/// Its silhouette is the design's stepped tile. The ring of a status story or an unread row runs on the same
/// form (`GlitchAvatarRing`), so the tile never stands out of its ring as a second shape.
struct Avatar: View {
    let name: String
    let seed: String
    var size: CGFloat = 40

    /// The design's four tones; `onAccent` reaches 4.5:1 on each of them.
    private static var tones: [Color] { [Theme.cyan, Theme.magenta, Theme.lime, Theme.textPrimary] }

    var body: some View {
        let initial = name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
        let index = abs(seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }) % Self.tones.count
        GlitchForm.kachel(size).fill(Self.tones[index])
            .frame(width: size, height: size)
            .overlay(Text(initial).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(Theme.onAccent))
            .accessibilityHidden(true)
    }
}

/// Ring of a status story or an unread row.
///
/// It is stroked on the avatar's own stepped form: with a circle over the tile, the tile's corners stood out of
/// the ring and the row showed two shapes at once. Calm mode turns both into the same rounded rectangle.
struct GlitchAvatarRing: View {
    /// Size of the picture or initials inside the ring.
    let groesse: CGFloat
    /// Visible space between the avatar's outline and the ring.
    var abstand: CGFloat = 1
    var band: CGFloat = 2
    var farbe: Color

    /// Bounding box of the visible ring, including the stroke.
    var aussen: CGFloat { groesse + 2 * (abstand + band) }

    /// Path the stroke runs on, in the view's own frame. Picture and ring share the form.
    var form: GlitchForm { GlitchForm.kachel(aussen - band) }

    var body: some View {
        form
            .stroke(farbe, lineWidth: band)
            .frame(width: aussen - band, height: aussen - band)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
