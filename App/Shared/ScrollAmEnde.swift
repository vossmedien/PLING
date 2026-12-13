import MNCore
import SwiftUI

extension ChatFolgen.Lage {
    /// Reads a scroll geometry: offset, content height and the part below the really visible area, which already
    /// excludes the composer, the keyboard and other insets.
    init(_ geometrie: ScrollGeometry) {
        self.init(versatz: geometrie.contentOffset.y, inhalt: geometrie.contentSize.height,
                  unten: geometrie.contentSize.height - geometrie.visibleRect.maxY)
    }
}
