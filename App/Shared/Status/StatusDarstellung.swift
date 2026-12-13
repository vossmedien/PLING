import MNMatrix
import SwiftUI

/// Ring, play mark and duration of a status story, the same on Mac and iPhone.
enum StatusDarstellung {
    static func ring(unseen: Int, isSelected: Bool = false) -> Color {
        if isSelected { return Theme.cyan }
        return unseen > 0 ? Theme.cyan : Theme.textSecondary.opacity(0.45)
    }

    /// "0:42"; nil when the event names no duration.
    static func dauer(_ sekunden: Double?) -> String? { StatusStoryState.dauer(sekunden) }

    static func kopf(unseen: Int) -> String { StatusStoryState.kopf(unseen: unseen) }
}
