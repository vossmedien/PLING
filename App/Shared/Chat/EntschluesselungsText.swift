import ImageIO
import MNCore
import QuartzCore
import SwiftUI

/// A newly arriving message builds up like the film's rain of characters: random glyphs first, then the real text
/// "decrypts" from left to right with a faint cyan/magenta shimmer on the still-hidden characters.
///
/// The final text keeps the layout from the first frame: the real text sits invisibly underneath, the animation runs
/// in an overlay that never changes the row's size. VoiceOver reads the plain text at once; "Bewegung reduzieren",
/// the calm switch and the calm strength level skip the animation entirely. One run per message: the caller stops
/// marking the message after its duration.
///
/// The frames play on the render server (`EntschluesselungsAblauf`), not in a `TimelineView`: the 30 Hz timeline
/// updated the view graph on every frame, and on the Mac every graph update is a layout pass of the whole window,
/// about 155 per incoming message in the open chat (#37, `Scripts/sync-layouts-labor.sh`, case "offen").
struct EntschluesselungsText: View {
    let text: String
    /// The message really arrived while the chat was open (see `NeueNachrichtenRegel`).
    let aktiv: Bool
    @Environment(\.accessibilityReduceMotion) private var reduziert
    @State private var fertig = false

    private var dauer: TimeInterval { Double(EntschluesselungsTakt.millisekunden(zeichen: text.count)) / 1000 }

    private var laeuft: Bool {
        aktiv && !fertig && EntschluesselungsTakt.aktiv(neu: true, eigen: false, reduziert: reduziert,
                                                        ruhig: RuhigeDarstellung.shared.istAktiv)
            && GlitchStaerkeStand.shared.stufe != .ruhig
    }

    /// Lab only: one fixed frame for the visual check (`MN_DEBUG_ENTSCHLUESSELUNG=0.45`), no live animation.
    private var laborAnteil: Double? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MN_DEBUG_ENTSCHLUESSELUNG"].flatMap(Double.init)
        #else
        return nil
        #endif
    }

    var body: some View {
        if let anteil = laborAnteil, aktiv {
            Text(SafeText.attributed(text))
                .opacity(0)
                .overlay(alignment: .topLeading) {
                    Text(anteil >= 1 ? SafeText.attributed(text) : Self.bild(text, min(1, max(0, anteil)))).clipped()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        } else if !laeuft {
            Text(SafeText.attributed(text))
        } else {
            Text(SafeText.attributed(text))
                .opacity(0)
                .overlay { EntschluesselungsAblauf(text: text, dauer: dauer) { fertig = true } }
                .task {
                    try? await Task.sleep(for: .milliseconds(EntschluesselungsTakt.millisekunden(zeichen: text.count)))
                    fertig = true
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        }
    }

    /// The frame at `anteil`: revealed characters are the real ones, the rest are glitch glyphs in two tones.
    static func bild(_ text: String, _ anteil: Double) -> AttributedString {
        let zeichen = Array(text)
        let sichtbar = EntschluesselungsTakt.sichtbar(zeichen: zeichen.count, anteil: anteil)
        let rauschen = GlitchScramble.rauschzeichen
        var ergebnis = AttributedString()
        for (index, echt) in zeichen.enumerated() {
            if index < sichtbar {
                ergebnis += AttributedString(String(echt))
                continue
            }
            let glyph: Character = echt.isWhitespace
                ? echt
                : rauschen[(index &* 7 &+ Int(anteil * 997)) % rauschen.count]
            var teil = AttributedString(String(glyph))
            // A quiet shimmer: two tones alternating, so the encrypted part reads as movement, not as text.
            teil.foregroundColor = (index.isMultiple(of: 2) ? Theme.cyan : Theme.magenta).opacity(0.7)
            ergebnis += teil
        }
        return ergebnis
    }
}

/// The build-up as a discrete Core Animation keyframe animation of a layer's contents (same pattern as
/// `PlingRuheSchleife`): the frames are drawn once, when the overlay first has its size, with the row's own font and
/// colour, and the render server swaps them. No SwiftUI state changes while it plays.
struct EntschluesselungsAblauf: GlitchRepraesentiert {
    let text: String
    let dauer: TimeInterval
    /// No run (text over the bitmap budget, size change, drawing failed): the caller shows the plain text at once.
    var gescheitert: @MainActor () -> Void = {}

    /// The frames at `groesse`, the real text last; nil when one could not be drawn.
    @MainActor static func bilder(text: String, anzahl: Int, groesse: CGSize, umgebung: EnvironmentValues) -> [CGImage]? {
        var bilder: [CGImage] = []
        for index in 0...max(1, anzahl) {
            let anteil = Double(index) / Double(max(1, anzahl))
            let inhalt = anteil >= 1 ? SafeText.attributed(text) : EntschluesselungsText.bild(text, anteil)
            let renderer = ImageRenderer(content: Text(inhalt)
                .textSelection(.disabled)
                .frame(width: groesse.width, height: groesse.height, alignment: .topLeading)
                .environment(\.self, umgebung))
            renderer.scale = umgebung.displayScale
            renderer.proposedSize = ProposedViewSize(groesse)
            guard let bild = renderer.cgImage else { return nil }
            bilder.append(bild)
        }
        return bilder
    }

    #if os(macOS)
    func makeNSView(context: Context) -> EntschluesselungsAnsicht { EntschluesselungsAnsicht() }
    func updateNSView(_ ansicht: EntschluesselungsAnsicht, context: Context) {
        ansicht.setzen(text: text, dauer: dauer, umgebung: context.environment, gescheitert: gescheitert)
    }
    #else
    func makeUIView(context: Context) -> EntschluesselungsAnsicht { EntschluesselungsAnsicht() }
    func updateUIView(_ ansicht: EntschluesselungsAnsicht, context: Context) {
        ansicht.setzen(text: text, dauer: dauer, umgebung: context.environment, gescheitert: gescheitert)
    }
    #endif
}

/// Carries the frame layer. The frames are drawn in the view's own layout, once its size is known. A size change
/// after that ends the run on the plain text: redrawing every frame per resize step would cost more than it shows.
final class EntschluesselungsAnsicht: GlitchPlattformView {
    private let ebene = CALayer()
    private var text = ""
    private var dauer: TimeInterval = 0
    private var umgebung = EnvironmentValues()
    private var gescheitert: @MainActor () -> Void = {}
    private var gezeichnet: (text: String, groesse: CGSize)?
    private var start: CFTimeInterval?

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        layer?.addSublayer(ebene)
        layer?.masksToBounds = true
        #else
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(ebene)
        layer.masksToBounds = true
        #endif
        ebene.contentsGravity = .resize
        ebene.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull()]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setzen(text: String, dauer: TimeInterval, umgebung: EnvironmentValues,
                gescheitert: @escaping @MainActor () -> Void) {
        self.umgebung = umgebung
        self.gescheitert = gescheitert
        guard text != self.text || dauer != self.dauer else { return }
        self.text = text
        self.dauer = dauer
        gezeichnet = nil
        start = nil
        #if os(macOS)
        needsLayout = true
        #else
        setNeedsLayout()
        #endif
    }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        anpassen()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        anpassen()
    }
    #endif

    private func anpassen() {
        let groesse = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        ebene.frame = bounds
        guard groesse.width > 0, groesse.height > 0, !text.isEmpty else { return }
        if let gezeichnet, gezeichnet.text == text, gezeichnet.groesse == groesse { return }
        let beginn = start ?? CACurrentMediaTime() // before drawing, so the run and the caller's clock end together
        let erstesMal = start == nil
        start = beginn
        gezeichnet = (text, groesse)
        ebene.removeAnimation(forKey: EntschluesselungsBildfolge.animationsSchluessel)
        let skala = umgebung.displayScale
        // No bitmap for a text over the budget, for a later size change or after a failed drawing: the caller shows
        // the plain text. Until it does, the layer keeps what it has.
        let anzahl = erstesMal ? EntschluesselungsBildfolge.schritte(dauer: dauer, groesse: groesse, skala: skala) : 0
        guard anzahl > 0,
              let bilder = EntschluesselungsAblauf.bilder(text: text, anzahl: anzahl, groesse: groesse, umgebung: umgebung)
        else {
            let melden = gescheitert
            Task { @MainActor in melden() } // not inside the layout pass
            return
        }
        ebene.contentsScale = skala
        ebene.contents = bilder.last
        let animation = EntschluesselungsBildfolge.animation(bilder, dauer: dauer)
        animation.beginTime = ebene.convertTime(beginn, from: nil)
        ebene.add(animation, forKey: EntschluesselungsBildfolge.animationsSchluessel)
        #if DEBUG
        laborBeleg(bilder)
        #endif
    }

    #if DEBUG
    private static var laborBelegt = false

    /// Lab only (`MN_DEBUG_ENTSCHLUESSELUNG_BILDER=<Ordner>`): the frames of the first run exactly as the layer plays
    /// them, as PNG files, plus one line saying that the animation is attached inside a window.
    private func laborBeleg(_ bilder: [CGImage]) {
        guard !Self.laborBelegt,
              let ordner = ProcessInfo.processInfo.environment["MN_DEBUG_ENTSCHLUESSELUNG_BILDER"] else { return }
        Self.laborBelegt = true
        for (index, bild) in bilder.enumerated() {
            let ziel = URL(fileURLWithPath: ordner).appendingPathComponent(String(format: "bild-%02d.png", index))
            guard let ablage = CGImageDestinationCreateWithURL(ziel as CFURL, "public.png" as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(ablage, bild, nil)
            CGImageDestinationFinalize(ablage)
        }
        let haengt = ebene.animation(forKey: EntschluesselungsBildfolge.animationsSchluessel) != nil
        print("labor.entschluesselung bilder=\(bilder.count) breite=\(Int(bounds.width)) hoehe=\(Int(bounds.height)) "
            + "dauer_ms=\(Int(dauer * 1000)) animation=\(haengt ? 1 : 0) fenster=\(window == nil ? 0 : 1)")
    }
    #endif
}
