import QuartzCore
import SwiftUI

/// What the rest loop shows: the two rest stills at one width, colour set and display scale.
struct PlingRuheBilder: Equatable {
    var breite: CGFloat
    var dunkel: Bool
    var skala: CGFloat

    /// The stills A and B as bitmaps, drawn by the same `PlingRaster` as every other frame of the mark.
    @MainActor func zeichnen() -> [CGImage] {
        [PlingAblauf.ruhe(schritt: 0), PlingAblauf.ruhe(schritt: 1)].compactMap(zeichnen)
    }

    /// One frame as a bitmap, drawn by the same `PlingRaster`.
    @MainActor func zeichnen(_ rahmen: PlingRahmen) -> CGImage? {
        let renderer = ImageRenderer(content: PlingRaster(rahmen: rahmen, breite: breite, farbsatz: dunkel ? .dunkel : .hell)
            .environment(\.displayScale, skala))
        renderer.scale = skala
        return renderer.cgImage
    }
}

/// The mark's rest loop as a Core Animation keyframe animation of a layer's contents: the render server swaps the
/// two stills every `PlingAblauf.ruheTakt`, so an idle window neither wakes the main thread nor lays out. A SwiftUI
/// state or timeline would update the view graph, and on the Mac every graph update is a layout pass of the window.
struct PlingRuheSchleife {
    var bilder: PlingRuheBilder
    /// Trigger counter: each increase plays one 2.4 s pling over the loop; the first value only records the start.
    var pling = 0

    nonisolated static let animationsSchluessel = "pling.ruhe"
    nonisolated static let plingSchluessel = "pling.einmal"

    /// One pling as a discrete keyframe animation on the render server. It replaces a `TimelineView` that updated the
    /// view graph every 24 ms for 2.4 s: on the Mac each update was a layout pass of the whole window, about 100 per
    /// incoming message while the app is in front (`Scripts/sync-layouts-labor.sh`). Same 24 ms sampling of
    /// `PlingAblauf` as that timeline; equal neighbouring frames become one key, so only a handful of bitmaps.
    @MainActor static func plingAnimation(_ bilder: PlingRuheBilder) -> CAKeyframeAnimation? {
        let schritt = 0.024
        var rahmen: [PlingRahmen] = []
        var zeiten: [NSNumber] = []
        for index in 0..<Int((PlingAblauf.dauer / schritt).rounded(.up)) {
            let zeit = Double(index) * schritt
            let jetzt = PlingAblauf.rahmen(zeit: zeit, plingSeit: zeit)
            guard jetzt != rahmen.last else { continue }
            rahmen.append(jetzt)
            zeiten.append(NSNumber(value: zeit / PlingAblauf.dauer))
        }
        var gezeichnet: [(PlingRahmen, CGImage)] = []
        var werte: [CGImage] = []
        for eintrag in rahmen {
            if let bild = gezeichnet.first(where: { $0.0 == eintrag })?.1 { werte.append(bild); continue }
            guard let bild = bilder.zeichnen(eintrag) else { return nil }
            gezeichnet.append((eintrag, bild))
            werte.append(bild)
        }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = werte
        animation.keyTimes = zeiten + [1] // discrete: one more key time than values
        animation.calculationMode = .discrete
        animation.duration = PlingAblauf.dauer
        animation.isRemovedOnCompletion = true // added after the loop, it covers it for its run, then the loop shows
        return animation
    }

    /// The repeating swap; `discrete` holds each still for half the 0.6 s period, as the template's `pl-bob`.
    @MainActor static func animation(_ stills: [CGImage]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = stills
        animation.keyTimes = [0, 0.5, 1] // discrete: one more key time than values, from 0 to 1
        animation.calculationMode = .discrete
        animation.duration = PlingAblauf.ruheTakt * 2
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}

/// The layer that carries the loop. The view re-adds the animation when it reaches a window, because the system
/// can drop layer animations while a view is off screen or the app is in the background.
@MainActor final class PlingRuheEbene {
    let ebene = CALayer()
    private var bilder: PlingRuheBilder?
    private var stills: [CGImage] = []
    private var plingStand: Int?

    init() {
        ebene.contentsGravity = .resize
        ebene.magnificationFilter = .nearest
    }

    func setzen(_ neu: PlingRuheBilder) {
        guard neu != bilder else { return }
        bilder = neu
        stills = neu.zeichnen()
        ebene.contentsScale = neu.skala
        ebene.removeAnimation(forKey: PlingRuheSchleife.animationsSchluessel)
        sicherstellen()
    }

    /// Plays one pling when the counter rose since the last call; the first call only records it.
    func plingen(_ zaehler: Int) {
        defer { plingStand = zaehler }
        guard let alt = plingStand, zaehler > alt, let bilder,
              let animation = PlingRuheSchleife.plingAnimation(bilder) else { return }
        ebene.removeAnimation(forKey: PlingRuheSchleife.plingSchluessel)
        ebene.add(animation, forKey: PlingRuheSchleife.plingSchluessel)
    }

    func sicherstellen() {
        guard let erstes = stills.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ebene.contents = erstes
        CATransaction.commit()
        guard stills.count == 2, ebene.animation(forKey: PlingRuheSchleife.animationsSchluessel) == nil else { return }
        ebene.add(PlingRuheSchleife.animation(stills), forKey: PlingRuheSchleife.animationsSchluessel)
    }
}

#if os(macOS)
import AppKit

extension PlingRuheSchleife: NSViewRepresentable {
    func makeNSView(context: Context) -> PlingRuheAnsicht { PlingRuheAnsicht() }
    func updateNSView(_ ansicht: PlingRuheAnsicht, context: Context) {
        ansicht.ruhe.setzen(bilder)
        ansicht.ruhe.plingen(pling)
    }
}

final class PlingRuheAnsicht: NSView {
    let ruhe = PlingRuheEbene()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(ruhe.ebene)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ruhe.ebene.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { ruhe.sicherstellen() }
    }
}
#else
import UIKit

extension PlingRuheSchleife: UIViewRepresentable {
    func makeUIView(context: Context) -> PlingRuheAnsicht { PlingRuheAnsicht() }
    func updateUIView(_ ansicht: PlingRuheAnsicht, context: Context) {
        ansicht.ruhe.setzen(bilder)
        ansicht.ruhe.plingen(pling)
    }
}

final class PlingRuheAnsicht: UIView {
    let ruhe = PlingRuheEbene()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(ruhe.ebene)
        // UIKit removes layer animations when the app goes to the background; the loop starts again on return.
        // A selector observer is removed with the view.
        NotificationCenter.default.addObserver(self, selector: #selector(vordergrund),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func vordergrund() { ruhe.sicherstellen() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ruhe.ebene.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { ruhe.sicherstellen() }
    }
}
#endif
