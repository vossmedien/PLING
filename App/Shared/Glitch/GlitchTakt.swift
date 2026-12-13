import Dispatch
import Foundation

/// Random numbers in 0 ..< 1, injectable for tests.
nonisolated protocol GlitchZufall: AnyObject {
    func naechste() -> Double
}

nonisolated extension GlitchZufall {
    func bereich(_ von: Double, _ bis: Double) -> Double { von + naechste() * (bis - von) }
}

nonisolated final class GlitchSystemZufall: GlitchZufall {
    func naechste() -> Double { Double.random(in: 0 ..< 1) }
}

/// Mulberry32 as in the design: identical seeds give identical tile masses on every platform.
nonisolated final class GlitchSamenZufall: GlitchZufall, @unchecked Sendable {
    private var zustand: UInt32

    init(_ samen: UInt32) { zustand = samen }

    func naechste() -> Double {
        zustand = zustand &+ 0x6D2B_79F5
        var t = (zustand ^ (zustand >> 15)) &* (1 | zustand)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

/// Monotonic time and one single wake-up. The system owns exactly one timer; tests use a fake.
protocol GlitchUhr: AnyObject {
    var jetzt: Double { get }
    /// Replaces the pending wake-up.
    func wecken(um zeit: Double, _ aktion: @escaping @MainActor () -> Void)
    func nichtWecken()
}

final class GlitchSystemUhr: GlitchUhr {
    private var timer: DispatchSourceTimer?

    var jetzt: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    func wecken(um zeit: Double, _ aktion: @escaping @MainActor () -> Void) {
        nichtWecken()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // The leeway lets the system bundle wake-ups; 15 ms are below one frame.
        timer.schedule(deadline: .now() + max(0, zeit - jetzt), leeway: .milliseconds(15))
        timer.setEventHandler { MainActor.assumeIsolated { aktion() } }
        timer.resume()
        self.timer = timer
    }

    func nichtWecken() {
        timer?.cancel()
        timer = nil
    }
}

/// Anything that changes with the continuous tracks. Called only when one of its tracks jumps.
protocol GlitchTaktEmpfaenger: AnyObject {
    var spuren: [GlitchSpur] { get }
    /// False while its window is hidden, occluded or inactive: then it causes no wake-ups.
    var istLebendig: Bool { get }
    func takt(_ zeit: Double)
    /// One step of a disturbance, nil at its end. Only `GlitchStoerHost` draws it.
    func stoerung(_ stuecke: [GlitchStoerStueck], schritt: Int?)
}

extension GlitchTaktEmpfaenger {
    func stoerung(_ stuecke: [GlitchStoerStueck], schritt: Int?) {}
}

/// The one central clock. It sleeps until the next real jump of a living receiver or the next planned step;
/// with nothing to do it holds no timer at all.
final class GlitchTaktgeber {
    private struct Eintrag { let id: Int; let zeit: Double; let aktion: () -> Void }
    private final class Schwach { weak var wert: GlitchTaktEmpfaenger?; init(_ w: GlitchTaktEmpfaenger) { wert = w } }

    private let uhr: GlitchUhr
    private var empfaenger: [ObjectIdentifier: Schwach] = [:]
    private var geplant: [Eintrag] = []
    private var naechsteID = 0
    private var generation = 0
    /// False in calm mode: the continuous tracks stop, nothing wakes up.
    var spurenLaufen = true { didSet { neuPlanen() } }
    private(set) var weckungen = 0
    /// Reports the main-thread time of each wake-up; only the lab sets it.
    var dauerMelden: ((Double) -> Void)?

    init(uhr: GlitchUhr) { self.uhr = uhr }

    var jetzt: Double { uhr.jetzt }
    var istGeplant: Bool { naechsteWeckung != nil }
    var hatLebendige: Bool { empfaenger.values.contains { $0.wert?.istLebendig == true } }

    func anmelden(_ neu: GlitchTaktEmpfaenger) {
        empfaenger[ObjectIdentifier(neu)] = Schwach(neu)
        neuPlanen()
    }

    func abmelden(_ alt: GlitchTaktEmpfaenger) {
        empfaenger[ObjectIdentifier(alt)] = nil
        neuPlanen()
    }

    @discardableResult
    func planen(in abstand: Double, _ aktion: @escaping () -> Void) -> Int {
        naechsteID += 1
        geplant.append(Eintrag(id: naechsteID, zeit: uhr.jetzt + abstand, aktion: aktion))
        neuPlanen()
        return naechsteID
    }

    func stornieren(_ id: Int) {
        geplant.removeAll { $0.id == id }
        neuPlanen()
    }

    func alleStornieren() {
        geplant.removeAll()
        generation += 1
        neuPlanen()
    }

    /// Hands a disturbance step to all receivers. Their end reaches hidden windows too, so no piece stays on screen.
    func stoerungMelden(_ stuecke: [GlitchStoerStueck], schritt: Int?) {
        for eintrag in empfaenger.values where schritt == nil || eintrag.wert?.istLebendig == true {
            eintrag.wert?.stoerung(stuecke, schritt: schritt)
        }
    }

    /// Recomputes the single wake-up after any change of receivers, liveness or plan.
    func neuPlanen() {
        if let ziel = naechsteWeckung {
            uhr.wecken(um: ziel) { [weak self] in self?.geweckt() }
        } else {
            uhr.nichtWecken()
        }
    }

    private var naechsteWeckung: Double? {
        let jetzt = uhr.jetzt
        var ziel = geplant.map(\.zeit).min()
        guard spurenLaufen else { return ziel }
        for eintrag in empfaenger.values {
            guard let empfaenger = eintrag.wert, empfaenger.istLebendig else { continue }
            for spur in empfaenger.spuren {
                guard let sprung = spur.naechsterSprung(nach: jetzt) else { continue }
                ziel = min(ziel ?? sprung, sprung)
            }
        }
        return ziel
    }

    private func geweckt() {
        weckungen += 1
        let jetzt = uhr.jetzt
        defer { dauerMelden?(uhr.jetzt - jetzt) }
        empfaenger = empfaenger.filter { $0.value.wert != nil }
        if spurenLaufen {
            for eintrag in empfaenger.values {
                guard let empfaenger = eintrag.wert, empfaenger.istLebendig else { continue }
                empfaenger.takt(jetzt)
            }
        }
        let faellig = geplant.filter { $0.zeit <= jetzt + 0.001 }.sorted { $0.zeit < $1.zeit }
        geplant.removeAll { $0.zeit <= jetzt + 0.001 }
        let laufend = generation
        for eintrag in faellig where generation == laufend { eintrag.aktion() }
        neuPlanen()
    }
}
