import CoreGraphics
import Foundation
import MNMatrix

/// Where a drag in the rail sits. Pure arithmetic, so the folder gesture has a test without a window.
enum RailAblage {
    /// The stack spacing between two rail rows; one pitch is the row plus this gap (`RailRaster`).
    static var abstand: CGFloat { RailRaster.abstand }
    /// One row: the tile, its caption line and the stack's gap.
    static var zeilenAbstand: CGFloat { Theme.railRowHeight + abstand }
    /// Clearly beside the tile column: a folder child dropped this far out leaves its folder.
    static let aussenAbstand: CGFloat = 30
    /// How long the pointer must rest on the middle third before a tile becomes a folder target.
    static let ordnerVerweildauer = Duration.milliseconds(500)
    /// How long a dragged service must rest on a closed folder before the folder springs open.
    static let aufklappVerweildauer = Duration.milliseconds(600)

    /// What a pointer inside a target tile means: insert before it, fold into a folder, or insert after it.
    /// The outer thirds keep the reorder reachable; only the middle third may create a folder.
    enum Zone: Equatable {
        case davor
        case ordner
        case danach
    }

    /// The row whose tile the pointer is on. `nil` in the caption, in the gap between rows, below the
    /// last row and above the stack — exactly the places where a drop reorders instead of folding.
    static func kachelIndex(y: CGFloat, zeilen: Int) -> Int? {
        guard zeilen > 0, y >= 0 else { return nil }
        let index = Int(y / zeilenAbstand)
        guard index >= 0, index < zeilen else { return nil }
        let imFeld = y - CGFloat(index) * zeilenAbstand
        return imFeld <= Theme.tileSize ? index : nil
    }

    /// The thirds of one target tile. A drop in the top or bottom third reorders with a visible insertion
    /// line; only the middle third, held for `ordnerVerweildauer`, folds both services into a folder.
    static func zone(y: CGFloat, zeilen: Int) -> Zone? {
        guard let index = kachelIndex(y: y, zeilen: zeilen) else { return nil }
        let imFeld = y - CGFloat(index) * zeilenAbstand
        let drittel = Theme.tileSize / 3
        if imFeld < drittel { return .davor }
        if imFeld > 2 * drittel { return .danach }
        return .ordner
    }

    /// A folder child stays in its folder inside the stack's rows; only below the last row, above the stack or
    /// clearly beside the tile column does a drop leave the folder. Caption and the 10 pt sibling gap keep it.
    static func verlaesstOrdner(y: CGFloat, breite: CGFloat, zeilen: Int) -> Bool {
        verlaesstOrdner(y: y, breite: breite, ende: CGFloat(zeilen) * zeilenAbstand)
    }

    /// The same for a stack that ends at `ende`, whatever its rows are.
    static func verlaesstOrdner(y: CGFloat, breite: CGFloat, ende: CGFloat) -> Bool {
        if abs(breite) > aussenAbstand { return true }
        guard ende > 0 else { return true }
        return y < 0 || y >= ende
    }

    // MARK: - Drop target over the whole pitch (#43)

    /// The part of one row's pitch the pointer is in. The caption and the gap below a tile belong to that row, so
    /// no strip between two tiles is without a target: the line the user sees is the place the drop takes.
    enum Bereich: Equatable {
        case oben
        case mitte
        case unten
        case darunter
    }

    struct Stelle: Equatable {
        let zeile: Int
        let bereich: Bereich
        /// The upper half of the tile; it splits a row that only takes a line. Never set below the tile.
        let obereHaelfte: Bool
    }

    /// The place in a stack of `zeilen` service rows.
    static func stelle(y: CGFloat, zeilen: Int) -> Stelle? {
        stelle(y: y, zeilen: [Art](repeating: .dienst(), count: max(zeilen, 0)))
    }

    /// The place in the rail as it is drawn. The rows inside an open folder are lower than a service's (`RailRaster`),
    /// so the row comes from the rows' own heights. The thirds and the upper half are those of the row's field: a
    /// service's tile, a member's picture, a head down to its name.
    static func stelle(y: CGFloat, zeilen: [Art]) -> Stelle? {
        let raster = raster(zeilen)
        guard let (zeile, imFeld) = RailRaster.zeile(bei: y, in: raster) else { return nil }
        let feld = RailRaster.feld(raster[zeile])
        let drittel = feld / 3
        let bereich: Bereich = imFeld > feld ? .darunter
            : imFeld < drittel ? .oben : imFeld > 2 * drittel ? .unten : .mitte
        return Stelle(zeile: zeile, bereich: bereich, obereHaelfte: imFeld < feld / 2)
    }

    /// What every row is in the raster: an open folder's head, its members and the one the frame closes under. A
    /// service without a caption ends with its picture.
    static func raster(_ zeilen: [Art]) -> [RailRaster.Zeile] {
        zeilen.enumerated().map { index, art -> RailRaster.Zeile in
            // The folder of the row below, when that row is a member.
            var folgt: UUID?
            if index + 1 < zeilen.count, case .kind(let naechster, _, _) = zeilen[index + 1] { folgt = naechster }
            switch art {
            case .dienst(let beschriftet): return .eintrag(beschriftet: beschriftet)
            case .ordner(_, offen: false): return .eintrag(beschriftet: true)
            case .ordner(let id, offen: true): return .ordnerKopf(letzte: folgt != id)
            case .kind(let id, _, let beschriftet): return .mitglied(letzte: folgt != id, beschriftet: beschriftet)
            }
        }
    }

    /// The top of every row in the stack.
    static func oberkanten(_ zeilen: [Art]) -> [CGFloat] { RailRaster.oberkanten(raster(zeilen)) }

    /// The rows the rail draws right now. The lab reads them to aim at a row; nothing else does.
    @MainActor static var laborZeilen: [Art] = []

    /// The top of row `index` among the rows the rail draws; one service pitch per row where the rail drew none.
    @MainActor static func laborOberkante(_ index: Int, in zeilen: [Art]? = nil) -> CGFloat {
        let oben = oberkanten(zeilen ?? laborZeilen)
        return index >= 0 && index < oben.count ? oben[index] : CGFloat(index) * zeilenAbstand
    }

    /// What the drop logic knows of a rendered row.
    enum Art: Equatable {
        /// A service outside every folder; `beschriftet` while its caption line shows a name.
        case dienst(beschriftet: Bool = true)
        /// A folder's head; `offen` when its members are shown below it. Its name is always its caption.
        case ordner(UUID, offen: Bool)
        /// The member at `index` of an open folder.
        case kind(UUID, index: Int, beschriftet: Bool = true)
    }

    /// The dragged tile and the row it came from.
    enum Quelle: Equatable {
        /// A service; `ordner` is its folder when it is a member.
        case dienst(zeile: Int, ordner: UUID?)
        case ordner(zeile: Int)
    }

    /// The drop the rail shows and then performs: shown = done.
    enum Ziel: Equatable {
        /// A top-level place, drawn as a line at the row's upper or lower edge.
        case linie(zeile: Int, unten: Bool)
        /// Into a folder before its member `index` (its count appends), drawn as a line at the row's edge.
        case einfuegen(ordner: UUID, index: Int, zeile: Int, unten: Bool)
        /// An existing folder takes the service at its end; `zeile` is the highlighted folder head.
        case ordner(zeile: Int)
        /// Two services may become a new folder after the dwell. Until then the line at the row's edge shows
        /// where a release lands.
        case falten(zeile: Int, unten: Bool)
    }

    /// The target for a pointer at `y`. `bisher` is the last shown target: a quick touch of a service's middle
    /// keeps the line the pointer came from, so the drop lands where the user last saw the line.
    static func ziel(y: CGFloat, zeilen: [Art], quelle: Quelle, bisher: Ziel? = nil) -> Ziel? {
        guard let stelle = stelle(y: y, zeilen: zeilen) else { return nil }
        let index = stelle.zeile
        switch quelle {
        case .ordner(let zeile):
            guard index != zeile else { return nil }
            return ordnerZiel(stelle, zeilen: zeilen)
        case .dienst(let zeile, let eigener):
            guard index != zeile else { return nil }
            return dienstZiel(stelle, zeilen: zeilen, eigener: eigener, bisher: bisher)
        }
    }

    /// A service over another row. Services reorder or fold. A folder head takes the service on the lower two
    /// thirds of its field (a closed folder's tile, an open head down to its name); its top third is the line before
    /// it, and below the field an open head inserts before its first member while a closed one shows the line after it. A member row of an open folder always shows a
    /// line: its upper half inserts before it, the rest of its pitch after it, for a service from outside and for a
    /// sibling alike. A member over its own head becomes the first member, so it never leaves its folder inside
    /// the folder's rows.
    private static func dienstZiel(_ stelle: Stelle, zeilen: [Art], eigener: UUID?, bisher: Ziel?) -> Ziel? {
        let index = stelle.zeile
        let davor = stelle.obereHaelfte
        switch (zeilen[index], stelle.bereich) {
        case (.kind(let id, let position, _), _):
            return .einfuegen(ordner: id, index: davor ? position : position + 1, zeile: index, unten: !davor)
        case (.ordner(let id, _), _) where id == eigener:
            return .einfuegen(ordner: id, index: 0, zeile: index, unten: true)
        case (.ordner, .oben):
            return .linie(zeile: index, unten: false)
        case (.ordner(let id, let offen), .darunter):
            // Below an open head is the place before its first member; below a closed one the place after it.
            return offen ? .einfuegen(ordner: id, index: 0, zeile: index, unten: true) : .linie(zeile: index, unten: true)
        case (.ordner, _):
            return .ordner(zeile: index)
        case (.dienst, .oben):
            return .linie(zeile: index, unten: false)
        case (.dienst, .mitte):
            return .falten(zeile: index, unten: letzteKante(an: index, bisher: bisher) ?? !stelle.obereHaelfte)
        case (.dienst, _):
            return .linie(zeile: index, unten: true)
        }
    }

    /// The edge of `zeile` the last shown line marked. The lower edge of the row above and the upper edge of the
    /// row below are the same place, so they count for this row as well.
    private static func letzteKante(an zeile: Int, bisher: Ziel?) -> Bool? {
        switch bisher {
        case .linie(let z, let unten), .falten(let z, let unten):
            if z == zeile { return unten }
            if z == zeile - 1, unten { return false }
            if z == zeile + 1, !unten { return true }
            return nil
        default:
            return nil
        }
    }

    /// A dragged folder never enters another one: it lands before a row or after a whole folder block.
    private static func ordnerZiel(_ stelle: Stelle, zeilen: [Art]) -> Ziel? {
        let index = stelle.zeile
        switch zeilen[index] {
        case .dienst:
            return .linie(zeile: index, unten: !stelle.obereHaelfte)
        case .ordner:
            if stelle.obereHaelfte { return .linie(zeile: index, unten: false) }
            return .linie(zeile: blockEnde(von: index, in: zeilen), unten: true)
        case .kind:
            return .linie(zeile: blockEnde(von: index, in: zeilen), unten: true)
        }
    }

    /// The last row of a folder block: its head when closed, its last shown member when open.
    static func blockEnde(von zeile: Int, in zeilen: [Art]) -> Int {
        let id: UUID
        switch zeilen[zeile] {
        case .ordner(let ordner, _), .kind(let ordner, _, _): id = ordner
        case .dienst: return zeile
        }
        var ende = zeile
        while ende + 1 < zeilen.count, case .kind(let naechster, _, _) = zeilen[ende + 1], naechster == id { ende += 1 }
        return ende
    }
}
