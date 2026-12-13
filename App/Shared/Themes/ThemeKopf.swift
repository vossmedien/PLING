import SwiftUI

extension View {
    /// Content of a header bar that `GlitchKopfband` paints in the theme's own color (`Theme.kopf`). On an own color
    /// the content resolves its tokens in the dark appearance, so text and icons stay light on the green in both modes
    /// (`GlitchKontrast.kopfPaare` proves it). Goes before the band's `.background`, which keeps the real appearance.
    func themeKopfInhalt() -> some View { modifier(ThemeKopfInhalt()) }

    /// The iPhone navigation bar in the theme's header color. Themes without one keep the system bar.
    @ViewBuilder func themeNavigationKopf() -> some View {
        #if os(iOS)
        let eigen = ThemeStand.shared.theme.kopf != nil
        toolbarBackground(eigen ? AnyShapeStyle(Theme.kopf) : AnyShapeStyle(.bar), for: .navigationBar)
            .toolbarBackground(eigen ? .visible : .automatic, for: .navigationBar)
            .toolbarColorScheme(eigen ? .dark : nil, for: .navigationBar)
        #else
        self
        #endif
    }
}

private struct ThemeKopfInhalt: ViewModifier {
    @Environment(\.colorScheme) private var schema

    func body(content: Content) -> some View {
        // The value changes, never the view: a branch here would reset the header's state on every theme switch.
        content.environment(\.colorScheme, ThemeStand.shared.theme.kopf != nil ? .dark : schema)
    }
}

/// A quiet dot pattern on the chat ground for themes that carry one; empty otherwise. It lies behind the bubbles,
/// takes no touches and is not read by VoiceOver. Fixed 22 pt grid, so scrolling does not redraw it.
struct ThemeChatMuster: View {
    var body: some View {
        if let farbe = ThemeStand.shared.farben.chatMuster {
            Canvas(rendersAsynchronously: true) { ctx, groesse in
                var punkte = Path()
                let raster: CGFloat = 22
                var y: CGFloat = raster / 2
                var zeile = 0
                while y < groesse.height {
                    // Every other row is shifted by half a step: a calm diagonal rhythm instead of a hard grid.
                    var x: CGFloat = zeile.isMultiple(of: 2) ? raster / 2 : raster
                    while x < groesse.width {
                        punkte.addEllipse(in: CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6))
                        x += raster
                    }
                    y += raster
                    zeile += 1
                }
                ctx.fill(punkte, with: .color(farbe))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
