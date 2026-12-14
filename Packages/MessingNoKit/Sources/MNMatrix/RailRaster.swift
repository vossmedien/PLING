import CoreGraphics
import MNCore

/// The vertical raster of the rail's rows: one visible gap between every two elements that follow each other, be it
/// a service, a folder's head or a service inside a folder. A service row is the tile's box (44) plus a 2 pt gap and
/// its caption line (12); a service without a caption ends with its tile, so its row is the tile alone. Inside an open folder the rows are as high as what they show: the head is its cap and its
/// name, a member its smaller picture and its caption. The folder's frame keeps the same margin above its head and
/// below its last member. Pure numbers, so a measurement test covers the layout without a window (user findings
/// 4.11.2026 and 10.11.2026, #43: with every row on one pitch the smaller pictures stood 18 pt apart, the name
/// 39 pt above the first service, while two services stand 10 pt apart; build 1582, #43: an empty caption line kept
/// 14 pt under every service without a caption, so a closed folder, whose name always shows, stood 24 pt below such
/// a service and 10 pt above the next).
public enum RailRaster {
    /// A captioned service's row, or a closed folder's: the tile box plus its caption line.
    public static let zeilenhoehe: CGFloat = 58
    /// The gap the stack leaves between two rows: the one visible measure between two elements.
    public static let abstand: CGFloat = 10
    /// A service row plus the gap: the distance between two service tops.
    public static var schritt: CGFloat { zeilenhoehe + abstand }
    /// The frame's margin above an open folder's head and below its last member.
    public static let ordnerInnenabstand: CGFloat = 10
    /// The visible gap between an open folder's frame and the entry before or after it.
    public static var ordnerAussenabstand: CGFloat { abstand }

    /// The tile box of a service row.
    public static let kachel: CGFloat = 44
    /// The cap of an open folder's head: its symbol, the member count and the chevron.
    public static let kappe: CGFloat = 18
    /// The caption line under a picture and the gap between the two.
    public static let beschriftung: CGFloat = 12
    public static let bildabstand: CGFloat = 2

    /// What a row is in the raster.
    public enum Zeile: Equatable, Sendable {
        /// A service outside every folder, or a closed folder (always `beschriftet`: its name).
        case eintrag(beschriftet: Bool = true)
        /// The head of an open folder; `letzte` when no member is shown below it.
        case ordnerKopf(letzte: Bool)
        /// A service inside an open folder; `letzte` for the one the frame closes under.
        case mitglied(letzte: Bool, beschriftet: Bool = true)
    }

    /// The caption line and the gap above it, or nothing for a row whose caption is empty: a line that shows
    /// nothing must not widen the gap to the next element.
    public static func beschriftungszeile(_ zeile: Zeile) -> CGFloat {
        switch zeile {
        case .eintrag(beschriftet: false), .mitglied(_, beschriftet: false): 0
        default: bildabstand + beschriftung
        }
    }

    /// The frame's margin a row carries above its content.
    public static func randOben(_ zeile: Zeile) -> CGFloat {
        if case .ordnerKopf = zeile { return ordnerInnenabstand }
        return 0
    }

    /// The frame's margin a row carries below its caption.
    public static func randUnten(_ zeile: Zeile) -> CGFloat {
        switch zeile {
        case .ordnerKopf(letzte: true), .mitglied(letzte: true, _): ordnerInnenabstand
        default: 0
        }
    }

    /// The picture of a row: the tile, the folder's cap or a member's smaller picture.
    public static func bild(_ zeile: Zeile) -> CGFloat {
        switch zeile {
        case .eintrag: kachel
        case .ordnerKopf: kappe
        case .mitglied: RailOrdnerMasse.kachelMac
        }
    }

    /// The whole row: margin, picture, caption (when it shows one), margin.
    public static func hoehe(_ zeile: Zeile) -> CGFloat {
        randOben(zeile) + bild(zeile) + beschriftungszeile(zeile) + randUnten(zeile)
    }

    /// The part of a row, from its top, that counts as its tile for a drop. A service's tile and a member's picture
    /// leave the caption out; a head counts down to its name, so a service held on the name goes into the folder.
    public static func feld(_ zeile: Zeile) -> CGFloat {
        switch zeile {
        case .eintrag, .mitglied: bild(zeile)
        case .ordnerKopf: randOben(zeile) + kappe + bildabstand + beschriftung
        }
    }

    /// The top of every row in the stack.
    public static func oberkanten(_ zeilen: [Zeile]) -> [CGFloat] {
        var oben: CGFloat = 0
        return zeilen.map { zeile in
            defer { oben += hoehe(zeile) + abstand }
            return oben
        }
    }

    /// Where the stack ends: below the last row and its gap.
    public static func ende(_ zeilen: [Zeile]) -> CGFloat {
        zeilen.reduce(0) { $0 + hoehe($1) + abstand }
    }

    /// The row whose pitch holds `y`, and how far below the row's top `y` is. The gap below a row belongs to it.
    /// `nil` above the stack and below its end.
    public static func zeile(bei y: CGFloat, in zeilen: [Zeile]) -> (index: Int, tiefe: CGFloat)? {
        guard y >= 0 else { return nil }
        var oben: CGFloat = 0
        for (index, zeile) in zeilen.enumerated() {
            let naechste = oben + hoehe(zeile) + abstand
            if y < naechste { return (index, y - oben) }
            oben = naechste
        }
        return nil
    }

    /// The frame of an open folder: from its head's top to the lower edge of its last member's row.
    public static func ordnerHoehe(kinder: Int) -> CGFloat {
        let anzahl = max(kinder, 0)
        var zeilen: [Zeile] = [.ordnerKopf(letzte: anzahl == 0)]
        zeilen += (0..<anzahl).map { Zeile.mitglied(letzte: $0 == anzahl - 1) }
        return ende(zeilen) - abstand
    }
}
