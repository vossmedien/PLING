import MNCore
import CoreGraphics
import MNMatrix
import SwiftUI

/// Spacing of grouped chat rows, shared by Mac and iPhone. The rule itself lives in `TimelineGruppierung`.
nonisolated enum NachrichtenDarstellung {
    /// Two bubbles of the same sender stay close.
    static let abstandInGruppe: CGFloat = 2
    /// A new sender group gets a clearly larger gap above its first bubble.
    static let abstandZwischenGruppen: CGFloat = 10
    /// Room between the sender name and its first bubble.
    static let nameAbstand: CGFloat = 4
    /// Extra room below a bubble whose reactions stick to its lower edge. Must cover the badge's overhang; the
    /// value comes from the shared badge layout (iPhone includes the invisible hit strip).
    static var reaktionAbstand: CGFloat {
        #if os(iOS)
        ReaktionsAbzeichenLayout.bodenAbstand(trefferUnten: ReaktionsAbzeichenLayout.trefferUntenIPhone)
        #else
        ReaktionsAbzeichenLayout.bodenAbstand(trefferUnten: 0)
        #endif
    }

    static func oben(fuer gruppe: Nachrichtengruppe) -> CGFloat {
        gruppe.beginnt ? abstandZwischenGruppen : abstandInGruppe
    }

    static func unten(fuer gruppe: Nachrichtengruppe, reaktionen: Bool = false) -> CGFloat {
        abstandInGruppe + (reaktionen ? reaktionAbstand : 0)
    }

    /// Space above and below a row that is not drawn by `MessageBubble`, such as an album. It follows the group
    /// of its first picture, so an album that starts a sender group gets the same gap as any other group.
    static func zeilenrand(fuer gruppe: Nachrichtengruppe, reaktionen: Bool = false) -> (oben: CGFloat, unten: CGFloat) {
        (oben(fuer: gruppe), unten(fuer: gruppe, reaktionen: reaktionen))
    }
}

extension View {
    /// The group spacing of `NachrichtenDarstellung.zeilenrand` for rows with their own layout (albums).
    func zeilenrand(fuer gruppe: Nachrichtengruppe, reaktionen: Bool = false) -> some View {
        let rand = NachrichtenDarstellung.zeilenrand(fuer: gruppe, reaktionen: reaktionen)
        return padding(.top, rand.oben).padding(.bottom, rand.unten)
    }
}
