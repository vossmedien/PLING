import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
typealias GlitchPlattformView = NSView
#else
import UIKit
typealias GlitchPlattformView = UIView
#endif

/// Pre-rendered tile textures. One image per layer; a mass never costs more than a few layers.
enum GlitchTextur {
    private struct Schluessel: Hashable { let masse: GlitchMasse; let gruppe: Int; let dunkel: Bool }
    private static var ablage: [Schluessel: CGImage] = [:]

    static func bild(_ masse: GlitchMasse, gruppe: Int, dunkel: Bool) -> CGImage? {
        let schluessel = Schluessel(masse: masse, gruppe: gruppe, dunkel: dunkel)
        if let vorhanden = ablage[schluessel] { return vorhanden }
        let bild = zeichnen(masse.gruppen()[gruppe], groesse: masse.groesse, dunkel: dunkel)
        ablage[schluessel] = bild
        return bild
    }

    private static func farbe(_ wert: GlitchFarbwert, _ dunkel: Bool) -> CGColor {
        let hex = dunkel ? wert.dunkel : wert.hell
        return CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func farbe(_ ton: GlitchKachel.Ton, dunkel: Bool) -> CGColor {
        switch ton {
        case .cyan: farbe(GlitchPalette.cyan, dunkel)
        case .magenta: farbe(GlitchPalette.magenta, dunkel)
        case .lime: farbe(GlitchPalette.lime, dunkel)
        case .weiss: farbe(GlitchPalette.text, dunkel)
        case .dunkel: farbe(GlitchPalette.linie, dunkel)
        case .liste: farbe(GlitchPalette.liste, dunkel)
        case .flaeche: farbe(GlitchPalette.flaeche, dunkel)
        }
    }

    /// One texel per point, shown with nearest-neighbor scaling: crisp and small.
    private static func zeichnen(_ kacheln: [GlitchKachel], groesse: CGSize, dunkel: Bool) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(groesse.width), height: Int(groesse.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: groesse.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(false)
        let hintergrund = farbe(GlitchPalette.grund, dunkel)
        for kachel in kacheln {
            let a = farbe(kachel.ton, dunkel: dunkel)
            let r = kachel.rahmen
            switch kachel.muster {
            case .voll:
                ctx.setFillColor(a)
                ctx.fill(r)
            case .karo:
                raster(ctx, r, schritt: 2) { x, y in x % 2 == y % 2 ? hintergrund : a }
            case .quer:
                raster(ctx, r, schritt: 2) { _, y in y % 2 == 0 ? hintergrund : a }
            case .laengs:
                raster(ctx, r, schritt: 2) { x, _ in x % 2 == 0 ? a : hintergrund }
            }
        }
        return ctx.makeImage()
    }

    private static func raster(_ ctx: CGContext, _ r: CGRect, schritt: CGFloat, farbe: (Int, Int) -> CGColor) {
        let spalten = Int(r.width / schritt), zeilen = Int(r.height / schritt)
        for x in 0 ..< spalten {
            for y in 0 ..< zeilen {
                ctx.setFillColor(farbe(x, y))
                ctx.fill(CGRect(x: r.minX + CGFloat(x) * schritt, y: r.minY + CGFloat(y) * schritt, width: schritt, height: schritt))
            }
        }
    }
}

/// One Core Animation layer of a continuous effect.
struct GlitchEbene {
    var bild: CGImage?
    var farbe: CGColor?
    /// In top-left coordinates of the host.
    var rahmen: CGRect
    var ausschnitt = CGRect(x: 0, y: 0, width: 1, height: 1)
    var spur: GlitchSpur?
    var grundVersatz: CGFloat = 0
    var alpha: Float = 1
}

/// Tells whether the window of a host is really on screen and active.
final class GlitchFensterWaechter {
    /// The lab measures a window that must not take the focus: it counts as active, but hidden still means hidden.
    /// Everything else leaves this off.
    static var aktivUnterstellen = false

    private(set) var lebendig = false
    private var beobachter: [NSObjectProtocol] = []
    private let geaendert: () -> Void
    private weak var fenster: AnyObject?

    init(geaendert: @escaping () -> Void) { self.geaendert = geaendert }

    func binden(_ neu: AnyObject?) {
        beobachter.forEach(NotificationCenter.default.removeObserver)
        beobachter = []
        fenster = neu
        if neu != nil { beobachten() }
        pruefen()
    }

    /// `erzwungen` sets the state directly, for messages that arrive before the system reports the new state.
    private func nimmWahr(_ name: Notification.Name, _ objekt: AnyObject? = nil, erzwungen: Bool? = nil) {
        beobachter.append(NotificationCenter.default.addObserver(forName: name, object: objekt, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let erzwungen { self?.setzen(erzwungen) } else { self?.pruefen() }
            }
        })
    }

    private func beobachten() {
        #if os(macOS)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            nimmWahr(name, fenster)
        }
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification, NSApplication.didBecomeActiveNotification,
                     NSApplication.didResignActiveNotification] {
            nimmWahr(name)
        }
        #else
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.willEnterForegroundNotification, UIScene.didActivateNotification] {
            nimmWahr(name)
        }
        for name in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
            nimmWahr(name, erzwungen: false)
        }
        #endif
    }

    func pruefen() { setzen(berechnen()) }

    private func setzen(_ neu: Bool) {
        if neu != lebendig {
            lebendig = neu
            geaendert()
        }
    }

    private func berechnen() -> Bool {
        #if os(macOS)
        guard let fenster = fenster as? NSWindow else { return false }
        let aktiv = Self.aktivUnterstellen || (NSApp.isActive && (fenster.isMainWindow || fenster.isKeyWindow))
        // An open sheet takes the input, so the window behind it counts as inactive.
        return aktiv && fenster.attachedSheet == nil && !NSApp.isHidden && fenster.isVisible && !fenster.isMiniaturized
            && fenster.occlusionState.contains(.visible)
        #else
        guard let fenster = fenster as? UIWindow else { return false }
        return fenster.windowScene?.activationState == .foregroundActive && UIApplication.shared.applicationState == .active
        #endif
    }
}

/// Plain view hosting the layers of one effect. It never takes part in hit testing.
final class GlitchEbenenHost: GlitchPlattformView, GlitchTaktEmpfaenger {
    var erzeuger: (Bool) -> [GlitchEbene] = { _ in [] }
    var beschneiden = false
    /// Extra offset per layer during a rift.
    var rissVersaetze: [CGFloat] = [] { didSet { if rissVersaetze != oldValue { anwenden(GlitchSystem.shared.takt.jetzt) } } }
    /// Layers that drop out during a rift.
    var rissAusfaelle: Set<Int> = [] { didSet { if rissAusfaelle != oldValue { anwenden(GlitchSystem.shared.takt.jetzt) } } }

    private var ebenen: [(inhalt: GlitchEbene, schicht: CALayer)] = []
    private var dunkel = true
    private var erzeugtFuer: CGSize = .zero
    private var letzteIndizes: [Int] = []
    private lazy var waechter = GlitchFensterWaechter { [weak self] in self?.lebendigkeitGeaendert() }

    private(set) var spuren: [GlitchSpur] = []
    var istLebendig: Bool { waechter.lebendig }

    private var basis: CALayer? { layer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        einrichten()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func einrichten() {
        #if os(macOS)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        #else
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (host: GlitchEbenenHost, _) in host.aufbauen() }
        #endif
    }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fensterGewechselt(window)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        aufbauen()
    }
    override func layout() {
        super.layout()
        if bounds.size != erzeugtFuer { aufbauen() }
    }
    private var istDunkel: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        fensterGewechselt(window)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != erzeugtFuer { aufbauen() }
    }
    private var istDunkel: Bool { traitCollection.userInterfaceStyle == .dark }
    #endif

    private func fensterGewechselt(_ fenster: AnyObject?) {
        let takt = GlitchSystem.shared.takt
        waechter.binden(fenster)
        if fenster == nil { takt.abmelden(self) } else { takt.anmelden(self) }
        GlitchSystem.shared.lebendigkeitGeaendert()
        if fenster != nil { aufbauen() }
    }

    private func lebendigkeitGeaendert() {
        if istLebendig { anwenden(GlitchSystem.shared.takt.jetzt) }
        GlitchSystem.shared.lebendigkeitGeaendert()
    }

    /// Creates the layers. Runs once per size and appearance, never per frame.
    func aufbauen() {
        guard let basis, bounds.width > 0, bounds.height > 0 else { return }
        dunkel = istDunkel
        erzeugtFuer = bounds.size
        ebenen.forEach { $0.schicht.removeFromSuperlayer() }
        basis.masksToBounds = beschneiden
        let neu = erzeuger(dunkel)
        ebenen = neu.map { ebene in
            let schicht = CALayer()
            schicht.contents = ebene.bild
            schicht.backgroundColor = ebene.farbe
            schicht.contentsRect = ebene.ausschnitt
            schicht.contentsScale = 1
            schicht.magnificationFilter = .nearest
            schicht.minificationFilter = .nearest
            schicht.anchorPoint = .zero
            schicht.bounds = CGRect(origin: .zero, size: ebene.rahmen.size)
            schicht.opacity = ebene.alpha
            schicht.isOpaque = false
            schicht.actions = ["position": NSNull(), "transform": NSNull(), "opacity": NSNull(), "contents": NSNull(), "bounds": NSNull()]
            #if os(macOS)
            schicht.position = CGPoint(x: ebene.rahmen.minX, y: bounds.height - ebene.rahmen.maxY)
            #else
            schicht.position = ebene.rahmen.origin
            #endif
            basis.addSublayer(schicht)
            return (ebene, schicht)
        }
        var gefunden: [GlitchSpur] = []
        for spur in neu.compactMap(\.spur) where !gefunden.contains(spur) { gefunden.append(spur) }
        spuren = gefunden
        letzteIndizes = []
        anwenden(GlitchSystem.shared.takt.jetzt)
        GlitchSystem.shared.takt.neuPlanen()
    }

    func takt(_ zeit: Double) {
        let indizes = spuren.map { $0.index(bei: zeit) }
        guard indizes != letzteIndizes else { return }
        letzteIndizes = indizes
        anwenden(zeit)
    }

    private func anwenden(_ zeit: Double) {
        guard !ebenen.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, ebene) in ebenen.enumerated() {
            let zustand = ebene.inhalt.spur?.zustand(bei: zeit) ?? GlitchSchritt()
            let riss = index < rissVersaetze.count ? rissVersaetze[index] : 0
            let dx = ebene.inhalt.grundVersatz + zustand.dx + riss
            #if os(macOS)
            let dy = -zustand.dy
            #else
            let dy = zustand.dy
            #endif
            ebene.schicht.setAffineTransform(CGAffineTransform(translationX: dx, y: dy))
            ebene.schicht.opacity = rissAusfaelle.contains(index) ? 0 : ebene.inhalt.alpha * Float(zustand.alpha)
        }
        CATransaction.commit()
    }
}

#if os(macOS)
typealias GlitchRepraesentiert = NSViewRepresentable
#else
typealias GlitchRepraesentiert = UIViewRepresentable
#endif

/// SwiftUI bridge of a layer host. Reading `riss` in the parent's body is the only SwiftUI work of a continuous effect.
struct GlitchEbenenView: GlitchRepraesentiert {
    let schluessel: AnyHashable
    var beschneiden = false
    var rissVersaetze: [CGFloat] = []
    var rissAusfaelle: Set<Int> = []
    let erzeuger: (Bool) -> [GlitchEbene]

    final class Merker { var schluessel: AnyHashable? }

    func makeCoordinator() -> Merker { Merker() }

    private func anpassen(_ host: GlitchEbenenHost, _ merker: Merker) {
        host.erzeuger = erzeuger
        host.beschneiden = beschneiden
        if merker.schluessel != schluessel {
            merker.schluessel = schluessel
            host.aufbauen()
        }
        host.rissVersaetze = rissVersaetze
        host.rissAusfaelle = rissAusfaelle
    }

    #if os(macOS)
    func makeNSView(context: Context) -> GlitchEbenenHost { GlitchEbenenHost(frame: .zero) }
    func updateNSView(_ host: GlitchEbenenHost, context: Context) { anpassen(host, context.coordinator) }
    #else
    func makeUIView(context: Context) -> GlitchEbenenHost { GlitchEbenenHost(frame: .zero) }
    func updateUIView(_ host: GlitchEbenenHost, context: Context) { anpassen(host, context.coordinator) }
    #endif
}

/// A tile mass. Place it as overlay or background; it takes no clicks and no layout beyond its own frame.
/// `spalten` shows only that horizontal part of the mass. Drift and rift stay inside it, because the host clips.
struct GlitchKachelebene: View {
    let masse: GlitchMasse
    var spalten: Range<CGFloat>?
    @Environment(\.glitchStill) private var still
    private var ruhig: Bool { RuhigeDarstellung.shared.istAktiv }

    init(_ masse: GlitchMasse, spalten: Range<CGFloat>? = nil) {
        self.masse = masse
        self.spalten = spalten
    }

    private var bereich: Range<CGFloat> { spalten ?? 0 ..< masse.groesse.width }

    var body: some View {
        if !ruhig {
            // Reading the level keeps the step widths in line with the setting. The density of the masses stays the
            // design's density, so their declared areas and the photosensitivity limits hold on every level.
            let stand = GlitchStaerkeStand.shared
            let spuren = masse.spuren(staerke: stand.staerke)
            let system = GlitchSystem.shared
            GlitchEbenenView(schluessel: [AnyHashable(masse), AnyHashable(bereich), AnyHashable(stand.stufe)],
                             beschneiden: spalten != nil || masse == .kante || masse == .rauschen,
                             rissVersaetze: (0 ..< spuren.count).map { index in
                                 let reissen = system.rissKopfVersatz(still: still) * (index % 2 == 0 ? 1 : -1)
                                 return system.rissVersatz(fuer: "ebene.\(masse).\(index)", anteil: 0.5, still: still) + reissen
                             }) { dunkel in
                let groesse = masse.groesse
                return spuren.enumerated().map { index, spur in
                    GlitchEbene(bild: GlitchTextur.bild(masse, gruppe: index, dunkel: dunkel),
                                rahmen: CGRect(origin: CGPoint(x: -bereich.lowerBound, y: 0), size: groesse), spur: spur)
                }
            }
            .frame(width: bereich.upperBound - bereich.lowerBound, height: masse == .kante ? nil : masse.groesse.height)
            .frame(maxHeight: masse == .kante ? .infinity : nil, alignment: .top)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
}

/// „Wird entschlüsselt“ noise; only the tiles blink, the label stays still.
struct GlitchRauschen: View {
    var body: some View { GlitchKachelebene(.rauschen) }
}

/// The slow sweep, the only continuous animation. It runs in the render server at a low rate and stops with its window.
struct GlitchLichtband: View {
    var body: some View {
        if !RuhigeDarstellung.shared.istAktiv { GlitchLichtbandEbene() }
    }
}

private struct GlitchLichtbandEbene: GlitchRepraesentiert {
    #if os(macOS)
    func makeNSView(context: Context) -> GlitchLichtbandHost { GlitchLichtbandHost(frame: .zero) }
    func updateNSView(_ host: GlitchLichtbandHost, context: Context) {}
    #else
    func makeUIView(context: Context) -> GlitchLichtbandHost { GlitchLichtbandHost(frame: .zero) }
    func updateUIView(_ host: GlitchLichtbandHost, context: Context) {}
    #endif
}

final class GlitchLichtbandHost: GlitchPlattformView, GlitchTaktEmpfaenger {
    private let band = CAGradientLayer()
    private lazy var waechter = GlitchFensterWaechter { [weak self] in self?.lebendigkeitGeaendert() }
    private var animiertFuerHoehe: CGFloat = 0

    let spuren: [GlitchSpur] = []
    var istLebendig: Bool { waechter.lebendig }
    /// True while the animation is attached.
    var laeuft: Bool { band.animation(forKey: "lichtband") != nil }

    func takt(_ zeit: Double) {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        #else
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        #endif
        let basis: CALayer? = layer
        basis?.addSublayer(band)
        basis?.masksToBounds = true
        band.isHidden = true
        band.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "colors": NSNull()]
        #if os(iOS)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (host: GlitchLichtbandHost, _) in host.anpassen() }
        #endif
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fensterGewechselt(window)
    }
    override func layout() {
        super.layout()
        anpassen()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        anpassen()
    }
    private var istDunkel: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        fensterGewechselt(window)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        anpassen()
    }
    private var istDunkel: Bool { traitCollection.userInterfaceStyle == .dark }
    #endif

    private func fensterGewechselt(_ fenster: AnyObject?) {
        waechter.binden(fenster)
        if fenster == nil { GlitchSystem.shared.takt.abmelden(self) } else { GlitchSystem.shared.takt.anmelden(self) }
        GlitchSystem.shared.lebendigkeitGeaendert()
    }

    private func lebendigkeitGeaendert() {
        anpassen()
        GlitchSystem.shared.lebendigkeitGeaendert()
    }

    private func anpassen() {
        let hoehe = GlitchVorgaben.lichtbandHoehe
        band.anchorPoint = .zero
        band.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: hoehe)
        let hex = istDunkel ? GlitchPalette.cyan.dunkel : GlitchPalette.cyan.hell
        let cyan = CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
                           alpha: GlitchVorgaben.lichtbandAlpha)
        band.colors = [cyan.copy(alpha: 0)!, cyan, cyan.copy(alpha: 0)!]
        guard istLebendig, !RuhigeDarstellung.shared.istAktiv, bounds.height > 0 else {
            band.removeAnimation(forKey: "lichtband")
            band.isHidden = true
            animiertFuerHoehe = 0
            return
        }
        guard animiertFuerHoehe != bounds.height else { return }
        animiertFuerHoehe = bounds.height
        band.isHidden = false
        let animation = CABasicAnimation(keyPath: "position.y")
        animation.fromValue = -hoehe
        animation.toValue = bounds.height
        animation.duration = GlitchVorgaben.lichtbandPeriode
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        let rate = GlitchVorgaben.lichtbandBilderProSekunde
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        band.add(animation, forKey: "lichtband")
    }
}
