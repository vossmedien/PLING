#if LABOR
import Foundation
#if os(macOS)
import AppKit
#endif

/// Lab only: the feel probe of `--tippprobe` / `--spielmessung <Sekunden>`. It times the real input path (the same
/// `tippen()` a click, a touch or the space bar calls), the main-thread cost of every frame of the game clock and how
/// often the game view rebuilds its body. Nothing here runs in the real app.
///
/// Printed once at the end as `plingy.messung …`; the frame cadence itself comes from the lab's display link
/// (`--messen <s> --bilder`), so the two lines together show hitches, their cause and the input latency.
@MainActor
final class PlingyLaborMessung {
    static let shared = PlingyLaborMessung()

    static var aktiv: Bool { CommandLine.arguments.contains("--tippprobe") || dauer != nil }
    static var tippprobe: Bool { CommandLine.arguments.contains("--tippprobe") }
    /// `--klickprobe`: real mouse-down/up events (90 ms apart) into the game window, through SwiftUI's gesture path.
    static var klickprobe: Bool { CommandLine.arguments.contains("--klickprobe") }
    static var dauer: Double? {
        let argumente = CommandLine.arguments
        guard let stelle = argumente.firstIndex(of: "--spielmessung"), argumente.indices.contains(stelle + 1) else {
            return nil
        }
        return Double(argumente[stelle + 1])
    }

    private var tippKosten: [Double] = []
    private var latenzen: [Double] = []
    private var taktKosten: [Double] = []
    private var bildAbstaende: [Double] = []
    private var tippTaktKosten: [Double] = []
    private var offenerTipp: Double?
    private var letzterTakt: Double?
    private var bodys = 0
    private var start = ProcessInfo.processInfo.systemUptime
    private(set) var gemeldet = false
    /// The 240 Hz tap probe; it stops itself once the report is out.
    var probeTimer: Timer?
    private var druckLatenzen: [Double] = []
    private var letzterDruck: Double?
    var letzterProbeTipp = 0.0
    var botWarten = 0.0
    var letzteEreignisse = ""

    private init() {}

    static var jetzt: Double { ProcessInfo.processInfo.systemUptime }

    func body() { bodys += 1 }

    /// One input event: how long the handler held the main thread.
    func tipp(beginn: Double) {
        let ende = Self.jetzt
        if let druck = letzterDruck {
            druckLatenzen.append(beginn - druck)
            letzterDruck = nil
        }
        tippKosten.append(ende - beginn)
        if offenerTipp == nil { offenerTipp = beginn }
    }

    /// One frame of the game clock: its main-thread cost and, if it consumed an input, the latency since the event.
    func takt(beginn: Double, verbrauchtTipp: Bool) {
        let ende = Self.jetzt
        taktKosten.append(ende - beginn)
        if let letzterTakt { bildAbstaende.append(beginn - letzterTakt) }
        letzterTakt = beginn
        if verbrauchtTipp, let tipp = offenerTipp {
            latenzen.append(beginn - tipp)
            tippTaktKosten.append(ende - beginn)
            offenerTipp = nil
        }
        if let dauer = Self.dauer, !gemeldet, ende - start >= dauer { melden() }
    }

    func neuStart() {
        start = Self.jetzt
        tippKosten.removeAll()
        latenzen.removeAll()
        taktKosten.removeAll()
        bildAbstaende.removeAll()
        tippTaktKosten.removeAll()
        bodys = 0
        letzterTakt = nil
    }

    #if os(macOS)
    /// Clicks the middle of the key window every 0.4 s: mouse down, then up 90 ms later, like a quick real tap.
    func klickprobeStarten() {
        guard Self.klickprobe else { return }
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { self.klicken() }
        }
    }

    private func klicken() {
        guard let fenster = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible),
              let ansicht = fenster.contentView else { return }
        let punkt = NSPoint(x: ansicht.bounds.midX, y: ansicht.bounds.midY)
        func ereignis(_ art: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: art, location: punkt, modifierFlags: [], timestamp: Self.jetzt,
                               windowNumber: fenster.windowNumber, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: art == .leftMouseDown ? 1 : 0)
        }
        guard let runter = ereignis(.leftMouseDown) else { return }
        letzterDruck = Self.jetzt
        NSApp.sendEvent(runter)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            if let hoch = ereignis(.leftMouseUp) { NSApp.sendEvent(hoch) }
        }
    }
    #endif

    // MARK: Key probe (`--tastenprobe`)

    /// `--tastenprobe` holds the right arrow for 0.8 s through real key events and then releases it;
    /// `--wiederholung <verzögerung_ms>,<takt_ms>` adds the system's auto-repeat events in between, as macOS sends them.
    static var tastenprobe: Bool { CommandLine.arguments.contains("--tastenprobe") }
    private var spur: [(zeit: Double, x: Double, y: Double)] = []
    private var tasteRunter: Double?
    private var tasteHoch: Double?
    /// How long the key is held (`--haltezeit`, s); the speed window starts after the run-up (`--fenster`, s).
    private var haltezeit = 0.8

    /// The moving figure's field position in every frame of the probe.
    func position(x: Double, y: Double) {
        guard tasteRunter != nil else { return }
        spur.append((Self.jetzt, x, y))
    }

    #if os(macOS)
    func tastenprobeStarten() {
        guard Self.tastenprobe else { return }
        let argumente = CommandLine.arguments
        var wiederholung: (Double, Double)?
        if let stelle = argumente.firstIndex(of: "--haltezeit"), argumente.indices.contains(stelle + 1),
           let wert = Double(argumente[stelle + 1]) { haltezeit = wert }
        let halten = haltezeit
        if let stelle = argumente.firstIndex(of: "--wiederholung"), argumente.indices.contains(stelle + 1) {
            let teile = argumente[stelle + 1].split(separator: ",").compactMap { Double($0) }
            if teile.count == 2 { wiederholung = (teile[0] / 1000, teile[1] / 1000) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in videoStarten(dauer: halten + 1.6) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            taste(.keyDown, wiederholt: false)
            tasteRunter = Self.jetzt
            if let (verzoegerung, takt) = wiederholung {
                var t = verzoegerung
                while t < halten {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.taste(.keyDown, wiederholt: true) }
                    t += takt
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + halten) {
                self.taste(.keyUp, wiederholt: false)
                self.tasteHoch = Self.jetzt
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + halten + 1.0) { self.tastenAuswerten() }
        }
    }

    /// `--video <pfad>`: records exactly the lab's own window frame (as `bildschirm` does for stills) for the probe.
    func videoStarten(dauer: Double) {
        let argumente = CommandLine.arguments
        guard let stelle = argumente.firstIndex(of: "--video"), argumente.indices.contains(stelle + 1) else { return }
        let liste = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let rahmen = liste.compactMap { info -> CGRect? in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == getpid(),
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"], h > 100 else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }.reduce(CGRect.null) { $0.union($1) }
        guard !rahmen.isNull else { return }
        let prozess = Process()
        prozess.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        prozess.arguments = ["-x", "-v", "-V", String(format: "%.1f", dauer),
                             "-R\(Int(rahmen.minX)),\(Int(rahmen.minY)),\(Int(rahmen.width)),\(Int(rahmen.height))",
                             argumente[stelle + 1]]
        try? prozess.run()
    }

    private func taste(_ art: NSEvent.EventType, wiederholt: Bool) {
        guard let fenster = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        let zeichen = String(UnicodeScalar(UInt16(NSRightArrowFunctionKey)).map(Character.init) ?? " ")
        guard let ereignis = NSEvent.keyEvent(with: art, location: .zero, modifierFlags: [.numericPad, .function],
                                              timestamp: Self.jetzt, windowNumber: fenster.windowNumber,
                                              context: nil, characters: zeichen,
                                              charactersIgnoringModifiers: zeichen, isARepeat: wiederholt,
                                              keyCode: 124) else { return }
        NSApp.sendEvent(ereignis)
    }
    #endif

    /// Latency to the first movement, time to 90 % of the held speed, the speed's evenness while held, and the
    /// stopping distance and time after the release.
    private func tastenAuswerten() {
        guard let runter = tasteRunter, let hoch = tasteHoch, let start = spur.first else {
            print("plingy.tastenprobe keine_spur")
            fflush(stdout)
            return
        }
        let weg = spur.map { (zeit: $0.zeit - runter, d: hypot($0.x - start.x, $0.y - start.y)) }
        var tempo: [(zeit: Double, v: Double)] = []
        for i in 1 ..< weg.count where weg[i].zeit > weg[i - 1].zeit {
            tempo.append((weg[i].zeit, (weg[i].d - weg[i - 1].d) / (weg[i].zeit - weg[i - 1].zeit)))
        }
        // Speed over 50 ms windows, so key-repeat steps show as unevenness and not as single spikes.
        func fenster(_ t: Double) -> Double {
            let a = weg.last { $0.zeit <= t - 0.025 } ?? weg[0]
            let b = weg.last { $0.zeit <= t + 0.025 } ?? weg[0]
            return b.zeit > a.zeit ? (b.d - a.d) / (b.zeit - a.zeit) : 0
        }
        let gehalten = hoch - runter
        let argumente = CommandLine.arguments
        let fensterStart = argumente.firstIndex(of: "--fenster").flatMap { argumente.indices.contains($0 + 1)
            ? Double(argumente[$0 + 1]) : nil } ?? 0.45
        let plateau = stride(from: fensterStart, to: gehalten - 0.03, by: 0.01).map(fenster)
        let mittel = plateau.isEmpty ? 0 : plateau.reduce(0, +) / Double(plateau.count)
        let streuung = plateau.isEmpty || mittel <= 0 ? 0
            : sqrt(plateau.map { ($0 - mittel) * ($0 - mittel) }.reduce(0, +) / Double(plateau.count)) / mittel
        let latenz = weg.first { $0.d > 0.05 }?.zeit ?? -1
        let bis90 = stride(from: 0.0, to: gehalten, by: 0.005).first { fenster($0) >= 0.9 * mittel } ?? -1
        let beimLoslassen = weg.last { $0.zeit <= gehalten }?.d ?? 0
        let ende = weg.last?.d ?? 0
        let letzteBewegung = weg.indices.dropFirst().last { weg[$0].d - weg[$0 - 1].d > 0.01 }.map { weg[$0].zeit }
            ?? gehalten
        print(String(format: "plingy.tastenprobe latenz_ms=%.1f bis90_ms=%.1f tempo=%.1f streuung=%.2f "
                     + "bremsweg=%.2f bremszeit_ms=%.1f weg_gehalten=%.2f",
                     latenz * 1000, bis90 * 1000, mittel, streuung, ende - beimLoslassen,
                     max(0, letzteBewegung - gehalten) * 1000, beimLoslassen))
        fflush(stdout)
    }

    private func melden() {
        gemeldet = true
        let dauer = Self.jetzt - start
        func ms(_ werte: [Double], _ anteil: Double) -> Double {
            let s = werte.sorted()
            guard !s.isEmpty else { return 0 }
            return s[min(s.count - 1, Int(Double(s.count) * anteil))] * 1000
        }
        let stoer = bildAbstaende.filter { $0 > 1.5 / 60 }.count
        print(String(format: "plingy.messung dauer_s=%.1f takte=%d bodys_pro_s=%.1f "
                     + "takt_ms_p50=%.3f takt_ms_p99=%.3f takt_ms_max=%.3f "
                     + "abstand_ms_p50=%.2f abstand_ms_p99=%.2f abstand_ms_max=%.2f stoerungen=%d "
                     + "tipps=%d tipp_ms_p50=%.3f tipp_ms_max=%.3f tipptakt_ms_p50=%.3f tipptakt_ms_max=%.3f "
                     + "latenz_ms_p50=%.2f latenz_ms_max=%.2f toene=%d motor=%d "
                     + "klicks=%d druck_bis_tipp_ms_p50=%.2f druck_bis_tipp_ms_max=%.2f",
                     dauer, taktKosten.count, Double(bodys) / max(dauer, 0.001),
                     ms(taktKosten, 0.5), ms(taktKosten, 0.99), ms(taktKosten, 1),
                     ms(bildAbstaende, 0.5), ms(bildAbstaende, 0.99), ms(bildAbstaende, 1), stoer,
                     tippKosten.count, ms(tippKosten, 0.5), ms(tippKosten, 1),
                     ms(tippTaktKosten, 0.5), ms(tippTaktKosten, 1),
                     ms(latenzen, 0.5), ms(latenzen, 1),
                     PlingyToene.shared.gespielt, PlingyToene.shared.motorLaeuft ? 1 : 0,
                     druckLatenzen.count, ms(druckLatenzen, 0.5), ms(druckLatenzen, 1)))
        fflush(stdout)
    }
}
#endif
