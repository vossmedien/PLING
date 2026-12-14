import CoreGraphics

/// Pure geometry of the album grid: picture count plus bubble width in, tile frames out. Both the Mac and the phone
/// draw exactly these frames, so the layout is testable without a window and cannot drift between the two apps.
///
/// Structure (Claude Design board `docs/design/album-raster/`):
/// - 1 picture: one 16:9 tile.
/// - 2 pictures: side by side, each half the width, a bit flatter than half its width.
/// - 3 pictures: one large square-ish tile on the left, two stacked on the right.
/// - 4 or more: one large 16:9 tile on top, a row of three below; more than four puts "+N" on the third tile.
///
/// Every frame is a whole point: columns are floored and the rest goes into the last tile of a row, so edges stay
/// sharp and the gaps stay exactly `fuge` on 1x displays too.
public struct AlbumRasterLayout: Equatable, Sendable {
    public struct Kachel: Equatable, Sendable {
        public let rahmen: CGRect
        /// "+N" on this tile when the album holds more pictures; `nil` on every other tile.
        public let mehr: Int?
    }

    public enum Plattform: Sendable {
        case mac
        case telefon
    }

    /// Gap between tiles, in points.
    public static let fuge: CGFloat = 2
    /// Bubble padding on each side of the grid; the bubble including this contour must stay inside the column.
    public static let rand: CGFloat = 3
    public static let kontur: CGFloat = rand * 2
    /// Widest album on the Mac; the bubble stays narrower than the chat column.
    public static let macBreite: CGFloat = 540
    /// The phone uses a share of its chat width, capped at the value the board shows for 390 pt.
    public static let telefonAnteil: CGFloat = 0.82
    public static let telefonBreite: CGFloat = 320
    /// The bottom row of the 4+ layout stays near square but not taller than this calm strip.
    public static let reiheMaxHoehe: CGFloat = 152

    public let breite: CGFloat
    public let hoehe: CGFloat
    public let kacheln: [Kachel]

    public var sichtbar: Int { kacheln.count }

    /// Raster width for a chat column: the bubble's own contour stays inside the column, then 540 pt at most on the
    /// Mac and 82 % (320 pt at 390) on the phone. A narrow window or a wide sidebar shrinks the album.
    public static func breite(container: CGFloat, plattform: Plattform) -> CGFloat {
        let spalte = max(0, container.rounded(.down))
        let rasterMax = max(0, spalte - kontur)
        switch plattform {
        case .mac: return min(rasterMax, macBreite)
        case .telefon: return min((spalte * telefonAnteil).rounded(), telefonBreite, rasterMax)
        }
    }

    public static func layout(anzahl: Int, breite: CGFloat) -> AlbumRasterLayout {
        let b = max(0, breite.rounded(.down))
        guard anzahl > 0, b > 0 else { return AlbumRasterLayout(breite: b, hoehe: 0, kacheln: []) }

        switch anzahl {
        case 1:
            let h = (b * 9 / 16).rounded()
            return AlbumRasterLayout(breite: b, hoehe: h,
                                     kacheln: [Kachel(rahmen: CGRect(x: 0, y: 0, width: b, height: h), mehr: nil)])
        case 2:
            let seite = ((b - fuge) / 2).rounded(.down)
            let letzte = b - fuge - seite
            let h = (seite * 0.45).rounded()
            return AlbumRasterLayout(breite: b, hoehe: h, kacheln: [
                Kachel(rahmen: CGRect(x: 0, y: 0, width: seite, height: h), mehr: nil),
                Kachel(rahmen: CGRect(x: seite + fuge, y: 0, width: letzte, height: h), mehr: nil),
            ])
        case 3:
            let links = ((b - fuge) * 2 / 3).rounded(.down)
            let rechts = b - fuge - links
            let h = links
            let oben = ((h - fuge) / 2).rounded(.down)
            let unten = h - fuge - oben
            return AlbumRasterLayout(breite: b, hoehe: h, kacheln: [
                Kachel(rahmen: CGRect(x: 0, y: 0, width: links, height: h), mehr: nil),
                Kachel(rahmen: CGRect(x: links + fuge, y: 0, width: rechts, height: oben), mehr: nil),
                Kachel(rahmen: CGRect(x: links + fuge, y: oben + fuge, width: rechts, height: unten), mehr: nil),
            ])
        default:
            let obenH = (b * 9 / 16).rounded()
            let reiheW = ((b - 2 * fuge) / 3).rounded(.down)
            let letzteW = b - 2 * fuge - 2 * reiheW
            let reiheH = min(reiheW, reiheMaxHoehe).rounded()
            let reiheY = obenH + fuge
            var kacheln = [Kachel(rahmen: CGRect(x: 0, y: 0, width: b, height: obenH), mehr: nil)]
            for index in 0 ..< 3 {
                let x = CGFloat(index) * (reiheW + fuge)
                let breite = index == 2 ? letzteW : reiheW
                kacheln.append(Kachel(rahmen: CGRect(x: x, y: reiheY, width: breite, height: reiheH),
                                      mehr: index == 2 && anzahl > 4 ? anzahl - 4 : nil))
            }
            return AlbumRasterLayout(breite: b, hoehe: reiheY + reiheH, kacheln: kacheln)
        }
    }
}
