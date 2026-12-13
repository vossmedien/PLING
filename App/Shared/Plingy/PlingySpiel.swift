import MNCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Plingy: small games as one endless run (`PlingyDurchlauf`: the modes of `PlingyModus.spielbar`
/// in a seeded order per round). The simulations are pure and
/// seeded; this view only feeds input and draws, interpolating between the fixed simulation steps so no frame rate
/// produces a jolt. Mac and iPhone share it.
///
/// This file holds the view, its clock and the input. The rest lives beside it: PlingyHUD.swift (overlays),
/// PlingyMaler.swift (pencil, palette, board, camera move, effects), PlingySpielAblauf.swift (start, pause, end,
/// events), PlingyLaborAnsicht.swift (lab variants) and one picture file per mode (`Plingy<Modus>Bild.swift`) with
/// its drawing, HUD counter, goal bar, tap rule and lab variants; Schwarm, Duell and Gewölbe add their controls in
/// `Plingy<Modus>Bedienung.swift`.
struct PlingySpielView: View {
    var labor: PlingyLabor? = nil
    /// Nur Labor: eine Datei mit dem Spielstand (das erfundene Kontodokument) für den Fortsetzen-Beleg.
    var standPfad: String? = nil
    /// Lab only: lets a pre-played mode keep ticking so the arrow keys can be pressed for real.
    var tasten: Bool = false
    /// Called after a new best was stored here, so the device sync carries it to the other device.
    var beiBestwert: (() -> Void)? = nil

    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var farbschema
    @Environment(\.accessibilityReduceMotion) var bewegungReduziert
    @Environment(\.scenePhase) var szene
    @Environment(\.displayScale) var bildschirmSkala

    @State var lauf: PlingyDurchlauf
    @State var beste: PlingyBestwertEintrag?
    @State var klappeAnforderung = false
    /// True while a finger or the mouse button is down on the field: one touch is one flap.
    @State var beruehrt = false
    /// The shared input layer of every moving mode: held keys and the touch stick with run-up and braking.
    @State var steuerung = PlingySteuerung()
    /// Where the current touch stick sits (touch-down point) and where the finger is now, in field-view points.
    @State var stickStart: CGPoint?
    @State var stickPunkt: CGPoint?
    /// The moving figure's position at the last steered frame, to notice a wall.
    @State var letzteSteuerPosition: (x: Double, y: Double, zeit: Double?)?
    @State var zielX: Double?
    @State var zielY: Double?
    /// Ein pausierter Stand auf diesem Gerät, den „Fortsetzen“ aufnimmt.
    @State var fortsetzbar: PlingySpielstand?
    /// Ein neuerer Stand vom anderen Gerät wurde übernommen; der lokale Lauf läuft nicht weiter.
    @State var anderswoFortgesetzt = false
    @State var sterneStand = PlingySterne()
    /// Spielzeit bis zum nächsten Blick auf den Stand des anderen Geräts.
    @State var fremdPruefungIn = 2.0
    @State var fensterSichtbar = true
    @FocusState var feldFokus: Bool
    @AppStorage(PlingyToene.schluessel) var tonAn = true
    @AppStorage(PlingyMusik.schluessel) var musikAn = true
    @State var zuletztGesehenerModus: PlingyModus?
    @State var letzteBildzeit: Date?
    /// The run at the start of a mode cut: the second half fades it out while the new mode fades in.
    @State var wechselAlt: PlingyDurchlauf?
    /// The target mode of the running cut, built at its start (`PlingyDurchlauf.wechselVorschau`): the new board of
    /// the camera move is on screen from the first frame.
    @State var wechselNeu: PlingyDurchlauf?
    /// The duel card chosen as attacker; the next tap on an enemy card or the enemy hero attacks
    /// (`duellZiele`, PlingyDuellBedienung.swift).
    @State var duellAuswahl: Int?
    /// When the run ended (all lives gone); a new one starts only a moment later.
    @State var endeSeit = 0.0
    /// The banner VoiceOver read last, so each one is announced once.
    @State var angesagteEinblendungen: Set<String> = []
    /// Nur Labor: feste Wirkzeiten und Gaben für den HUD-Beleg (`--variante hud`), solange kein Modus welche liefert.
    @State var laborHUDInhalt: PlingyHUDInhalt?
    #if LABOR
    @State var bildtakt = PlingyBildtakt()
    #endif

    let bestwert = PlingyBestwert()
    let ablage = PlingySpielstandAblage()
    /// The top-right controls share one size, one gap and one edge margin on every screen and in the lab preview.
    let knopfGroesse: CGFloat = 44
    let knopfAbstand: CGFloat = 8
    let knopfRand: CGFloat = 20

    init(labor: PlingyLabor? = nil, standPfad: String? = nil, tasten: Bool = false,
         onBestwert: (() -> Void)? = nil) {
        self.labor = labor
        self.standPfad = standPfad
        self.tasten = tasten
        self.beiBestwert = onBestwert
        let saat = labor == nil ? UInt64.random(in: 1 ... UInt64.max) : 20_261_103
        _sterneStand = State(initialValue: PlingySterne(defaults: .standard))
        _lauf = State(initialValue: PlingyDurchlauf(saat: saat, sterne: PlingySterne(defaults: .standard)))
        _beste = State(initialValue: PlingyBestwert().eintrag)
    }

    /// Die Bestandssimulation des laufenden Modus; Schwarm, Duell und Gewölbe haben keine.
    var spiel: PlingySpiel { lauf.spiel ?? PlingySpiel(saat: 1) }
    /// Der Durchlauf läuft oder steht im Moduswechsel.
    var imLauf: Bool { lauf.zustand == .laeuft || lauf.zustand == .wechsel || lauf.zustand == .bilanz }

    /// „Ruhige Darstellung“ and „Bewegung reduzieren“: no flash, no shake, no RGB offset, no turning picture.
    var ruhig: Bool { bewegungReduziert || RuhigeDarstellung.shared.istAktiv }
    var pausiert: Bool { (szene != .active || !fensterSichtbar) && !tasten && !laborLebt }
    /// Lab variants the bot plays live (`live`, `bossanflug`, any variant with `--lebendig`), so a demo never shows a
    /// mode standing still; `--bilder`/`--video` capture real frames.
    var laborLebt: Bool {
        labor?.takt == .lebt || (labor != nil && CommandLine.arguments.contains("--lebendig"))
    }
    /// The run only ticks while the game is actually on screen: start and end screens carry a still picture.
    var laeuft: Bool { imLauf && !pausiert }
    /// Lab pictures of a mode are pre-played and then stand still; the flight stays live for its frame series and a
    /// `--tasten` run keeps ticking.
    var labSteht: Bool { labor != nil && labor?.takt != .autopilot && !laborLebt && !tasten }
    var farben: PlingyFarben { PlingyFarben(farbschema) }
    var hinweis: String {
        #if os(macOS)
        PlingyText.wert("plingy.hinweis.mac")
        #else
        PlingyText.wert("plingy.hinweis.iphone")
        #endif
    }

    var body: some View {
        ZStack {
            #if LABOR
            let _ = PlingyLaborMessung.aktiv ? PlingyLaborMessung.shared.body() : ()
            #endif
            farben.grund.ignoresSafeArea()
            spielbrett
            zustandEbene
        }
        .frame(minWidth: 280, minHeight: 420)
        // Plingy keeps its own pixel writing, whatever font the chosen theme sets above it.
        .fontDesign(nil)
        .coordinateSpace(name: "plingy")
        .onPreferenceChange(PlingyEckenSchluessel.self) { eckenPruefen($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plingy")
        .onChange(of: szene) { _, neu in
            if neu != .active {
                zielX = nil
                zielY = nil
                steuerung.loslassen()
                // Ein laufendes Spiel wird beim Verlassen des Vordergrunds gespeichert, nie verworfen. Laborbilder
                // schreiben keinen Stand.
                if labor == nil, imLauf { pausieren() }
                PlingyToene.shared.anhalten()
                PlingyMusik.shared.pausiere()
                PlingyKlang.setzeMusik(false)
            } else if imLauf {
                PlingyMusik.shared.fortsetzen()
                PlingyKlang.setzeMusik(musikAn)
            }
        }
        .onChange(of: lauf.zustand) { _, neu in
            if neu == .laeuft { feldFokus = true }
            // The end is a state change, not a tick: a duel lost by a button ends the run without any further frame
            // (the timeline pauses at `.vorbei`), and it must still save the best score and drop the stand.
            if neu == .vorbei { durchlaufVorbei() }
        }
        .onChange(of: laeuft) { _, _ in letzteBildzeit = nil }
        .onChange(of: ruhig) { _, neu in lauf.setzeRuhig(neu) }
        .onChange(of: musikAn) { _, neu in
            PlingyKlang.setzeMusik(neu)
            if neu, imLauf {
                PlingyMusik.shared.wechsle(zu: lauf.modus)
            } else {
                PlingyMusik.shared.anhalten()
            }
        }
        .onAppear {
            feldFokus = true
            lauf.setzeRuhig(ruhig)
            // Decode the tones before the first tap, not inside it.
            PlingyToene.shared.vorbereiten()
            // Labor und UI-Tests starten mit `-plingyFrisch YES` ohne alten Stand; das echte Spiel behält ihn.
            if UserDefaults.standard.bool(forKey: "plingyFrisch") {
                UserDefaults.standard.removeObject(forKey: "plingyFrisch")
                ablage.schreiben(nil)
            }
            if labor == nil { standLesen() }
            #if os(macOS)
            fensterSichtbar = Self.fensterIstSichtbar
            #endif
            #if os(macOS) && LABOR
            // A key proof needs the lab window in front: the game only ticks while its scene is active.
            if tasten || laborLebt { NSApp.activate(ignoringOtherApps: true) }
            #endif
            #if LABOR
            tippprobeStarten()
            #endif
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            fensterSichtbar = Self.fensterIstSichtbar
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
            fensterSichtbar = Self.fensterIstSichtbar
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
            fensterSichtbar = Self.fensterIstSichtbar
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            fensterSichtbar = false
            PlingyMusik.shared.pausiere()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            fensterSichtbar = Self.fensterIstSichtbar
            if imLauf { PlingyMusik.shared.fortsetzen() }
        }
        #endif
        .onDisappear {
            // Ein Laborlauf schreibt nie in die Ablage; er zeigt nur Zustände.
            if labor == nil, imLauf { pausieren() }
            PlingyToene.shared.anhalten()
            PlingyMusik.shared.anhalten()
        }
        .task { vorlauf() }
        .background(shortcuts)
    }

    /// The one clock of the game. It is driven by the `TimelineView` frame timestamp, so simulation and drawing
    /// share the display cadence instead of a separate loop beating against it. The fixed-step accumulator inside
    /// `PlingySpiel` turns the frame delta into whole 1/120 s steps; the remainder interpolates the drawing.
    func takten(bis jetzt: Date) {
        guard !pausiert, !labSteht, imLauf else {
            letzteBildzeit = jetzt
            return
        }
        let letzte = letzteBildzeit ?? jetzt
        letzteBildzeit = jetzt
        let dt = min(max(jetzt.timeIntervalSince(letzte), 0), PlingyBildtakt.groessterSchritt)
        guard dt > 0 else { return }
        takten(dt: dt)
    }

    #if os(macOS)
    /// True while any window of this app is on screen: hidden or minimised apps and fully covered windows pause.
    static var fensterIstSichtbar: Bool {
        guard !NSApp.isHidden else { return false }
        return NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) }
    }
    #endif

    // MARK: Playfield

    var spielbrett: some View {
        GeometryReader { geo in
            let feld = feldRahmen(in: geo.size)
            ZStack(alignment: .topLeading) {
                spielFeld(feld: feld)
                // The duel's touch targets sit beside the field, not inside it: the field is one VoiceOver element
                // (label, default action), which would swallow them. Same camera, so they stay on the drawn cards.
                // The same frame as the field, so roll and scale turn around the same centre.
                blick(ZStack(alignment: .topLeading) {
                    duellZiele(feld: feld)
                    turmwachtPlaetze(feld: feld)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading))
            }
        }
        .ignoresSafeArea()
    }

    /// The mode's camera: roll, scale, tilt and the vertical glide plus shake.
    func blick<Inhalt: View>(_ inhalt: Inhalt) -> some View {
        inhalt
            .rotationEffect(.degrees(blickWinkel))
            .scaleEffect(blickSkala)
            .rotation3DEffect(.degrees(ruhig ? 0 : lauf.blick.neigung),
                              axis: (x: 1, y: 0, z: 0), perspective: 0.35)
            .offset(y: blickVersatz + wackelVersatz)
    }

    func spielFeld(feld: CGRect) -> some View {
        // The mode's camera belongs to the whole field, gesture included: the touch position is then mapped in the
        // same space as the picture, so the paddle sits under the finger instead of a few units beside it.
        blick(
            TimelineView(.animation(minimumInterval: 1.0 / 120, paused: !laeuft)) { context in
                ZStack {
                    if let fahrt = kamerafahrt {
                        kamerafahrtEbenen(fahrt, feld: feld)
                    } else {
                        Canvas { ctx, _ in zeichnen(&ctx, feld: feld) }
                    }
                }
                .onChange(of: context.date) { _, neu in takten(bis: neu) }
            }
            .overlay(alignment: .topLeading) { stickAnzeige }
        )
        // A new turn or a new duel: no attacker stays chosen from before.
        .onChange(of: lauf.duell?.zug) { _, _ in duellAuswahl = nil }
        .contentShape(Rectangle())
        .gesture(ziehen(in: feld))
        #if os(macOS)
        .onContinuousHover { phase in
            // The pointer steers only the paddles. Schwarm and Gewölbe walk by keys or the drag stick: following the
            // pointer made the figure chase the mouse and slide on after every stop.
            guard lauf.zustand == .laeuft, lauf.modus != .flug, !lauf.modus.zieltSenkrecht, !steuerung.aktiv else { return }
            if case .active(let punkt) = phase { zielX = ziel(bei: punkt.x, in: feld) }
        }
        #endif
        .focusable()
        .focused($feldFokus)
        // Held keys, not key repeat: down and up set the direction, the system's repeat events are swallowed.
        .onKeyPress(keys: Self.steuerTasten, phases: .all) { taste($0) }
        .accessibilityIdentifier("plingy.feld")
        .accessibilityLabel(PlingyText.wert("plingy.feld"))
        .accessibilityValue(feldWert)
        .accessibilityHint(feldHinweis)
        // VoiceOver flaps (or shoots) with the default action, as a tap did before the touch-down gesture.
        .accessibilityAction { tippen() }
        // VoiceOver moves the paddle with an adjustable action, so no mode needs a drag.
        .accessibilityAdjustableAction { richtung in
            switch richtung {
            case .increment: bewege(um: 10)
            case .decrement: bewege(um: -10)
            @unknown default: break
            }
        }
    }

    var feldWert: String {
        if lauf.zustand == .laeuft, lauf.modus == .durchbruch {
            let harte = spiel.durchbruch.ziegel.filter { $0.art == .hart }
            if harte.isEmpty {
                return PlingyText.format("plingy.ansage.ziegel.ohne", "\(spiel.durchbruch.ziegel.count)")
            }
            let restTreffer = harte.map(\.treffer).min() ?? 0
            return PlingyText.format("plingy.ansage.ziegel", "\(spiel.durchbruch.ziegel.count)", "\(restTreffer)")
        }
        return PlingyText.format("plingy.ansage.leben", "\(lebenImModus)")
    }

    var feldHinweis: String {
        lauf.zustand == .laeuft
            ? PlingyText.wert("plingy.feld.hinweis.laeuft")
            : PlingyText.wert("plingy.feld.hinweis.bereit")
    }

    func ziel(bei x: CGFloat, in feld: CGRect) -> Double {
        let anteil = (x - feld.minX) / max(feld.width, 1)
        return min(max(Double(anteil) * 100, 0), 100)
    }

    func zielSenkrecht(bei y: CGFloat, in feld: CGRect) -> Double {
        let anteil = (y - feld.minY) / max(feld.height, 1)
        return min(max(Double(anteil) * PlingySpiel.feldHoehe, 0), PlingySpiel.feldHoehe)
    }

    var bewegtX: Double {
        switch lauf.modus {
        case .flug: 50
        case .abwehr: spiel.abwehr.x
        case .durchbruch: spiel.durchbruch.x
        case .schwarm: lauf.schwarm?.spieler.x ?? 50
        case .gewoelbe: PlingyGewoelbe.Feld.feldX(lauf.gewoelbe?.spieler.x ?? PlingyGewoelbe.raumBreite / 2)
        case .duell, .turmwacht, .kartenzug: 50
        }
    }

    var bewegtY: Double {
        switch lauf.modus {
        case .schwarm: lauf.schwarm?.spieler.y ?? PlingySpiel.feldHoehe / 2
        case .gewoelbe: PlingyGewoelbe.Feld.feldY(lauf.gewoelbe?.spieler.y ?? PlingyGewoelbe.raumHoehe / 2)
        default: PlingySpiel.feldHoehe / 2
        }
    }

    /// Moves the paddle by one step, for VoiceOver's adjustable action.
    func bewege(um schritt: Double) {
        guard lauf.zustand == .laeuft, lauf.modus != .flug else { return }
        zielX = min(max((zielX ?? bewegtX) + schritt, 0), 100)
    }

    /// Lab pictures and the live bot run steer through the autopilot, not through the layer.
    var imLaborAutopilot: Bool { labor != nil && !tasten }

    static let steuerTasten: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow, "a", "d", "w", "s"]

    /// The modes whose figure moves, and how fast at most (field units per second).
    var steuerTempo: Double? {
        switch lauf.modus {
        case .flug, .duell, .turmwacht, .kartenzug: nil
        // Paddles: across the field in under a second, the reach a mouse or a finger also has.
        case .abwehr, .durchbruch: 120
        case .schwarm: lauf.schwarm?.tempo
        case .gewoelbe: lauf.gewoelbe.map { $0.tempo * PlingyGewoelbe.Feld.skala }
        }
    }

    /// One key event of the input layer: down and up switch a direction on and off.
    func taste(_ druck: KeyPress) -> KeyPress.Result {
        guard lauf.zustand == .laeuft, steuerTempo != nil else { return .ignored }
        let zeichen = druck.characters.lowercased()
        let senkrecht = lauf.modus.zieltSenkrecht
        let an = druck.phase != .up
        if druck.phase == .repeat { return .handled }
        switch (druck.key, zeichen) {
        case (.leftArrow, _), (_, "a"): steuerung.links = an
        case (.rightArrow, _), (_, "d"): steuerung.rechts = an
        case (.upArrow, _), (_, "w"):
            guard senkrecht else { return .ignored }
            steuerung.oben = an
        case (.downArrow, _), (_, "s"):
            guard senkrecht else { return .ignored }
            steuerung.unten = an
        default: return .ignored
        }
        return .handled
    }

    /// Once per frame: the layer's velocity becomes the next target, one frame ahead of the figure. The modes move
    /// their figure towards the target with at least this speed, so the figure follows the velocity exactly and
    /// stops where the braking ends: no target runs ahead, nothing slides on.
    func steuern(dt: Double) {
        guard lauf.zustand == .laeuft, lauf.wechsel == nil, let tempo = steuerTempo else { return }
        guard steuerung.aktiv else {
            letzteSteuerPosition = nil
            // Without input the two-axis figures stand still. A kept target would pull Plingy back across the
            // room after a door, because the room's coordinates start anew there.
            if lauf.modus.zieltSenkrecht, !imLaborAutopilot {
                zielX = nil
                zielY = nil
            }
            return
        }
        let x = bewegtX
        let y = bewegtY
        // A figure that did not move although it was asked to stands at a wall: drop the speed on that axis. Only
        // when its world moved on since the last frame: at 120 Hz a frame can pass without a fixed step, and a hit
        // stop holds the mode; neither is a wall, and braking there made held movement stutter.
        let zeit = lauf.simulationsZeit
        if let letzte = letzteSteuerPosition, let zeit, let vorher = letzte.zeit, zeit > vorher {
            steuerung.anschlag(x: steuerung.vx != 0 && abs(x - letzte.x) < 1e-6,
                               y: steuerung.vy != 0 && abs(y - letzte.y) < 1e-6)
        }
        let v = steuerung.schritt(dt: dt, hoechstTempo: tempo)
        letzteSteuerPosition = (x, y, zeit)
        zielX = min(max(x + v.vx * dt, 0), PlingySpiel.feldBreite)
        if lauf.modus.zieltSenkrecht {
            zielY = min(max(y + v.vy * dt, 0), PlingySpiel.feldHoehe)
        }
    }

    /// The touch stick of Schwarm and Gewölbe: a pixel ring at the touch-down point and a knob that follows the
    /// thumb up to the stick's radius. Calm and visible in both themes; hidden from VoiceOver.
    @ViewBuilder
    var stickAnzeige: some View {
        if let start = stickStart, let punkt = stickPunkt, lauf.modus.zieltSenkrecht, lauf.zustand == .laeuft {
            let r = PlingySteuerung.stickRadius
            let dx = punkt.x - start.x
            let dy = punkt.y - start.y
            let laenge = max(hypot(dx, dy), 0.001)
            let anteil = min(1, r / laenge)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .stroke(farben.cyan.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                    .frame(width: 2 * r, height: 2 * r)
                    .offset(x: start.x - r, y: start.y - r)
                Rectangle()
                    .fill(farben.cyan.opacity(0.85))
                    .frame(width: 14, height: 14)
                    .offset(x: start.x + dx * anteil - 7, y: start.y + dy * anteil - 7)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: Camera and wipe

    var blickWinkel: Double {
        if ruhig { return 0 }
        return lauf.blick.winkel
    }

    var blickSkala: Double {
        ruhig ? 1 : lauf.blick.skala
    }

    var blickVersatz: CGFloat { ruhig ? 0 : CGFloat(lauf.blick.versatzY) }

    /// Screen shake on a lost life, a boss hit and a mode cut; calm mode never shakes.
    var wackelVersatz: CGFloat {
        guard !ruhig else { return 0 }
        if let wackeln = lauf.effekte.wackeln {
            return CGFloat(sin(lauf.effektZeit * 115) * wackeln.anteil * wackeln.staerke * 2.2)
        }
        guard let laufend = lauf.spiel, let wackeln = laufend.effekte.wackeln else { return 0 }
        return CGFloat(sin(laufend.effektZeit * 115) * wackeln.anteil * wackeln.staerke * 2.2)
    }

    /// Drags inside the playfield use the field's own frame: the Mac sheet is narrower than the screen.
    /// A touch or click acts the moment it lands: the flap (and the defence's extra shot) fire on touch-down. Waiting
    /// for the release, as before, added the whole tap duration (typically 60–120 ms) to every flap.
    func ziehen(in feld: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { wert in
                if !beruehrt {
                    beruehrt = true
                    if modusNimmtTipp { tippen() }
                }
                guard lauf.modus != .flug else { return }
                if lauf.modus.zieltSenkrecht {
                    // Schwarm and Gewölbe: a stick around the touch-down point, so the finger never covers Plingy
                    // and a small thumb movement is a precise, proportional direction.
                    stickStart = wert.startLocation
                    stickPunkt = wert.location
                    steuerung.stick = PlingySteuerung.stickRichtung(dx: wert.location.x - wert.startLocation.x,
                                                                    dy: wert.location.y - wert.startLocation.y)
                } else {
                    // Paddles stay directly under the finger or the pointer.
                    zielX = ziel(bei: wert.location.x, in: feld)
                }
            }
            .onEnded { _ in
                beruehrt = false
                steuerung.stick = nil
                stickStart = nil
                stickPunkt = nil
            }
    }

    /// The 100 × 180 field, centred and aspect-true.
    func feldRahmen(in groesse: CGSize) -> CGRect {
        let faktor = min(groesse.width / PlingySpiel.feldBreite, groesse.height / PlingySpiel.feldHoehe)
        let breite = PlingySpiel.feldBreite * faktor
        let hoehe = PlingySpiel.feldHoehe * faktor
        return CGRect(x: (groesse.width - breite) / 2, y: (groesse.height - hoehe) / 2,
                      width: breite, height: hoehe)
    }

    // MARK: Interpolation

    /// Leftover real time since the last fixed step: drawing adds `velocity × rest`, so the picture is as current as
    /// the frame even though the simulation only moves in 1/120 s steps.
    var rest: Double { min(lauf.spiel?.restzeit ?? 0, PlingySpiel.festerSchritt) }

    func vorschau(_ wert: Double, _ geschwindigkeit: Double) -> Double { wert + geschwindigkeit * rest }

    // MARK: Input and rules

    func tippen() {
        #if LABOR
        let beginn = PlingyLaborMessung.jetzt
        defer { if PlingyLaborMessung.aktiv { PlingyLaborMessung.shared.tipp(beginn: beginn) } }
        #endif
        switch lauf.zustand {
        case .bereit, .pausiert:
            if let stand = fortsetzbar { fortsetzen(stand) } else { starten() }
        case .vorbei:
            // A short breath after the end, so the tap that lost the last life does not start the next run at once.
            if ProcessInfo.processInfo.systemUptime - endeSeit > 0.8 { starten() }
        case .wechsel, .bilanz:
            break
        case .laeuft:
            if modusNimmtTipp { klappeAnforderung = true }
        }
    }

    /// Whether a tap or a click acts in the running mode (flap, extra shot); each mode answers in its own file.
    private var modusNimmtTipp: Bool {
        switch lauf.modus {
        case .flug: flugNimmtTipp
        case .abwehr: abwehrNimmtTipp
        case .durchbruch: durchbruchNimmtTipp
        case .schwarm: schwarmNimmtTipp
        case .duell: duellNimmtTipp
        case .gewoelbe: gewoelbeNimmtTipp
        case .turmwacht: turmwachtNimmtTipp
        case .kartenzug: kartenzugNimmtTipp
        }
    }

    func takten(dt: Double) {
        guard !pausiert, !labSteht, imLauf else { return }
        #if LABOR
        let beginn = PlingyLaborMessung.jetzt
        let verbraucht = klappeAnforderung
        defer { if PlingyLaborMessung.aktiv { PlingyLaborMessung.shared.takt(beginn: beginn, verbrauchtTipp: verbraucht) } }
        #endif
        #if LABOR
        if laborLebt, liveBotHandelt(dt: dt) { return }
        #endif
        steuern(dt: dt)
        var eingabe = PlingyEingabe(tipp: klappeAnforderung || autopilotTipp())
        if let ziel = zielX ?? autopilotZiel() { eingabe.zielX = ziel }
        eingabe.zielY = zielY ?? autopilotZielY()
        let lebenVorher = lebenImModus
        let modusVorher = lauf.modus
        // A cut can also start from a button (Duell); the snapshot is taken before the first step that moves it on.
        #if LABOR
        let t0 = PlingyLaborMessung.jetzt
        #endif
        wechselBildMerken()
        lauf.schritt(dt: dt, eingabe: eingabe)
        #if LABOR
        let t1 = PlingyLaborMessung.jetzt
        #endif
        wechselBildMerken()
        if lauf.wechsel == nil { wechselAlt = nil; wechselNeu = nil }
        klappeAnforderung = false
        #if LABOR
        let t2 = PlingyLaborMessung.jetzt
        #endif
        ereignisseVerarbeiten()
        #if LABOR
        let t3 = PlingyLaborMessung.jetzt
        if PlingyLaborMessung.aktiv, verbraucht || t3 - beginn > 0.004 {
            print(String(format: "plingy.taktteile tipp=%d modus=%@ ereignisliste=%@ schritt=%.3f merken=%.3f ereignisse=%.3f",
                         verbraucht ? 1 : 0, lauf.modus.rawValue, PlingyLaborMessung.shared.letzteEreignisse,
                         (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000))
        }
        #endif

        // The classic modes report a lost life as an event; the new modes are compared here.
        if !lauf.modus.istBestand, lauf.modus == modusVorher, lauf.wechsel == nil, lebenImModus < lebenVorher {
            PlingyToene.shared.spiele(.leben)
            PlingyHaptik.absturz()
            ansage(PlingyText.format("plingy.ansage.leben", "\(lebenImModus)"))
        }
        if lauf.modus != zuletztGesehenerModus {
            zuletztGesehenerModus = lauf.modus
            zielY = nil
            steuerung.loslassen()
            letzteSteuerPosition = nil
            if musikAn { PlingyMusik.shared.wechsle(zu: lauf.modus) }
        }
        #if LABOR
        if PlingyLaborMessung.tastenprobe { PlingyLaborMessung.shared.position(x: bewegtX, y: bewegtY) }
        if PlingyLaborMessung.aktiv, PlingyLaborMessung.jetzt - beginn > 0.004 {
            print(String(format: "plingy.langertakt gesamt=%.3f modus=%@ wechsel=%d", (PlingyLaborMessung.jetzt - beginn) * 1000,
                         lauf.modus.rawValue, lauf.wechsel == nil ? 0 : 1))
        }
        #endif
        // Alle zwei Sekunden Spielzeit nachsehen, ob das andere Gerät denselben Lauf fortsetzt.
        fremdPruefungIn -= dt
        if fremdPruefungIn <= 0 {
            fremdPruefungIn = 2
            fremdenStandPruefen()
        }
        #if LABOR
        if tasten, Int((lauf.spiel?.zeit ?? lauf.effektZeit) * 60) % 30 == 0 {
            print("plingy.lauf modus=\(lauf.modus.rawValue) x=\(bewegtX)")
        }
        if CommandLine.arguments.contains("--bildtakt") {
            let jetzt = ProcessInfo.processInfo.systemUptime
            _ = bildtakt.messen(jetzt: jetzt)
            if bildtakt.anzahl % 120 == 0 {
                print("plingy.bildtakt mittel=\(String(format: "%.2f", bildtakt.mittel * 1000))ms "
                      + "groesster=\(String(format: "%.2f", bildtakt.groesster * 1000))ms "
                      + "stoerungen=\(bildtakt.stoerungen)")
            }
        }
        #endif
    }

    /// Keeps the run of the first half of a cut, so the second half can fade the old mode out.
    func wechselBildMerken() {
        if let wechsel = lauf.wechsel, !wechsel.umgeschaltet, wechselAlt == nil {
            wechselAlt = lauf
            wechselNeu = lauf.wechselVorschau()
        }
    }

    /// „Mac“ oder „iPhone“, as the shared best result names it.
    var geraetTyp: PlingyBestwertEintrag.Geraet {
        #if os(macOS)
        .mac
        #else
        .iPhone
        #endif
    }

    var spielstandGeraet: PlingySpielstand.Geraet {
        #if os(macOS)
        .mac
        #else
        .iPhone
        #endif
    }
}

#Preview("Start") {
    PlingySpielView(labor: .start).frame(width: 420, height: 720)
}

#Preview("Abwehr") {
    PlingySpielView(labor: PlingyLabor(rawValue: "abwehr")).frame(width: 420, height: 720)
}
