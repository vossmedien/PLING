import CoreFoundation
import CryptoKit
import Foundation
import os

/// Measures a chat switch in the running app, also in the installed release build.
///
/// Always on: one signpost interval per switch (`Chatwechsel`, subsystem `org.example.pling`, category
/// `PointsOfInterest`) from the press in the chat list to the first picture with rows, with an event per step. That
/// costs nothing without an attached Instruments and lines the steps up with a Time Profiler trace.
///
/// Only with `defaults write org.example.pling messingno.messung.chatwechsel -bool true` (read at every switch,
/// no restart): a run-loop observer measures every busy turn of the main thread, and each switch writes one JSON line
/// to `~/Library/Application Support/MessingNo/Messung/chatwechsel.jsonl`, 2.5 s after the press or at the next press.
/// The line holds times and counts only: the room as a short hash, never a name or content.
/// `Scripts/perf/chatwechsel-app.sh` drives the installed app and judges these lines.
@MainActor
public enum Chatwechselmessung {
    public static let schalter = "messingno.messung.chatwechsel"
    /// How long after the press a switch still collects steps and blocks: the first page, the jump to the read
    /// marker and the member lookup (600 ms) all land inside it.
    static let fenster: Duration = .milliseconds(2500)

    private static let signposter = OSSignposter(subsystem: "org.example.pling", category: .pointsOfInterest)

    struct Lauf {
        let raum: String
        let ungelesen: Int
        let start: ContinuousClock.Instant
        let wand: Date
        let intervall: OSSignpostIntervalState
        var schritte: [String: Double] = [:]
        var veroeffentlichungen = 0
        var letzteVeroeffentlichung: Double?
        var startetAnMarke = false
        /// `warm` (the view stayed built, `WarmeChats`), `fenster` (a new view over the remembered rows), `kalt`.
        var art = "kalt"
        var erstesBildOffen = true
    }

    private static var lauf: Lauf?
    /// Body runs per view inside the open switch, measurement flag only (`koerper`).
    private static var koerperLaeufe: [String: Int] = [:]
    private static var zaehlt = false
    private static var abschluss: Task<Void, Never>?
    private static var waechter: Laufschleifenwaechter?

    /// Starts the run-loop observer ahead of the first switch, so that switch is measured from its own turn too.
    public static func vorbereiten() {
        if UserDefaults.standard.bool(forKey: schalter), waechter == nil { waechter = Laufschleifenwaechter() }
    }

    /// A press in the chat list chose `raum`. Ends the switch before, if it is still open.
    public static func beginne(raum: String, ungelesen: Int, art: String) {
        schliesseAb()
        let intervall = signposter.beginInterval("Chatwechsel", id: signposter.makeSignpostID(),
                                                 "ungelesen \(ungelesen) \(art)")
        // The press arrived at the start of the run-loop turn that runs this: the switch counts from there.
        let start = waechter?.rundeSeit ?? .now
        lauf = Lauf(raum: raum, ungelesen: ungelesen, start: start,
                    wand: Date().addingTimeInterval(-ms(seit: start) / 1000), intervall: intervall, art: art)
        if UserDefaults.standard.bool(forKey: schalter) {
            if waechter == nil { waechter = Laufschleifenwaechter() }
            waechter?.zuruecksetzen()
            koerperLaeufe = [:]
            zaehlt = true
            abschluss = Task { @MainActor in
                try? await Task.sleep(for: fenster)
                guard !Task.isCancelled else { return }
                schliesseAb()
            }
        } else {
            waechter = nil
        }
    }

    /// A step of the open switch, first occurrence only: `zeilen` (rows in the model), `marke` (read marker on
    /// screen), `seite` (an older page arrived).
    public static func schritt(_ name: StaticString, raum: String) {
        guard var aktuell = lauf, aktuell.raum == raum else { return }
        let schluessel = "\(name)"
        guard aktuell.schritte[schluessel] == nil else { return }
        aktuell.schritte[schluessel] = ms(seit: aktuell.start)
        lauf = aktuell
        signposter.emitEvent(name)
    }

    /// A view ran its body inside the open switch: which views a switch really ran, and how often. Costs one flag
    /// check outside a measurement.
    public static func koerper(_ name: StaticString) {
        guard zaehlt else { return }
        koerperLaeufe["\(name)", default: 0] += 1
    }

    /// The model published rows to the view. Counted for every publish inside the window: each one is a layout.
    public static func veroeffentlicht(raum: String, startetAnMarke: Bool) {
        guard var aktuell = lauf, aktuell.raum == raum else { return }
        aktuell.veroeffentlichungen += 1
        aktuell.letzteVeroeffentlichung = ms(seit: aktuell.start)
        aktuell.startetAnMarke = startetAnMarke
        if aktuell.schritte["zeilen"] == nil { aktuell.schritte["zeilen"] = aktuell.letzteVeroeffentlichung }
        lauf = aktuell
        signposter.emitEvent("Veröffentlicht")
    }

    /// The timeline of `raum` drew rows. Called while the view updates; the time is taken one turn of the main
    /// run loop later, after the commit of that update.
    public static func bildMitZeilen(raum: String) {
        guard let aktuell = lauf, aktuell.raum == raum, aktuell.erstesBildOffen else { return }
        lauf?.erstesBildOffen = false
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard var aktuell = lauf, aktuell.raum == raum else { return }
                aktuell.schritte["bild"] = ms(seit: aktuell.start)
                lauf = aktuell
                signposter.endInterval("Chatwechsel", aktuell.intervall)
            }
        }
    }

    private static func schliesseAb() {
        abschluss?.cancel()
        abschluss = nil
        let laeufe = koerperLaeufe
        zaehlt = false
        koerperLaeufe = [:]
        guard let aktuell = lauf else { return }
        lauf = nil
        if aktuell.erstesBildOffen || aktuell.schritte["bild"] == nil {
            signposter.endInterval("Chatwechsel", aktuell.intervall, "ohne Bild")
        }
        guard UserDefaults.standard.bool(forKey: schalter), let waechter else { return }
        let ende = ms(seit: aktuell.start)
        let bloecke = waechter.bloecke(seit: aktuell.start)
        let zeile = Messzeile(raum: kurz(aktuell.raum), zeit: aktuell.wand.timeIntervalSince1970,
                              ungelesen: aktuell.ungelesen, art: aktuell.art,
                              startetAnMarke: aktuell.startetAnMarke,
                              schritte: aktuell.schritte.mapValues(gerundet),
                              veroeffentlichungen: aktuell.veroeffentlichungen,
                              letzteVeroeffentlichung: aktuell.letzteVeroeffentlichung.map(gerundet),
                              fensterMs: gerundet(ende),
                              maxBlockMs: gerundet(bloecke.map(\.dauer).max() ?? 0),
                              koerper: laeufe,
                              bloecke: bloecke.filter { $0.dauer >= 16 }
                                  .map { Messzeile.Block(abMs: gerundet($0.ab), dauerMs: gerundet($0.dauer)) })
        schreibe(zeile)
    }

    struct Messzeile: Encodable {
        struct Block: Encodable { let abMs: Double; let dauerMs: Double }
        let raum: String
        let zeit: Double
        let ungelesen: Int
        let art: String
        let startetAnMarke: Bool
        let schritte: [String: Double]
        let veroeffentlichungen: Int
        let letzteVeroeffentlichung: Double?
        let fensterMs: Double
        let maxBlockMs: Double
        let koerper: [String: Int]
        let bloecke: [Block]
    }

    private static func schreibe(_ zeile: Messzeile) {
        #if DEBUG
        // Lab only: the line also goes to the lab's log, which outlives the lab's throwaway home.
        if let daten = try? JSONEncoder().encode(zeile), let text = String(data: daten, encoding: .utf8) {
            print("chatwechsel.zeile \(text)")
        }
        #endif
        schreibe(zeile, datei: "chatwechsel.jsonl")
    }

    /// One JSON line into `Messung/<datei>` beside the app's data, written off the main thread.
    public static func schreibe<Zeile: Encodable>(_ zeile: Zeile, datei name: String) {
        let kodierer = JSONEncoder()
        kodierer.outputFormatting = [.sortedKeys]
        guard var daten = try? kodierer.encode(zeile) else { return }
        daten.append(0x0A)
        Task.detached(priority: .utility) {
            let ordner = URL.applicationSupportDirectory.appending(path: "MessingNo/Messung", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
            let datei = ordner.appending(path: name)
            if let griff = try? FileHandle(forWritingTo: datei) {
                _ = try? griff.seekToEnd()
                try? griff.write(contentsOf: daten)
                try? griff.close()
            } else {
                try? daten.write(to: datei)
            }
        }
    }

    nonisolated public static func kurz(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    private static func ms(seit start: ContinuousClock.Instant) -> Double {
        let teile = (ContinuousClock.now - start).components
        return Double(teile.seconds) * 1000 + Double(teile.attoseconds) / 1e15
    }

    private static func gerundet(_ wert: Double) -> Double { (wert * 10).rounded() / 10 }
}

/// Every busy turn of the main run loop, from its wake-up (first observer) to its next wait (last observer, after
/// Core Animation's commit and AppKit's display cycle), as in `HauptthreadRuhe`. A turn is what the user feels as one
/// block: no input is handled while it runs.
@MainActor
final class Laufschleifenwaechter {
    struct Block { let ab: Double; let dauer: Double }
    private var wach: ContinuousClock.Instant?
    private var liste: [(ab: ContinuousClock.Instant, dauer: Double)] = []
    private var beobachter: [CFRunLoopObserver] = []

    init() {
        beobachter = [(CFRunLoopActivity.afterWaiting, CFIndex.min), (.beforeWaiting, CFIndex.max)].map { aktivitaet, ordnung in
            let neu = CFRunLoopObserverCreateWithHandler(nil, aktivitaet.rawValue, true, ordnung) { [weak self] _, aktivitaet in
                MainActor.assumeIsolated { self?.melde(aktivitaet) }
            }!
            CFRunLoopAddObserver(CFRunLoopGetMain(), neu, .commonModes)
            return neu
        }
    }

    isolated deinit {
        for neu in beobachter { CFRunLoopRemoveObserver(CFRunLoopGetMain(), neu, .commonModes) }
    }

    func zuruecksetzen() { liste.removeAll(keepingCapacity: true) }

    /// Start of the turn that is running now.
    var rundeSeit: ContinuousClock.Instant? { wach }

    /// Turns of at least 8 ms since `start`, in ms from it. A turn that began before the press counts from its start.
    func bloecke(seit start: ContinuousClock.Instant) -> [Block] {
        liste.compactMap { eintrag in
            let teile = (eintrag.ab - start).components
            let ab = Double(teile.seconds) * 1000 + Double(teile.attoseconds) / 1e15
            return ab + eintrag.dauer >= 0 ? Block(ab: ab, dauer: eintrag.dauer) : nil
        }
    }

    private func melde(_ aktivitaet: CFRunLoopActivity) {
        let jetzt = ContinuousClock.now
        if aktivitaet == .afterWaiting {
            wach = jetzt
        } else if let wach {
            let teile = (jetzt - wach).components
            let dauer = Double(teile.seconds) * 1000 + Double(teile.attoseconds) / 1e15
            if dauer >= 8, liste.count < 4000 { liste.append((wach, dauer)) }
            self.wach = nil
        }
    }
}
