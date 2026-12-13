import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// Outermost modifier of a window root: the glass backdrop and the system's „Transparenz reduzieren“.
    func themeWurzel() -> some View { modifier(ThemeWurzel()) }

    /// A navigation stack paints an opaque ground above the backdrop. Goes on the content inside the stack; the color
    /// changes instead of the view, because a branch here would discard scroll position and draft on every switch.
    @ViewBuilder func glassNavigation() -> some View {
        #if os(iOS)
        containerBackground(ThemeStand.shared.glassAktiv ? Color.clear : Color(uiColor: .systemBackground), for: .navigation)
        #else
        self
        #endif
    }
}

private struct ThemeWurzel: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var transparenzReduziert

    func body(content: Content) -> some View {
        content
            // A theme with the system font replaces the monospaced writing of every view below, without touching the
            // call sites; nil leaves each view's own design. Plingy resets it to keep its pixel style.
            .fontDesign(ThemeStand.shared.theme.systemSchrift ? .default : nil)
            .background {
                if ThemeStand.shared.glassAktiv { GlassRueckwand().ignoresSafeArea() }
            }
            .onAppear { ThemeStand.shared.transparenzGeaendert(reduziert: transparenzReduziert) }
            .onChange(of: transparenzReduziert) { _, neu in ThemeStand.shared.transparenzGeaendert(reduziert: neu) }
    }
}

#if os(macOS)
/// The blurred desktop behind the window. The translucent tokens lie on top of it.
struct GlassRueckwand: NSViewRepresentable {
    /// The lab overrides it to compare materials; a window capture cannot show them.
    static var material = NSVisualEffectView.Material.sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let ansicht = NSVisualEffectView()
        ansicht.material = Self.material
        ansicht.blendingMode = .behindWindow
        ansicht.state = .active
        return ansicht
    }

    func updateNSView(_ ansicht: NSVisualEffectView, context: Context) {}
}
#else
/// Nothing lies behind an iPhone app, so the theme's own accents take the place of the desktop.
private struct GlassRueckwand: View {
    var body: some View {
        ZStack {
            Color.dynamisch(ThemeStand.shared.theme.farben.grund)
            GeometryReader { flaeche in
                let weite = max(flaeche.size.width, flaeche.size.height)
                RadialGradient(colors: [Theme.cyan, .clear], center: UnitPoint(x: 0.15, y: 0.1), startRadius: 0, endRadius: weite * 0.6)
                RadialGradient(colors: [Theme.magenta, .clear], center: UnitPoint(x: 0.9, y: 0.75), startRadius: 0, endRadius: weite * 0.55)
            }
        }
    }
}
#endif
