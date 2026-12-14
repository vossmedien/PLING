import AppKit
import SwiftUI

/// Public open-source build: opens GitHub Releases instead of a private Sparkle feed.
@MainActor
final class Aktualisierung {
    static let shared = Aktualisierung()
    private init() {}
}

struct NachUpdatesSuchen: View {
    var body: some View {
        Button("Nach Updates suchen …") {
            if let url = URL(string: "https://github.com/vossmedien/PLING/releases/latest") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
