import SwiftUI

// MARK: - Ablauf

/// The cold-start animation of the Pling mark (design board "A · Bitbote landet", mix from 3.11.2026):
/// the closed envelope flies in on a short arc with a cyan/magenta pixel trail, bursts at the landing and its
/// border cells snap back in a wave. Afterwards the calm mark and the wordmark stand still. Total 1.48 s,
/// including the cross-fade the app runs itself.
///
/// The timeline is pure values, so the lab's stills and `PlingBootTests` read exactly the frames the app draws.
nonisolated enum PlingBootAblauf {
    /// The envelope travels from outside the upper-left corner into its place.
    static let flugBis: TimeInterval = 0.50
    /// Landing burst: the pixels jump one cell outwards and fade.
    static let aufprallBis: TimeInterval = 0.62
    /// The border cells snap back in, one wave from the top-left to the bottom-right.
    static let rastenBis: TimeInterval = 1.02
    /// The calm mark and the wordmark stand still up to here.
    static let bewegungsEnde: TimeInterval = 1.28
    /// The app's cross-fade from the mark into the inbox.
    static let uebergang: TimeInterval = 0.20
    /// The stage's ground (board). The iPhone's launch screen colour `LaunchGrund` carries the same value, so the
    /// launch screen hands over to the animation without a seam.
    static let grundHex: UInt32 = 0x0B0C10
    /// Whole run including the cross-fade. The board allows at most 1.6 s.
    static var dauer: TimeInterval { bewegungsEnde + uebergang }

    /// The wordmark fades in while the last pixels take their place.
    static let wortAb: TimeInterval = 0.86
    static let wortBis: TimeInterval = 1.00
    /// The cyan/magenta ghosts of the wordmark: a short flash that is gone before the calm frame.
    static let geistAb: TimeInterval = 0.88
    static let geistHoch: TimeInterval = 0.94
    static let geistBis: TimeInterval = 1.02

    /// Start and control point of the flight, in cells of the mark's own grid.
    static let flugStart = (x: -9.0, y: -7.0)
    static let flugBogen = (x: -3.0, y: -1.0)
    /// Delays of the three afterimage frames, in seconds.
    static let spurVerzoegerung: [TimeInterval] = [0.06, 0.11, 0.16]

    /// One frame at `zeit`; `ruhig` is „Bewegung reduzieren“ (or the app's calm mode): the still mark, no run.
    static func bild(zeit: TimeInterval, ruhig: Bool = false) -> PlingBootBild {
        if ruhig || zeit >= bewegungsEnde { return still }
        let t = max(zeit, 0)
        if t < flugBis { return flug(t) }
        if t < aufprallBis { return aufprall(t) }
        if t < rastenBis { return rasten(t) }
        return PlingBootBild(phase: .ruhe, zellen: endzellen, wort: wortDeckung(t), geist: geistDeckung(t))
    }

    /// The frame the run ends on: calm mark, wordmark, no motion.
    static var still: PlingBootBild {
        PlingBootBild(phase: .still, zellen: endzellen, wort: 1, geist: 0)
    }

    /// Cells of the calm mark (`ruheA`: body, closed flap, both trail strips).
    static var endzellen: [PlingBootZelle] {
        PlingRahmen.ruheA.zellen.map { PlingBootZelle(x: $0.x, y: $0.y, farbe: $0.farbe, deckung: 1) }
    }

    /// The border cells that jump out of place on the landing and snap back in, in the order they snap: a fixed
    /// scatter (every third body cell), so the wave looks hand-set but is identical in every run.
    static let rastReihenfolge: [PlingBootZelle] = {
        PlingBild.koerper
            .filter { links($0).0 % 3 == 0 }
            .sorted { links($0) < links($1) }
            .map { PlingBootZelle(x: $0.0, y: $0.1, farbe: .weiss, deckung: 1) }
    }()

    private static func links(_ zelle: (Int, Int)) -> (Int, Int, Int) {
        ((zelle.0 * 13 + zelle.1 * 7) % 37, zelle.0, zelle.1)
    }

    /// One cell outwards from the mark's centre; a corner moves diagonally.
    private static func hinaus(_ zelle: PlingBootZelle) -> (x: Int, y: Int) {
        (zelle.x == 0 ? -1 : zelle.x == 8 ? 1 : 0, zelle.y == 0 ? -1 : zelle.y == 6 ? 1 : 0)
    }

    private static func schluessel(_ zelle: PlingBootZelle) -> String { "\(zelle.x),\(zelle.y)" }

    /// Flight offset of the envelope at `p` (0 … 1), rounded to whole cells so the mark stays pixel-crisp.
    static func flugVersatz(_ p: Double) -> (x: Int, y: Int) {
        let e = min(max(p, 0), 1)
        let u = 1 - e
        let x = u * u * flugStart.x + 2 * u * e * flugBogen.x
        let y = u * u * flugStart.y + 2 * u * e * flugBogen.y
        return (Int(x.rounded()), Int(y.rounded()))
    }

    static func wortDeckung(_ zeit: TimeInterval) -> Double {
        ramp(zeit, von: wortAb, bis: wortBis)
    }

    static func geistDeckung(_ zeit: TimeInterval) -> Double {
        guard zeit >= geistAb else { return 0 }
        if zeit <= geistHoch { return ramp(zeit, von: geistAb, bis: geistHoch) }
        return 1 - ramp(zeit, von: geistHoch, bis: geistBis)
    }

    /// 0 before `von`, 1 after `bis`, linear in between.
    static func ramp(_ zeit: TimeInterval, von: TimeInterval, bis: TimeInterval) -> Double {
        guard bis > von else { return zeit >= bis ? 1 : 0 }
        return min(max((zeit - von) / (bis - von), 0), 1)
    }

    /// The whole silhouette in flight: body and closed flap, no trail.
    private static var flugZellen: [PlingBootZelle] {
        (PlingBild.koerper.map { PlingBootZelle(x: $0.0, y: $0.1, farbe: .weiss, deckung: 1) }
            + PlingBild.klappeZu.map { PlingBootZelle(x: $0.0, y: $0.1, farbe: .weiss, deckung: 1) })
    }

    private static func flug(_ t: TimeInterval) -> PlingBootBild {
        let p = t / flugBis
        let (dx, dy) = flugVersatz(p)
        var zellen: [PlingBootZelle] = []
        // The afterimages stay behind along the arc: cyan, magenta, cyan, each fainter than the last. They are
        // painted first, so the mark itself always stays crisp in front of its own blur.
        for (index, verzug) in spurVerzoegerung.enumerated() {
            let frueher = (t - verzug) / flugBis
            guard frueher > 0 else { continue }
            let (sx, sy) = flugVersatz(frueher)
            let farbe: PlingFarbe = index == 1 ? .magenta : .cyan
            let deckung = [0.45, 0.28, 0.15][index]
            zellen += flugZellen.map {
                PlingBootZelle(x: $0.x + sx, y: $0.y + sy, farbe: farbe, deckung: deckung)
            }
        }
        zellen += flugZellen.map {
            PlingBootZelle(x: $0.x + dx, y: $0.y + dy, farbe: .weiss, deckung: 1)
        }
        return PlingBootBild(phase: .flug, zellen: zellen, wort: 0, geist: 0)
    }

    /// The envelope never leaves the stage: from the landing on, its body stands in every frame. Only single border
    /// cells jump one cell outwards (cyan/magenta) and snap back in; `fertig` of them are home again.
    private static func koerperMitRand(fertig: Int, stauch: Int) -> [PlingBootZelle] {
        let draussen = rastReihenfolge.dropFirst(fertig)
        let draussenSet = Set(draussen.map(schluessel))
        var zellen = flugZellen
            .filter { !draussenSet.contains(schluessel($0)) }
            .map { PlingBootZelle(x: $0.x, y: $0.y + stauch, farbe: .weiss, deckung: 1) }
        for (index, zelle) in draussen.enumerated() {
            let (dx, dy) = hinaus(zelle)
            zellen.append(PlingBootZelle(x: zelle.x + dx, y: zelle.y + dy + stauch,
                                         farbe: index % 2 == 0 ? .cyan : .magenta, deckung: 1))
        }
        return zellen
    }

    private static func aufprall(_ t: TimeInterval) -> PlingBootBild {
        let q = (t - flugBis) / (aufprallBis - flugBis)
        // The landing squashes the mark by one cell for a beat; then the first border cells jump out.
        let zellen = q < 0.35 ? koerperMitRand(fertig: rastReihenfolge.count, stauch: 1)
            : koerperMitRand(fertig: 0, stauch: 0)
        return PlingBootBild(phase: .aufprall, zellen: zellen + funken(q), wort: 0, geist: 0)
    }

    private static func rasten(_ t: TimeInterval) -> PlingBootBild {
        let q = (t - aufprallBis) / (rastenBis - aufprallBis)
        let fertig = min(Int(q * Double(rastReihenfolge.count + 1)), rastReihenfolge.count)
        // The trail strips settle in during the second half of the wave.
        let spurDeckung = ramp(q, von: 0.4, bis: 1)
        let spur = (PlingBild.spurCyan.map { PlingBootZelle(x: $0.0, y: $0.1, farbe: .cyan, deckung: spurDeckung) }
            + PlingBild.spurMagenta.map { PlingBootZelle(x: $0.0, y: $0.1, farbe: .magenta, deckung: spurDeckung) })
        return PlingBootBild(phase: .rasten, zellen: koerperMitRand(fertig: fertig, stauch: 0) + spur,
                             wort: wortDeckung(t), geist: geistDeckung(t))
    }

    /// Eight sparks that leave the landing point and fade at once.
    private static func funken(_ q: Double) -> [PlingBootZelle] {
        let deckung = 1 - q
        return [
            PlingBootZelle(x: -3, y: -1, farbe: .cyan, deckung: deckung),
            PlingBootZelle(x: -2, y: 1, farbe: .magenta, deckung: deckung),
            PlingBootZelle(x: 11, y: 0, farbe: .magenta, deckung: deckung),
            PlingBootZelle(x: 10, y: 3, farbe: .cyan, deckung: deckung),
            PlingBootZelle(x: -3, y: 5, farbe: .magenta, deckung: deckung),
            PlingBootZelle(x: -1, y: 7, farbe: .cyan, deckung: deckung),
            PlingBootZelle(x: 10, y: 6, farbe: .cyan, deckung: deckung),
            PlingBootZelle(x: 12, y: 4, farbe: .magenta, deckung: deckung),
        ]
    }
}

nonisolated enum PlingBootPhase: Sendable, Equatable {
    case flug, aufprall, rasten, ruhe, still
}

/// One drawn cell of a boot frame, in the mark's own 20 × 14 grid.
nonisolated struct PlingBootZelle: Sendable, Equatable {
    let x: Int
    let y: Int
    let farbe: PlingFarbe
    let deckung: Double
}

nonisolated struct PlingBootBild: Sendable, Equatable {
    var phase: PlingBootPhase
    var zellen: [PlingBootZelle]
    /// Opacity of the wordmark and of its two colour ghosts.
    var wort: Double
    var geist: Double
}

/// When the animation ends and when the app counts as ready. Pure values, tested without a view.
///
/// Product decision (3.11.2026): the app's readiness shortens only the end of the run (wordmark and rest). The
/// flight and the landing always play, up to `mindestlauf`, unless the user taps or clicks or the system asks for
/// reduced motion. The app underneath keeps loading unhindered; the animation never holds it back.
nonisolated enum PlingBootStart {
    /// The flight and the landing play at least this long, even when the app is ready earlier.
    static let mindestlauf: TimeInterval = 0.80
    /// With reduced motion the still mark waits at most this long; plus the cross-fade this stays within 1.6 s.
    static let ruhigGrenze: TimeInterval = 1.4

    /// Without a drawn frame (hidden window, inactive scene) the gate ends this long after it appeared, without
    /// the animation: neither the menu lock nor the hidden content may hang on a frame that never comes.
    static let ersterFrameGrenze: TimeInterval = 2.0
    /// Hard wall-clock limit for the whole run, however slowly the frames come.
    static let wandzeitGrenze: TimeInterval = 3.0

    /// The run's clock advances by at most this per drawn frame. A stalled main thread (cold start under load) must
    /// not skip the flight: the next frame continues where the last one stood instead of jumping ahead.
    static let groessterSchritt: TimeInterval = 1.0 / 20

    static func fortschritt(von zeit: TimeInterval, vergangen: TimeInterval) -> TimeInterval {
        zeit + min(max(vergangen, 0), groessterSchritt)
    }

    /// Second since the start at which the cross-fade into the app begins. `bereitSeit` is the second the app
    /// became ready, nil while it is not.
    static func endzeit(ruhig: Bool, bereitSeit: TimeInterval?) -> TimeInterval {
        if ruhig { return min(bereitSeit ?? ruhigGrenze, ruhigGrenze) }
        guard let bereitSeit else { return PlingBootAblauf.bewegungsEnde }
        return min(max(bereitSeit, mindestlauf), PlingBootAblauf.bewegungsEnde)
    }

    /// The app is ready for the animation to end once `restore()` has finished (connected, really signed out or
    /// failed) and it is not sitting on its connecting spinner without rooms. Before `restore()` the inbox state is
    /// still its initial `.signedOut`, which says nothing.
    static func bereit(restoreFertig: Bool, verbindet: Bool, hatRaeume: Bool) -> Bool {
        restoreFertig && !(verbindet && !hatRaeume)
    }
}

/// The run's clock. It starts with the first frame that is actually drawn, not when the view is created: the launch
/// screen and a busy first second must not eat the flight. A reference type, because drawing must not mutate state.
nonisolated final class PlingBootUhr {
    /// When the gate appeared (wall clock); the limits count from here.
    private(set) var erschienen: Date?
    private(set) var start: Date?
    private var letzte: Date?
    /// Run time in seconds, advanced frame by frame (see `PlingBootStart.fortschritt`).
    private(set) var zeit: TimeInterval = 0

    func erscheint(_ jetzt: Date) { if erschienen == nil { erschienen = jetzt } }

    /// A frame was drawn at `jetzt`.
    func tick(_ jetzt: Date) {
        if erschienen == nil { erschienen = jetzt }
        if let letzte {
            zeit = PlingBootStart.fortschritt(von: zeit, vergangen: jetzt.timeIntervalSince(letzte))
        } else {
            start = jetzt
        }
        letzte = jetzt
    }

    /// Calm motion has no frames: the still mark counts as drawn from `erscheint`.
    func ruhigBeginnt(_ jetzt: Date) {
        erscheint(jetzt)
        if start == nil { start = jetzt }
    }

    /// Seconds of the run: frame clock while animating, wall clock for the still mark.
    func laufzeit(ruhig: Bool, jetzt: Date) -> TimeInterval? {
        guard let start else { return nil }
        return ruhig ? jetzt.timeIntervalSince(start) : zeit
    }

    /// No frame was drawn within `ersterFrameGrenze`: end without the animation.
    func ersterFrameFehlt(jetzt: Date) -> Bool {
        guard start == nil, let erschienen else { return false }
        return jetzt.timeIntervalSince(erschienen) > PlingBootStart.ersterFrameGrenze
    }

    func wandzeitUeberschritten(jetzt: Date) -> Bool {
        guard let erschienen else { return false }
        return jetzt.timeIntervalSince(erschienen) > PlingBootStart.wandzeitGrenze
    }
}

/// The gate's lifecycle, apart from the view so a test can drive it: the menu lock follows the animation and can
/// never hang, whether the run ends, the window is closed in the middle of it, or the gate was never due.
@MainActor @Observable
final class PlingBootGateSteuerung {
    private(set) var zeigen: Bool
    @ObservationIgnored private let status: PlingBootStatus

    init(status: PlingBootStatus = .shared, offen: Bool = PlingBootMerker.offen) {
        self.status = status
        zeigen = offen
    }

    func erscheint() {
        guard zeigen else {
            status.endet() // never due (re-opened window): no lock may stay behind
            return
        }
        PlingBootMerker.verbrauchen()
        status.beginnt()
    }

    /// The animation ended by itself, by tap or key, or without a frame.
    func beendet() {
        zeigen = false
        status.endet()
    }

    /// The gate left the screen (window closed during the run): lift the lock in any case.
    func verschwindet() { status.endet() }
}

// MARK: - Merker

/// The animation belongs to the launch, not to a window: a closed and re-opened window or a new scene connection
/// must not replay it. Reset only by a new process (a cold start) — except in the lab and in tests.
@MainActor
enum PlingBootMerker {
    private(set) static var verbraucht = false
    static var offen: Bool { !verbraucht }

    static func verbrauchen() { verbraucht = true }

    /// Lab and tests only: a new run starts from the cold-start state.
    static func zuruecksetzen() { verbraucht = false }
}

/// Whether the boot animation covers the window right now. The Mac's menu commands read it: while it is `true`
/// they are disabled, so no command opens anything invisibly behind the animation.
@MainActor @Observable
final class PlingBootStatus {
    static let shared = PlingBootStatus()
    /// True from the cold start until the animation has ended (or was never due).
    private(set) var sichtbar = PlingBootMerker.offen

    func beginnt() { sichtbar = true }
    func endet() { sichtbar = false }
    /// Lab and tests only.
    func zuruecksetzen() { sichtbar = PlingBootMerker.offen }

    /// Menu commands (Cmd+K, Cmd+N …) may run only when no animation covers the window.
    var befehleErlaubt: Bool { !sichtbar }
}

// MARK: - Zeichnung

/// The boot animation: the mark on its dark stage, the wordmark below it.
///
/// - A tap, click or key press skips to the end.
/// - `bereit` shortens only the end (wordmark and rest): the flight and the landing always play, see `PlingBootStart`.
/// - With „Bewegung reduzieren“ the still mark stands from the first frame; there is no run and no timer.
/// - `festeZeit` freezes the frame for the lab's stills.
struct PlingBootAnimation: View {
    var bereit: Bool = false
    var festeZeit: TimeInterval?
    var breite: CGFloat = 300
    var onEnde: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var systemReduziert
    @State private var uhr = PlingBootUhr()
    @State private var blendetAus = false
    @State private var beendet = false
    @FocusState private var fokus: Bool

    private var ruhig: Bool { systemReduziert || RuhigeDarstellung.shared.istAktiv }

    var body: some View {
        VStack(spacing: 26) {
            if let festeZeit {
                buehne(PlingBootAblauf.bild(zeit: festeZeit, ruhig: ruhig))
            } else if ruhig {
                // A static picture needs no 60 fps timer.
                buehne(PlingBootAblauf.still)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 60)) { context in
                    uhr.tick(context.date)
                    return buehne(PlingBootAblauf.bild(zeit: uhr.zeit))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: PlingBootAblauf.grundHex))
        .opacity(blendetAus ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture { abschliessen(dauer: 0.12) }
        .focusable()
        .focused($fokus)
        .onAppear {
            fokus = true
            uhr.erscheint(Date())
            if ruhig { uhr.ruhigBeginnt(Date()) } // no timeline: the still mark is on screen from here
        }
        .onKeyPress { _ in
            abschliessen(dauer: 0.12)
            return .handled
        }
        .task(id: bereit) {
            guard festeZeit == nil, !beendet else { return }
            // A ready app only shortens the end; the run itself is not cut (see `PlingBootStart`). Limits: no frame
            // within `ersterFrameGrenze` ends the gate without the animation, `wandzeitGrenze` ends any run.
            var ende: TimeInterval?
            while true {
                guard !Task.isCancelled, !beendet else { return }
                let jetzt = Date()
                if uhr.ersterFrameFehlt(jetzt: jetzt) {
                    abschliessen(dauer: 0)
                    return
                }
                if uhr.wandzeitUeberschritten(jetzt: jetzt) { break }
                if let laufzeit = uhr.laufzeit(ruhig: ruhig, jetzt: jetzt) {
                    ende = ende ?? PlingBootStart.endzeit(ruhig: ruhig, bereitSeit: bereit ? laufzeit : nil)
                    if laufzeit >= (ende ?? 0) { break }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, !beendet else { return }
            abschliessen(dauer: PlingBootAblauf.uebergang)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pling startet")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Doppeltippen überspringt die Startanimation")
        .accessibilityAction { abschliessen(dauer: 0.12) }
    }

    private func abschliessen(dauer: TimeInterval) {
        guard !beendet else { return }
        beendet = true
        withAnimation(.easeOut(duration: dauer)) { blendetAus = true }
        Task {
            try? await Task.sleep(for: .seconds(dauer))
            guard !Task.isCancelled else { return }
            onEnde()
        }
    }

    private func buehne(_ bild: PlingBootBild) -> some View {
        VStack(spacing: 26) {
            PlingBootRaster(bild: bild, breite: breite)
            wortmarke(bild)
        }
    }

    private func wortmarke(_ bild: PlingBootBild) -> some View {
        ZStack {
            if bild.geist > 0 {
                Text("Pling")
                    .foregroundStyle(Color(hex: PlingFarbe.cyan.hex(dunkel: true)))
                    .offset(x: -3)
                    .opacity(bild.geist)
                Text("Pling")
                    .foregroundStyle(Color(hex: PlingFarbe.magenta.hex(dunkel: true)))
                    .offset(x: 3)
                    .opacity(bild.geist)
            }
            Text("Pling")
                .foregroundStyle(Color(hex: PlingFarbe.weiss.hex(dunkel: true)))
                .opacity(bild.wort)
        }
        .font(.system(size: 32, weight: .heavy, design: .monospaced))
        .tracking(2)
        .frame(height: 40)
    }
}

/// The cells of one boot frame on a whole-pixel raster. The stage is larger than the mark's 20 × 14 viewBox so the
/// envelope can fly in from outside it; the mark's grid sits at its centre.
struct PlingBootRaster: View {
    var bild: PlingBootBild
    var breite: CGFloat

    /// Stage in cells, and the cell the mark's (0, 0) sits on.
    nonisolated static let buehneBreite = 30
    nonisolated static let buehneHoehe = 22
    nonisolated static let ursprung = (x: 11, y: 8)

    @Environment(\.displayScale) private var bildschirmSkala

    private var hoehe: CGFloat { (breite * CGFloat(Self.buehneHoehe) / CGFloat(Self.buehneBreite)).rounded() }

    var body: some View {
        Canvas { context, size in
            let zellBreite = size.width / CGFloat(Self.buehneBreite)
            let zellHoehe = size.height / CGFloat(Self.buehneHoehe)
            for zelle in bild.zellen {
                guard zelle.deckung > 0 else { continue }
                let x0 = runden(CGFloat(zelle.x + Self.ursprung.x) * zellBreite)
                let x1 = runden(CGFloat(zelle.x + Self.ursprung.x + 1) * zellBreite)
                let y0 = runden(CGFloat(zelle.y + Self.ursprung.y) * zellHoehe)
                let y1 = runden(CGFloat(zelle.y + Self.ursprung.y + 1) * zellHoehe)
                let rechteck = CGRect(x: x0, y: y0, width: max(x1 - x0, 1 / bildschirmSkala),
                                      height: max(y1 - y0, 1 / bildschirmSkala))
                context.fill(Path(rechteck), with: .color(farbe(zelle.farbe).opacity(zelle.deckung)))
            }
        }
        .frame(width: breite, height: hoehe)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func runden(_ wert: CGFloat) -> CGFloat { (wert * bildschirmSkala).rounded() / bildschirmSkala }

    private func farbe(_ farbe: PlingFarbe) -> Color {
        Color(hex: farbe.hex(dunkel: true))
    }
}

/// Once per cold start, above the app: `PlingBootAnimation`, then the inbox underneath.
struct PlingBootGate<Inhalt: View>: View {
    var bereit: Bool
    @ViewBuilder var inhalt: () -> Inhalt

    @State private var steuerung = PlingBootGateSteuerung()

    var body: some View {
        ZStack {
            // While the animation covers the app, VoiceOver, taps and keys stay out of the hidden content.
            inhalt()
                .accessibilityHidden(steuerung.zeigen)
                .allowsHitTesting(!steuerung.zeigen)
                .disabled(steuerung.zeigen)
            if steuerung.zeigen {
                PlingBootAnimation(bereit: bereit) { steuerung.beendet() }
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .onAppear { steuerung.erscheint() }
        .onDisappear { steuerung.verschwindet() }
    }
}

#Preview("Flug") {
    PlingBootAnimation(festeZeit: 0.22).frame(width: 480, height: 400)
}

#Preview("Rasten") {
    PlingBootAnimation(festeZeit: 0.82).frame(width: 480, height: 400)
}

#Preview("Ruhe") {
    PlingBootAnimation(festeZeit: 1.2).frame(width: 480, height: 400)
}
