import Foundation
import MNCore
#if canImport(AVFoundation)
import AVFoundation
#endif
#if os(iOS)
import UIKit
#endif

/// The game's tones: one short, pixel-family sound per event, rendered from `SourceArt/Sounds/rezepte-plingy.json` to
/// `App/Shared/Sounds/ton-plingy-*.caf`.
///
/// They play through one running `AVAudioEngine` with a player node and a decoded PCM buffer per tone. A tap only
/// schedules that buffer (microseconds). The former `AVAudioPlayer` path rewound and restarted its audio queue on the
/// main thread for every event: 10–20 ms per flap on the Mac lab, the hitch players felt while tapping (measured with
/// `--tippprobe`, see `plingy-spielgefuehl.ergebnis.md`). A tone that repeats interrupts itself, as before.
///
/// The in-game switch is its own setting (`messingno.plingy.ton`); „Ruhige Darstellung“ never silences it.
@MainActor
final class PlingyToene {
    enum Ton: String, CaseIterable {
        case start
        case fluegel
        case schlag
        case schlaeger
        case ziegel
        case harterZiegel = "hart"
        case zerbricht
        case powerup
        case funke
        case kombo
        case leben
        case bosstreffer
        case bossbesiegt
        case wechsel
        case ende
        case bestwert
        // Die Töne für die Inhalte der Modi (T1, `SourceArt/Sounds/plingy-umfang`), gespielt über `PlingyEreignis.ton`.
        case item
        case itemende
        case schildbruch
        case bossphase
        case sondergegner
        case schluesselwort
        case truhe
        case horde

        var datei: String { "ton-plingy-\(rawValue)" }
    }

    static let schluessel = "messingno.plingy.ton"
    static let shared = PlingyToene()

    /// Default on: a missing value is a player who never touched the switch.
    static var istAn: Bool { UserDefaults.standard.object(forKey: schluessel) as? Bool ?? true }

    private let motor = AVAudioEngine()
    private var knoten: [Ton: (spieler: AVAudioPlayerNode, puffer: AVAudioPCMBuffer)] = [:]
    private var vorbereitet = false

    private init() {}

    #if LABOR
    /// Lab only: tones really scheduled on a running engine, for the feel probe.
    private(set) var gespielt = 0
    var motorLaeuft: Bool { motor.isRunning }
    #endif

    func spiele(_ ton: Ton) {
        guard Self.istAn else { return }
        PlingyKlang.setzeTon(true)
        vorbereiten()
        guard let eintrag = knoten[ton] else { return }
        // A route change or an interruption stops the engine; it restarts on the next tone instead of going silent.
        if !motor.isRunning {
            guard (try? motor.start()) != nil else { return }
        }
        eintrag.spieler.scheduleBuffer(eintrag.puffer, at: nil, options: .interrupts, completionHandler: nil)
        if !eintrag.spieler.isPlaying { eintrag.spieler.play() }
        #if LABOR
        gespielt += 1
        #endif
    }

    /// Stops every tone; the shared audio session is only released when the music is stopped too.
    func anhalten() {
        for (spieler, _) in knoten.values { spieler.stop() }
        if motor.isRunning { motor.pause() }
        PlingyKlang.setzeTon(false)
    }

    /// Starts the engine and every player node ahead of play: the first `play()` of a node costs 5–17 ms on the main
    /// thread (lab probe), so it happens when a run starts or resumes, never inside a frame of the game. Idle nodes
    /// keep running and only output silence until a buffer is scheduled.
    func warmlaufen() {
        guard Self.istAn else { return }
        PlingyKlang.setzeTon(true)
        vorbereiten()
        if !motor.isRunning {
            guard (try? motor.start()) != nil else { return }
        }
        for (spieler, _) in knoten.values where !spieler.isPlaying { spieler.play() }
    }

    /// Decodes every tone once. The game calls it when its view appears, so even the first tap of a run pays nothing.
    func vorbereiten() {
        guard !vorbereitet else { return }
        vorbereitet = true
        let mischer = motor.mainMixerNode
        for ton in Ton.allCases {
            guard let url = Bundle.main.url(forResource: ton.datei, withExtension: "caf"),
                  let datei = try? AVAudioFile(forReading: url),
                  let puffer = AVAudioPCMBuffer(pcmFormat: datei.processingFormat,
                                                frameCapacity: AVAudioFrameCount(datei.length)),
                  (try? datei.read(into: puffer)) != nil else { continue }
            let spieler = AVAudioPlayerNode()
            motor.attach(spieler)
            motor.connect(spieler, to: mischer, format: puffer.format)
            spieler.volume = 0.7
            knoten[ton] = (spieler, puffer)
        }
        motor.prepare()
    }
}

/// The background music: one seamless loop per mode, crossfaded on every mode change. Each loop is an original
/// chiptune sequence (`SourceArt/Sounds/musik-plingy.py`), rendered to `musik-plingy-*.caf`.
///
/// Music sits below the effects (0.28 against 0.7) and has its own switch (`messingno.plingy.musik`). Every player
/// call runs on `PlingyMusikSpieler`'s own serial queue: starting a loop held the main thread for up to ~50 ms, a
/// visible hitch right inside the mode cut (lab probe, `plingy-spielgefuehl.ergebnis.md`).
@MainActor
final class PlingyMusik {
    static let schluessel = "messingno.plingy.musik"
    static let shared = PlingyMusik()

    static var istAn: Bool { UserDefaults.standard.object(forKey: schluessel) as? Bool ?? true }

    private let spieler = PlingyMusikSpieler()
    private var aktuellesStueck: PlingyMusikStueck?
    private var spielt = false

    private init() {}

    /// Starts a loop, or crossfades to it when another one runs.
    func wechsle(zu stueck: PlingyMusikStueck) {
        guard Self.istAn else { return }
        if aktuellesStueck == stueck, spielt { return }
        PlingyKlang.setzeMusik(true)
        aktuellesStueck = stueck
        spielt = true
        spieler.wechsle(zu: stueck.rawValue)
    }

    /// Pauses the loop without losing the mode: coming back resumes the same loop.
    func pausiere() {
        spielt = false
        spieler.pausiere()
    }

    func fortsetzen() {
        guard Self.istAn, let stueck = aktuellesStueck else { return }
        PlingyKlang.setzeMusik(true)
        spielt = true
        spieler.fortsetzen(stueck.rawValue)
    }

    func anhalten() {
        spielt = false
        aktuellesStueck = nil
        spieler.anhalten()
        PlingyKlang.setzeMusik(false)
    }
}

/// The music players behind `PlingyMusik`, used only on their own serial queue (hence `@unchecked Sendable`).
nonisolated final class PlingyMusikSpieler: @unchecked Sendable {
    private let warteschlange = DispatchQueue(label: "org.example.pling.source.plingy.musik", qos: .userInitiated)
    private var spieler: [String: AVAudioPlayer] = [:]
    private var aktuell: AVAudioPlayer?
    private var aktuellerName: String?
    private var vorbereitet = false
    private let lautstaerke: Float = 0.28
    private let blende: TimeInterval = 0.6

    func wechsle(zu name: String) {
        warteschlange.async { [self] in
            vorbereiten()
            guard let neu = spieler[name] else { return }
            if aktuellerName == name, neu.isPlaying { return }
            let alt = aktuell
            neu.currentTime = 0
            neu.volume = 0
            neu.numberOfLoops = -1
            neu.play()
            neu.setVolume(lautstaerke, fadeDuration: blende)
            if let alt, alt !== neu {
                alt.setVolume(0, fadeDuration: blende)
                warteschlange.asyncAfter(deadline: .now() + blende + 0.05) { [self] in
                    if alt !== aktuell { alt.stop() }
                }
            }
            aktuell = neu
            aktuellerName = name
        }
    }

    func pausiere() {
        warteschlange.async { [self] in aktuell?.pause() }
    }

    func fortsetzen(_ name: String) {
        warteschlange.async { [self] in
            if let aktuell { aktuell.play() } else { wechsleSofort(name) }
        }
    }

    func anhalten() {
        warteschlange.async { [self] in
            for klang in spieler.values { klang.stop() }
            aktuell = nil
            aktuellerName = nil
        }
    }

    private func wechsleSofort(_ name: String) {
        vorbereiten()
        guard let neu = spieler[name] else { return }
        neu.currentTime = 0
        neu.volume = lautstaerke
        neu.play()
        aktuell = neu
        aktuellerName = name
    }

    private func vorbereiten() {
        guard !vorbereitet else { return }
        vorbereitet = true
        for stueck in PlingyMusikStueck.allCases {
            guard let url = Bundle.main.url(forResource: stueck.datei, withExtension: "caf"),
                  let klang = try? AVAudioPlayer(contentsOf: url) else { continue }
            klang.numberOfLoops = -1
            klang.volume = lautstaerke
            klang.prepareToPlay()
            spieler[stueck.rawValue] = klang
        }
    }
}

/// Die Musikstücke im Bundle, je eine Schleife `musik-plingy-<Stück>.caf`. Die Liste ist unabhängig von den Modi:
/// Mehrere Modi können sich ein Stück teilen.
nonisolated enum PlingyMusikStueck: String, Sendable, CaseIterable {
    case flug, abwehr, duell, durchbruch

    var datei: String { "musik-plingy-\(rawValue)" }
}

extension PlingyMusik {
    /// Die Musik eines Modus der Runde. Schwarm, Gewölbe, Turmwacht und Kartenzug teilen sich vorerst die
    /// Schleifen der übrigen Modi (Schwarm und Turmwacht wie Abwehr, Gewölbe wie Durchbruch, Kartenzug wie Duell); eigene Stücke kommen mit ihrem Design.
    func wechsle(zu modus: PlingyModus) {
        switch modus {
        case .flug: wechsle(zu: PlingyMusikStueck.flug)
        case .abwehr, .schwarm, .turmwacht: wechsle(zu: PlingyMusikStueck.abwehr)
        case .duell, .kartenzug: wechsle(zu: PlingyMusikStueck.duell)
        case .durchbruch, .gewoelbe: wechsle(zu: PlingyMusikStueck.durchbruch)
        }
    }
}

/// One shared audio session with two owners: tones and music. It opens with the first owner and only closes when both
/// are silent, so switching the tones off never cuts the music.
@MainActor
enum PlingyKlang {
    private static var tonAktiv = false
    private static var musikAktiv = false
    private static var offen = false

    static func setzeTon(_ an: Bool) {
        tonAktiv = an
        pruefe()
    }

    static func setzeMusik(_ an: Bool) {
        musikAktiv = an
        pruefe()
    }

    private static func pruefe() {
        if tonAktiv || musikAktiv {
            guard !offen else { return }
            offen = true
            #if os(iOS)
            // „ambient“: the ring switch silences the game like every other in-app tone.
            try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
        } else {
            guard offen else { return }
            offen = false
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }
}

/// The game's feedback on the phone. Both generators are created once and kept prepared, so a tap never allocates.
@MainActor
enum PlingyHaptik {
    #if os(iOS)
    private static let leicht: UIImpactFeedbackGenerator = {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        return generator
    }()
    private static let schwer: UIImpactFeedbackGenerator = {
        let generator = UIImpactFeedbackGenerator(style: .heavy)
        generator.prepare()
        return generator
    }()
    #endif

    static func schlag() {
        #if os(iOS)
        leicht.impactOccurred()
        leicht.prepare()
        #endif
    }

    static func absturz() {
        #if os(iOS)
        schwer.impactOccurred()
        schwer.prepare()
        #endif
    }
}
