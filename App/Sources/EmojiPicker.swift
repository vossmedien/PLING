import MNCore
import SwiftUI

/// Emoji picker for the desktop composer. It is the same selection the reaction sheet uses (`EmojiAuswahl`): one
/// catalogue, one search (`EmojiSuche`), the same hits and order, the same skin tones and the same keyboard handling.
/// The iPhone keeps the system keyboard.
struct EmojiPicker: View {
    let onPick: (String) -> Void
    var onClose: () -> Void = {}

    private let initialeSuche: String

    init(initialeSuche: String = "", onPick: @escaping (String) -> Void, onClose: @escaping () -> Void = {}) {
        self.initialeSuche = initialeSuche
        self.onPick = onPick
        self.onClose = onClose
    }

    var body: some View {
        EmojiAuswahl(titel: "Emoji", breite: 320, hoehe: 390, kennung: "emoji",
                     initialeSuche: initialeSuche, onWaehle: onPick, onSchliessen: onClose)
    }
}
