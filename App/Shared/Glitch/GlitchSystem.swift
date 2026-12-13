import CoreGraphics
import Foundation
import MNMatrix
import Observation

/// One running rift. Pure value that stays the same from start to end; its frames live in `GlitchSystem`.
struct GlitchRissBild: Equatable {
    var samen: UInt32
    var stark: Bool
    /// Vertical position of the two bars as a share of the height.
    var balkenHoehen: [CGFloat]
    var variante: GlitchVariante = .riss
    /// Scales every offset of this rift.
    var staerke: CGFloat = 1

    /// True when this block takes part. `anteil` is the expected share of all blocks.
    func trifft(_ id: String, anteil: Double) -> Bool {
        GlitchSystem.hash(id, samen) % 1000 < UInt32(anteil * 1000)
    }

    /// Full offset of a block, between ±8 and ±25 points as in the design at strength 1; nil for a block that takes no part.
    func weite(fuer id: String, anteil: Double, faktor: CGFloat = 1) -> CGFloat? {
        guard trifft(id, anteil: anteil) else { return nil }
        let wert = GlitchSystem.hash(id, samen &+ 1)
        let richtung: CGFloat = wert & 1 == 0 ? -1 : 1
        return richtung * CGFloat(8 + wert % 18) * faktor * staerke
    }
}

/// The central control of all glitch events: shared lock, chance, cancellation.
/// Continuous effects run on `takt`; every event goes through `ausloesen`.
@Observable
final class GlitchSystem {
    enum Ereignis: CaseIterable {
        case chatwechsel, druck, senden, hover, selbst, ankunft, logo, fokus, eingang, schrift

        var gewicht: Double {
            switch self {
            case .chatwechsel: GlitchVorgaben.gewichtChatwechsel
            case .druck: GlitchVorgaben.gewichtDruck
            case .senden: GlitchVorgaben.gewichtSenden
            case .hover: GlitchVorgaben.gewichtHover
            case .fokus: 0.5
            case .eingang: 0.9
            case .selbst, .ankunft, .logo, .schrift: 1
            }
        }
    }

    static let shared: GlitchSystem = {
        #if DEBUG
        // Lab only: a fixed seed repeats the same rifts, so two builds are measured on equal ground.
        if let samen = ProcessInfo.processInfo.environment["MN_LABOR_GLITCH_SAMEN"].flatMap(UInt32.init) {
            return GlitchSystem(zufall: GlitchSamenZufall(samen))
        }
        #endif
        return GlitchSystem()
    }()
    /// Upper bound of `verlauf`.
    static let verlaufGrenze = 512

    /// The running rift, if any. The frames below are separate: each one reaches only the views that really use it.
    private(set) var riss: GlitchRissBild?
    /// Who the latest rift hits. It stays after the rift, when `rissBlockAnteil` is 0 anyway: a block the rift spared
    /// then pays for the rift's start only. Blocks read it through `rissVersatz`.
    private(set) var rissMuster: GlitchRissBild?
    /// Current share of the random block offset. Read through `rissVersatz`.
    private(set) var rissBlockAnteil: CGFloat = 0
    /// Offset of the lower headline half.
    private(set) var rissTitelVersatz: CGFloat = 0
    /// Horizontal offset of the rift bars; nil once they are gone.
    private(set) var rissBalkenVersatz: CGFloat?
    /// Offset of separators and header tiles.
    private(set) var rissKopfVersatz: CGFloat = 0
    /// Offset of the headline's color ghosts.
    private(set) var rissKanalVersatz: CGFloat = 0
    /// Who the running rift marks in the list and among the photo strips; nil at rest. Bubbles never read it.
    private(set) var stoerMuster: GlitchRissBild?
    /// Current share of the row offset. Read through `zeilenStoerung`.
    private(set) var stoerAnteil: CGFloat = 0
    /// The writing of the empty-state title for the running frame; nil at rest. `GlitchSchriftTitel` reads it.
    private(set) var schriftBild: GlitchSchriftBild?

    @ObservationIgnored let ruhig: RuhigeDarstellung
    @ObservationIgnored let takt: GlitchTaktgeber
    /// The chosen strength; every rift and every tile mass multiplies its offsets with it.
    @ObservationIgnored let staerkeStand: GlitchStaerkeStand
    @ObservationIgnored private let zufall: GlitchZufall
    @ObservationIgnored private let selbstErlaubt: Bool

    @ObservationIgnored private var sperreBis = -Double.infinity
    @ObservationIgnored private var laeufe: [Int: () -> Void] = [:]
    @ObservationIgnored private var naechsterLauf = 0
    @ObservationIgnored private var selbstPlan: Int?
    @ObservationIgnored private var fokussierteFelder: Set<AnyHashable> = []
    @ObservationIgnored private var letzteAnkunft: String?
    @ObservationIgnored private var letzterAnschlag = -Double.infinity
    @ObservationIgnored private var regie = GlitchRegie()
    /// Waiting for a living window: work that must not run, nor wake the clock, while every window is hidden.
    /// Keyed so the owner can take its entry back when it goes away before a window lives again.
    @ObservationIgnored private var beiBelebung: [Int: () -> Void] = [:]
    @ObservationIgnored private var naechsteBelebung = 0
    /// Rifts still to come in the running burst; 0 means the next wait begins a calm phase.
    @ObservationIgnored private var ausbruchRest = 0
    /// True for the whole drag or momentum phase. A running phase blocks every trigger, not just a fixed time.
    @ObservationIgnored private var scrollAktiv = false
    /// Short rest after a scroll phase ended; a moving long list pushes it forward.
    @ObservationIgnored private var scrollBis = -Double.infinity
    /// Stretches every one-shot effect. Only the lab sets it, to photograph a single step.
    @ObservationIgnored var zeitdehnung = 1.0

    /// Times of the latest accepted events, for tests and the lab.
    @ObservationIgnored private(set) var verlauf: [(zeit: Double, ereignis: Ereignis)] = []
    /// The latest rifts, for tests and the lab.
    @ObservationIgnored private(set) var rissVerlauf: [(zeit: Double, variante: GlitchVariante, staerke: CGFloat)] = []
    /// Number of currently running one-shot effects.
    var laufendeEffekte: Int { laeufe.count }
    /// True while the plan holds a self-triggered rift.
    var selbstRissGeplant: Bool { selbstPlan != nil }

    init(ruhig: RuhigeDarstellung = .shared, uhr: GlitchUhr = GlitchSystemUhr(), zufall: GlitchZufall = GlitchSystemZufall(),
         selbstRiss: Bool = true, staerke: GlitchStaerkeStand = .shared) {
        self.ruhig = ruhig
        self.zufall = zufall
        self.staerkeStand = staerke
        selbstErlaubt = selbstRiss
        takt = GlitchTaktgeber(uhr: uhr)
        takt.spurenLaufen = !ruhig.istAktiv
        ruhig.beiAenderung = { [weak self] aktiv in self?.ruhigGeaendert(aktiv) }
    }

    // MARK: Ereignisse

    /// The single gate of all events: calm mode, the event's own window, shared lock, chance. Returns true when the
    /// effect may run. `fensterLebendig` comes from `@GlitchFensterAktiv` in the triggering view: effect layers of
    /// other windows say nothing about it, and an open but inactive settings window must not silence the main window.
    @discardableResult
    func ausloesen(_ ereignis: Ereignis, fensterLebendig: Bool) -> Bool {
        guard !ruhig.istAktiv, fensterLebendig else { return false }
        // One gate for every trigger: a running scroll phase and the short rest after it stay quiet.
        guard !scrollAktiv, takt.jetzt >= scrollBis else { return false }
        let jetzt = takt.jetzt
        guard jetzt >= sperreBis else { return false }
        guard ereignis.gewicht >= 1 || zufall.naechste() < ereignis.gewicht else { return false }
        sperreBis = jetzt + GlitchVorgaben.sperre
        verlauf.append((jetzt, ereignis))
        if verlauf.count > Self.verlaufGrenze { verlauf.removeFirst() }
        return true
    }

    /// The rift as a view should see it: nothing in a still view, which then also stays out of the rift's updates.
    func riss(still: Bool) -> GlitchRissBild? { still ? nil : riss }

    /// Current offset of a block. Only a block the rift hits reads the frames, so all others skip the rift's steps.
    func rissVersatz(fuer id: String, anteil: Double, faktor: CGFloat = 1, still: Bool) -> CGFloat {
        guard !still, let weite = rissMuster?.weite(fuer: id, anteil: anteil, faktor: faktor) else { return 0 }
        return weite * rissBlockAnteil
    }

    /// True for a strong rift; only the bubble edges tell the two apart.
    func rissStark(still: Bool) -> Bool { !still && rissMuster?.stark == true }

    /// Offset of a bubble edge. A channel drift reaches most bubbles and swings further.
    func kantenVersatz(fuer id: String, still: Bool) -> CGFloat {
        let kanal = !still && rissMuster?.variante == .kanal
        let anteil = kanal ? GlitchVorgaben.kanalAnteil : rissStark(still: still) ? 0.5 : 0.25
        return rissVersatz(fuer: id, anteil: anteil, faktor: kanal ? GlitchVorgaben.kanalFaktor : 1, still: still)
    }

    /// The mark of a list row during a rift, nil for a row the rift spares. Only marked rows read the steps.
    /// An active row keeps its fill: its text is readable only on that.
    func zeilenStoerung(fuer id: String, aktiv: Bool = false, still: Bool) -> (variante: GlitchVariante, dx: CGFloat)? {
        guard !still, let muster = stoerMuster, !(aktiv && muster.variante == .ausfall),
              let weite = muster.weite(fuer: id + ".zeile", anteil: GlitchVorgaben.zeilenAnteil) else { return nil }
        return (muster.variante, weite * stoerAnteil)
    }

    /// True while a photo strip has dropped out.
    func rissAusfall(fuer id: String, still: Bool) -> Bool {
        guard !still, let muster = stoerMuster, muster.variante == .ausfall || muster.variante == .lawine else { return false }
        return muster.trifft(id, anteil: GlitchVorgaben.ausfallAnteil) && stoerAnteil != 0
    }

    func rissKopfVersatz(still: Bool) -> CGFloat { still ? 0 : rissKopfVersatz }

    func rissKanalVersatz(still: Bool) -> CGFloat { still ? 0 : rissKanalVersatz }

    /// Current offset of the lower headline half, without touching the block frames.
    func rissTitelVersatz(still: Bool) -> CGFloat { still ? 0 : rissTitelVersatz }

    /// An arrival plays once per message, also when its row leaves the screen and comes back.
    func ankunftBeanspruchen(_ id: String) -> Bool {
        guard id != letzteAnkunft else { return false }
        letzteAnkunft = id
        return true
    }

    /// Chat switch: rift with weight 0.7.
    func chatGewechselt(fensterLebendig: Bool) {
        if ausloesen(.chatwechsel, fensterLebendig: fensterLebendig) { rissAbspielen(stark: true) }
    }

    /// A message was sent. The arrival runs without chance but under the shared lock; the send jitter belongs to the
    /// same event and takes no second lock.
    func gesendet(fensterLebendig: Bool) -> (ankunft: Bool, jitter: Bool) {
        guard ausloesen(.ankunft, fensterLebendig: fensterLebendig) else { return (false, false) }
        return (true, zufall.naechste() < Ereignis.senden.gewicht)
    }

    /// Plays a one-shot effect. The sink gets every frame and is reset to rest on the end, on `abbrechen` or on `stoppen`.
    @discardableResult
    func abspielen<Wert>(_ ablauf: GlitchAblauf<Wert>, _ senke: @escaping (Wert) -> Void) -> Int {
        naechsterLauf += 1
        let id = naechsterLauf
        var plaene: [Int] = []
        let beenden: () -> Void = { [weak self] in
            plaene.forEach { self?.takt.stornieren($0) }
            senke(ablauf.ruhe)
        }
        laeufe[id] = beenden
        senke(ablauf.bilder[0])
        for index in 1 ..< ablauf.bilder.count {
            plaene.append(takt.planen(in: ablauf.bildDauer * Double(index) * zeitdehnung) { senke(ablauf.bilder[index]) })
        }
        plaene.append(takt.planen(in: ablauf.dauer * zeitdehnung) { [weak self] in self?.laeufe[id]?() ; self?.laeufe[id] = nil })
        return id
    }

    func stoppen(_ id: Int) {
        laeufe.removeValue(forKey: id)?()
    }

    /// Stops everything at once: planned frames, running effects and the rift. Synchronous.
    func abbrechen() {
        let offen = laeufe
        laeufe.removeAll()
        offen.values.forEach { $0() }
        takt.alleStornieren()
        selbstPlan = nil
        ausbruchRest = 0
        scrollAktiv = false
        scrollBis = -.infinity
        riss = nil
        rissMuster = nil
        stoerMuster = nil
        schriftBild = nil
    }

    // MARK: Eingabe

    /// An input field got or lost focus. Fields count separately, so one that disappears leaves the others alone.
    /// A fresh focus is a visible change and may start one short rift; while typing it stays quiet.
    func eingabeFokus(_ fokus: Bool, feld: AnyHashable = "feld", fensterLebendig: Bool = true) {
        let neu = fokus && !fokussierteFelder.contains(feld)
        if fokus { fokussierteFelder.insert(feld) } else { fokussierteFelder.remove(feld) }
        if fokussierteFelder.isEmpty, self === Self.shared { TippAktivitaet.shared.beenden() }
        if neu, ausloesen(.fokus, fensterLebendig: fensterLebendig) { rissAbspielen(stark: false) }
    }

    /// One run of the empty state's writing: single letters in other fonts, or a scramble of the whole line. Both take
    /// the shared lock like every other event, so a font run never loads the screen together with a logo rift.
    @discardableResult
    func schriftAbspielen(_ text: String, scramble: Bool, fensterLebendig: Bool) -> Bool {
        guard ausloesen(.schrift, fensterLebendig: fensterLebendig) else { return false }
        let ablauf = scramble
            ? GlitchScramble.schriftAblauf(text) { [zufall] in zufall.naechste() }
            : GlitchSchriftAblauf.springen(text) { [zufall] in zufall.naechste() }
        abspielen(ablauf) { [weak self] bild in self?.schriftBild = bild }
        return true
    }

    /// A new message arrived in a visible place (list or open chat). One short burst, under the shared lock.
    /// Quiet while the user is actively typing, like `.selbst`, so incoming messages in another chat do not tear
    /// the UI mid-keystroke.
    func nachrichtEingegangen(fensterLebendig: Bool) {
        guard !tipptGerade, ausloesen(.eingang, fensterLebendig: fensterLebendig) else { return }
        rissAbspielen(stark: false)
    }

    /// A long list started or stopped moving. The whole phase blocks every trigger, not just a fixed time;
    /// after it ends, a short rest keeps the list still. `aktiv` comes from the list's own scroll phase.
    func scrollt(_ aktiv: Bool) {
        ScrollActivity.shared.setzen(aktiv)
        if aktiv {
            scrollAktiv = true
            if let plan = selbstPlan {
                takt.stornieren(plan)
                selbstPlan = nil
            }
        } else {
            scrollAktiv = false
            scrollBis = takt.jetzt + GlitchVorgaben.scrollRuhe
            if selbstPlan == nil, takt.hatLebendige, !ruhig.istAktiv {
                selbstRissPlanen()
            }
        }
    }

    /// Call on every text change of an input field; self-triggered and incoming rifts pause during typing, and the
    /// inbox briefly defers room-list redraws so background sync bursts stay out of the way.
    func tippenNotiert() {
        letzterAnschlag = takt.jetzt
        if self === Self.shared { TippAktivitaet.shared.notieren() }
    }

    var tipptGerade: Bool {
        !fokussierteFelder.isEmpty && takt.jetzt - letzterAnschlag < GlitchVorgaben.tippenRuhe
    }

    // MARK: Selbstauslöser

    /// Call when liveness of a receiver changed. Starts or stops the plan of the self-triggered rift.
    /// A moving list keeps its pause: a liveness change must not plan a rift during the phase.
    func lebendigkeitGeaendert() {
        takt.neuPlanen()
        if takt.hatLebendige, !beiBelebung.isEmpty {
            let wartend = beiBelebung.sorted { $0.key < $1.key }
            beiBelebung = [:]
            wartend.forEach { $0.value() }
        }
        // The scroll phase itself schedules nothing; `scrollt(false)` resumes the plan afterwards.
        guard !scrollAktiv else { return }
        if takt.hatLebendige, !ruhig.istAktiv {
            if selbstPlan == nil { selbstRissPlanen() }
        } else if let plan = selbstPlan {
            takt.stornieren(plan)
            selbstPlan = nil
        }
    }

    /// Runs `aktion` once a window is on screen and active again, at once if one is now. Until then it holds no timer.
    /// Returns the id of the waiting entry for `belebungStornieren`, nil when it ran at once.
    @discardableResult func sobaldLebendig(_ aktion: @escaping () -> Void) -> Int? {
        if takt.hatLebendige {
            aktion()
            return nil
        }
        naechsteBelebung += 1
        beiBelebung[naechsteBelebung] = aktion
        return naechsteBelebung
    }

    /// Takes a waiting entry back, so a view that went away is not called once a window lives again.
    func belebungStornieren(_ id: Int) {
        beiBelebung[id] = nil
    }

    /// Number of actions waiting for a living window; for tests.
    var wartetAufBelebung: Int { beiBelebung.count }

    private func selbstRissPlanen() {
        guard selbstErlaubt else { return }
        selbstPlan = takt.planen(in: naechsterAbstand()) { [weak self] in self?.selbstRissFaellig() }
    }

    /// Two shapes instead of one even pulse: a short run of hard rifts (1.1–2.4 s apart) after a calm gap.
    private func naechsterAbstand() -> Double {
        if ausbruchRest == 0, zufall.naechste() < GlitchVorgaben.ausbruchAnteil {
            ausbruchRest = GlitchVorgaben.ausbruchZusatz.lowerBound
                + Int(zufall.naechste() * Double(GlitchVorgaben.ausbruchZusatz.count))
            return zufall.bereich(GlitchVorgaben.ausbruchAbstand.lowerBound, GlitchVorgaben.ausbruchAbstand.upperBound)
        }
        if ausbruchRest > 0 {
            return zufall.bereich(GlitchVorgaben.ausbruchAbstand.lowerBound, GlitchVorgaben.ausbruchAbstand.upperBound)
        }
        return GlitchRegie.warten(zufall)
    }

    private func selbstRissFaellig() {
        selbstPlan = nil
        guard !ruhig.istAktiv, takt.hatLebendige else { return }
        // A moving list gets no new bursts. During a phase nothing is planned; after it, a short rest remains.
        guard !scrollAktiv, takt.jetzt >= scrollBis else {
            if !scrollAktiv {
                selbstPlan = takt.planen(in: 0.4) { [weak self] in self?.selbstRissFaellig() }
            }
            return
        }
        // The guard above already found a living window.
        if zeitdehnung == 1, !tipptGerade, ausloesen(.selbst, fensterLebendig: true) {
            rissAbspielen(stark: ausbruchRest > 0)
            if ausbruchRest > 0 { ausbruchRest -= 1 }
        }
        selbstRissPlanen()
    }

    // MARK: Riss

    /// Plays the rift. Only for callers that already passed `ausloesen`. `variante` overrides the pick; only the lab does.
    func rissAbspielen(stark: Bool, variante vorgabe: GlitchVariante? = nil) {
        let variante = vorgabe ?? regie.waehlen(zufall)
        // The chosen level multiplies every rift; the director's own spread stays as designed.
        let staerke = GlitchRegie.staerke(zufall) * staerkeStand.faktor
        let samen = UInt32(zufall.naechste() * Double(UInt32.max))
        let bild = GlitchRissBild(samen: samen, stark: stark,
                                  balkenHoehen: [zufall.bereich(0.02, 0.94), zufall.bereich(0.02, 0.94)].map { CGFloat($0) },
                                  variante: variante, staerke: staerke)
        let dauer = zufall.bereich(variante.dauer.lowerBound, variante.dauer.upperBound)
        rissVerlauf.append((takt.jetzt, variante, staerke))
        if rissVerlauf.count > Self.verlaufGrenze { rissVerlauf.removeFirst() }
        riss = bild
        // A variant without blocks leaves every bubble alone: the old pattern stays, its share is 0.
        if variante.bewegtBloecke { rissMuster = bild }
        stoerMuster = bild
        spielen(variante, staerke: staerke, dauer: dauer)
        let stuecke = GlitchStoerPlaner.stuecke(variante, staerke: staerke, samen: samen)
        let schritte = GlitchAblauf<Int?>(dauer: dauer, bilder: (0 ..< variante.schritte).map { $0 }, ruhe: nil)
        abspielen(schritte) { [weak self] schritt in
            self?.stoerAnteil = schritt.map { $0 % 2 == 0 ? 1 : -0.6 } ?? 0
            self?.takt.stoerungMelden(stuecke, schritt: schritt)
            if schritt == nil {
                self?.riss = nil
                self?.stoerMuster = nil
            }
        }
    }

    /// The parts of a rift that reach SwiftUI views. Each runs only when the variant uses it.
    private func spielen(_ variante: GlitchVariante, staerke: CGFloat, dauer: Double) {
        let staffel = { (werte: [CGFloat], laenge: Double) in
            GlitchAblauf<CGFloat>(dauer: laenge, bilder: werte.map { $0 * staerke }, ruhe: 0)
        }
        // The design's rift keeps its fixed timing; the headline ends a little before the blocks.
        let linien = variante == .riss ? GlitchVorgaben.rissLinienDauer : dauer
        abspielen(staffel(variante.titel, linien)) { [weak self] wert in self?.rissTitelVersatz = wert }
        if variante.hatBalken {
            abspielen(GlitchAblauf(dauer: linien, bilder: GlitchVorgaben.rissBalken.bilder, ruhe: nil)) { [weak self] wert in self?.rissBalkenVersatz = wert }
        }
        if variante.bewegtBloecke {
            abspielen(GlitchAblauf(dauer: dauer, bilder: variante.bloecke, ruhe: 0)) { [weak self] wert in self?.rissBlockAnteil = wert }
        }
        if !variante.kopf.isEmpty {
            abspielen(staffel(variante.kopf, dauer)) { [weak self] wert in self?.rissKopfVersatz = wert }
        }
        if !variante.kanal.isEmpty {
            abspielen(staffel(variante.kanal, dauer)) { [weak self] wert in self?.rissKanalVersatz = wert }
        }
    }

    private func ruhigGeaendert(_ aktiv: Bool) {
        takt.spurenLaufen = !aktiv
        if aktiv { abbrechen() }
        lebendigkeitGeaendert()
    }

    // MARK: Hilfen

    /// FNV-1a: stable across launches, unlike `Hasher`.
    nonisolated static func hash(_ text: String, _ samen: UInt32) -> UInt32 {
        var wert: UInt32 = 2_166_136_261 ^ samen
        for byte in text.utf8 { wert = (wert ^ UInt32(byte)) &* 16_777_619 }
        return wert
    }
}
