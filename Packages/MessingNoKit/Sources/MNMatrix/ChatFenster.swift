import Foundation

/// The window a chat keeps for its next visit: the newest rows, without the read marker.
///
/// The marker belongs to one open: the unread count of the next open decides where it goes, and a remembered
/// divider would flicker above rows that no longer carry it. Rows and drawn rows are filtered in the same place,
/// so the two windows of a chat stay congruent.
public enum ChatFenster {
    public static let grenze = 60

    public static func rest(_ rows: [TimelineRow], grenze: Int = grenze) -> [TimelineRow] {
        Array(ohneMarke(rows).suffix(grenze))
    }

    public static func rest(_ zeilen: [ChatZeile], grenze: Int = grenze) -> [ChatZeile] {
        Array(ohneMarke(zeilen).suffix(grenze))
    }

    private static func ohneMarke(_ rows: [TimelineRow]) -> [TimelineRow] {
        rows.filter { row in
            if case .readMarker = row { return false }
            return true
        }
    }

    private static func ohneMarke(_ zeilen: [ChatZeile]) -> [ChatZeile] {
        zeilen.filter { zeile in
            if case .readMarker = zeile.row { return false }
            return true
        }
    }
}
