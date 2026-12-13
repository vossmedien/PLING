import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private extension CGFloat {
    func clamped(_ untergrenze: CGFloat) -> CGFloat { Swift.max(self, untergrenze) }
}

/// Pattern strips for the disturbance. One point per texel; a layer shows the part it needs.
enum GlitchStoerTextur {
    private struct Schluessel: Hashable { let ton: GlitchKachel.Ton; let muster: GlitchStoerStueck.Muster; let dunkel: Bool }
    private static var ablage: [Schluessel: CGImage] = [:]
    static let breite: CGFloat = 2048
    static let hoehe: CGFloat = 32

    static func bild(_ ton: GlitchKachel.Ton, _ muster: GlitchStoerStueck.Muster, dunkel: Bool) -> CGImage? {
        let schluessel = Schluessel(ton: ton, muster: muster, dunkel: dunkel)
        if let vorhanden = ablage[schluessel] { return vorhanden }
        guard let ctx = CGContext(data: nil, width: Int(breite), height: Int(hoehe), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.setFillColor(GlitchTextur.farbe(.liste, dunkel: dunkel))
        ctx.fill(CGRect(x: 0, y: 0, width: breite, height: hoehe))
        // A 4 × 4 swatch tiled over the strip: the same 2-pt pattern as one rect per texel, without the cost of
        // tens of thousands of fills on the main thread when a burst starts.
        if let fliese = fliese(ton, muster, dunkel: dunkel) {
            ctx.draw(fliese, in: CGRect(x: 0, y: 0, width: breite, height: hoehe), byTiling: true)
        }
        let bild = ctx.makeImage()
        ablage[schluessel] = bild
        return bild
    }

    private struct FliesenSchluessel: Hashable { let ton: GlitchKachel.Ton; let muster: GlitchStoerStueck.Muster; let dunkel: Bool }
    private static var fliesen: [FliesenSchluessel: CGImage] = [:]

    private static func fliese(_ ton: GlitchKachel.Ton, _ muster: GlitchStoerStueck.Muster, dunkel: Bool) -> CGImage? {
        let schluessel = FliesenSchluessel(ton: ton, muster: muster, dunkel: dunkel)
        if let vorhanden = fliesen[schluessel] { return vorhanden }
        let seite = 4
        guard let ctx = CGContext(data: nil, width: seite, height: seite, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let grund = GlitchTextur.farbe(.liste, dunkel: dunkel)
        let farbe = GlitchTextur.farbe(ton, dunkel: dunkel)
        ctx.setFillColor(grund)
        ctx.fill(CGRect(x: 0, y: 0, width: seite, height: seite))
        ctx.setFillColor(farbe)
        if muster == .quer {
            ctx.fill(CGRect(x: 0, y: 0, width: seite, height: 2))
        } else {
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            ctx.fill(CGRect(x: 2, y: 2, width: 2, height: 2))
        }
        let bild = ctx.makeImage()
        fliesen[schluessel] = bild
        return bild
    }
}

/// Draws the pieces of a running disturbance straight onto layers: no SwiftUI update, no layout, no timer.
/// Empty at rest. It never takes part in hit testing.
final class GlitchStoerHost: GlitchPlattformView, GlitchTaktEmpfaenger {
    var orte: Set<GlitchStoerStueck.Ort> = []
    var still = false

    private var schichten: [CALayer] = []
    private lazy var waechter = GlitchFensterWaechter { [weak self] in self?.lebendigkeitGeaendert() }

    let spuren: [GlitchSpur] = []
    var istLebendig: Bool { waechter.lebendig }
    func takt(_ zeit: Double) {}
    /// Layers of the pieces on screen.
    var sichtbareSchichten: [CALayer] { schichten.filter { !$0.isHidden } }
    /// Layers built so far. Zero after setup: the first rift creates them.
    var angelegteSchichten: Int { schichten.count }

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        #else
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        #endif
        let basis: CALayer? = layer
        basis?.masksToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fensterGewechselt(window)
    }
    private var istDunkel: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    private var hinterSheet: Bool { window?.attachedSheet != nil }
    private var obenZone: CGFloat { GlitchVorgaben.randZone }
    private var untenZone: CGFloat { GlitchVorgaben.randZone }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        fensterGewechselt(window)
    }
    private var istDunkel: Bool { traitCollection.userInterfaceStyle == .dark }
    /// True only behind the topmost sheet: a host inside it shares this window and keeps playing.
    private var hinterSheet: Bool {
        guard var oben = window?.rootViewController?.presentedViewController else { return false }
        while let weiter = oben.presentedViewController { oben = weiter }
        return !isDescendant(of: oben.view)
    }
    /// Lists scroll under the safe areas, so only their outermost points stay free of text.
    private var obenZone: CGFloat { min(window?.safeAreaInsets.top ?? 0, GlitchStoerPlaner.randDicke).clamped(GlitchVorgaben.randZone) }
    private var untenZone: CGFloat { min(window?.safeAreaInsets.bottom ?? 0, GlitchStoerPlaner.randDicke).clamped(GlitchVorgaben.randZone) }
    #endif

    private func fensterGewechselt(_ fenster: AnyObject?) {
        let takt = GlitchSystem.shared.takt
        // The end of a running rift no longer reaches a host that left its window.
        if fenster == nil { stoerung([], schritt: nil) }
        waechter.binden(fenster)
        if fenster == nil { takt.abmelden(self) } else { takt.anmelden(self) }
        GlitchSystem.shared.lebendigkeitGeaendert()
    }

    private func lebendigkeitGeaendert() {
        GlitchSystem.shared.lebendigkeitGeaendert()
    }

    private func schicht(_ index: Int) -> CALayer {
        if index < schichten.count { return schichten[index] }
        let neu = CALayer()
        neu.anchorPoint = .zero
        neu.isHidden = true
        neu.contentsScale = 1
        neu.magnificationFilter = .nearest
        neu.minificationFilter = .nearest
        neu.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "contentsRect": NSNull(),
                       "hidden": NSNull(), "backgroundColor": NSNull()]
        let basis: CALayer? = layer
        basis?.addSublayer(neu)
        schichten.append(neu)
        return neu
    }

    func stoerung(_ stuecke: [GlitchStoerStueck], schritt: Int?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var genutzt = 0
        if let schritt, !still, !hinterSheet, bounds.width > 0 {
            let dunkel = istDunkel
            for stueck in stuecke where orte.contains(stueck.ort) {
                guard let versatz = stueck.versatz[schritt % stueck.versatz.count] else { continue }
                setzen(schicht(genutzt), stueck, versatz: versatz, dunkel: dunkel)
                genutzt += 1
            }
        }
        for rest in schichten[min(genutzt, schichten.count)...] where !rest.isHidden { rest.isHidden = true }
    }

    private func setzen(_ schicht: CALayer, _ stueck: GlitchStoerStueck, versatz: CGFloat, dunkel: Bool) {
        var rahmen = stueck.rahmen(in: bounds.size, obenZone: obenZone, untenZone: untenZone)
        rahmen = stueck.istWaagerecht ? rahmen.offsetBy(dx: versatz, dy: 0) : rahmen.offsetBy(dx: 0, dy: versatz)
        schicht.bounds = CGRect(origin: .zero, size: rahmen.size)
        #if os(macOS)
        schicht.position = CGPoint(x: rahmen.minX, y: bounds.height - rahmen.maxY)
        #else
        schicht.position = rahmen.origin
        #endif
        if stueck.muster == .voll {
            schicht.contents = nil
            schicht.backgroundColor = GlitchTextur.farbe(stueck.ton, dunkel: dunkel)
        } else {
            schicht.backgroundColor = nil
            schicht.contents = GlitchStoerTextur.bild(stueck.ton, stueck.muster, dunkel: dunkel)
            schicht.contentsRect = CGRect(x: 0, y: 0, width: min(1, rahmen.width / GlitchStoerTextur.breite),
                                          height: min(1, rahmen.height / GlitchStoerTextur.hoehe))
        }
        schicht.isHidden = false
    }
}

/// SwiftUI bridge of the disturbance host.
struct GlitchStoerEbene: GlitchRepraesentiert {
    let orte: Set<GlitchStoerStueck.Ort>
    let still: Bool

    #if os(macOS)
    func makeNSView(context: Context) -> GlitchStoerHost { GlitchStoerHost(frame: .zero) }
    func updateNSView(_ host: GlitchStoerHost, context: Context) { anpassen(host) }
    #else
    func makeUIView(context: Context) -> GlitchStoerHost { GlitchStoerHost(frame: .zero) }
    func updateUIView(_ host: GlitchStoerHost, context: Context) { anpassen(host) }
    #endif

    private func anpassen(_ host: GlitchStoerHost) {
        host.orte = orte
        host.still = still
    }
}

/// The window's frame: the pieces that tear edges and the outermost bands above and below. They stay thinner than
/// every content inset, and a window with this frame gets its rifts on any screen, also without other effect layers.
struct GlitchRahmenStoerung: View {
    let still: Bool

    var body: some View {
        if !RuhigeDarstellung.shared.istAktiv {
            GlitchStoerEbene(orte: [.links, .rechts, .oben, .unten], still: still)
                .ignoresSafeArea(.container)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The mark of a list row during a rift: thin lines on the row's upper and lower rim, where no text runs.
struct GlitchZeilenStoerung: View {
    let id: String
    var aktiv = false
    @Environment(\.glitchStill) private var still

    var body: some View {
        if let mark = GlitchSystem.shared.zeilenStoerung(fuer: id, aktiv: aktiv, still: still) {
            Canvas(rendersAsynchronously: false) { ctx, groesse in
                let b = groesse.width, h = groesse.height, dx = mark.dx
                switch mark.variante {
                case .kanal:
                    ctx.fill(Path(CGRect(x: dx, y: 0, width: b, height: 3)), with: .color(Theme.cyan))
                    ctx.fill(Path(CGRect(x: -dx, y: h - 3, width: b, height: 3)), with: .color(Theme.magenta))
                case .ausfall:
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: b, height: h)), with: .color(Theme.bgRail))
                    ctx.fill(Path(CGRect(x: 0, y: h - 1, width: b, height: 1)), with: .color(Theme.cyan))
                case .bloecke:
                    var x = abs(dx) * 4
                    var stufe = 0
                    while x < b {
                        let lang = CGFloat(16 + 16 * (stufe % 3))
                        ctx.fill(Path(CGRect(x: x, y: stufe % 2 == 0 ? 0 : h - 4, width: lang, height: 4)),
                                 with: .color(stufe % 2 == 0 ? Theme.lime : Theme.magenta))
                        x += lang + CGFloat(12 + 20 * (stufe % 2))
                        stufe += 1
                    }
                default:
                    ctx.fill(Path(CGRect(x: dx, y: 0, width: b * 0.7, height: 2)), with: .color(Theme.magenta))
                    ctx.fill(Path(CGRect(x: b * 0.3 - dx, y: h - 2, width: b * 0.7, height: 2)), with: .color(Theme.cyan))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
