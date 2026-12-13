import MNMatrix
import SwiftUI

/// The small header above a forwarded message: „↪ Weitergeleitet · <Name>“, secondary colour, one line. It sits
/// above the text so the forwarded text itself stays exactly what was written; the same view serves the Mac and the
/// iPhone.
struct WeiterleitungKopfzeile: View {
    let absender: String
    /// On one's own bubble the secondary colour of the bubble applies, not the one of incoming text.
    let eigen: Bool
    /// The iPhone uses its caption size, the Mac the compact size of its meta lines.
    var telefon = false

    var body: some View {
        Text(Weiterleitung.kopfzeile(absender))
            .font(telefon ? .caption2.weight(.medium) : .system(size: 11, weight: .medium))
            .foregroundStyle(eigen ? Theme.metaOwn : Theme.textSecondary)
            .lineLimit(1)
            .accessibilityIdentifier("message.forwarded")
    }
}
