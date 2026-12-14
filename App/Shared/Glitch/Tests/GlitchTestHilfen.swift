import Foundation
import XCTest
import MNTestSupport

/// Clock driven by the test.
final class TestUhr: GlitchUhr {
    private(set) var jetzt = 1000.0
    private var ziel: Double?
    private var aktion: (@MainActor () -> Void)?
    private(set) var aufrufe = 0

    var hatWeckung: Bool { ziel != nil }

    func wecken(um zeit: Double, _ aktion: @escaping @MainActor () -> Void) {
        ziel = zeit
        self.aktion = aktion
    }

    func nichtWecken() {
        ziel = nil
        aktion = nil
    }

    func vorspulen(_ sekunden: Double) {
        let ende = jetzt + sekunden
        while let naechste = ziel, naechste <= ende {
            jetzt = max(jetzt, naechste)
            let auszufuehren = aktion
            ziel = nil
            aktion = nil
            aufrufe += 1
            auszufuehren?()
        }
        jetzt = ende
    }
}

/// Fixed sequence of random numbers, repeated.
nonisolated final class TestZufall: GlitchZufall {
    private let werte: [Double]
    private var index = 0

    init(_ werte: [Double]) { self.werte = werte }

    func naechste() -> Double {
        defer { index += 1 }
        return werte[index % werte.count]
    }
}

final class TestSystemBewegung: GlitchSystemBewegung {
    var istReduziert = false
    private var geaendert: (@MainActor () -> Void)?

    func beobachten(_ geaendert: @escaping @MainActor () -> Void) { self.geaendert = geaendert }

    func umschalten(_ wert: Bool) {
        istReduziert = wert
        geaendert?()
    }
}

final class TestEmpfaenger: GlitchTaktEmpfaenger {
    var spuren: [GlitchSpur]
    var istLebendig = true
    private(set) var takte: [Double] = []

    init(_ spuren: [GlitchSpur]) { self.spuren = spuren }

    func takt(_ zeit: Double) { takte.append(zeit) }
}

func testSpeicher(_ zweck: String = "glitch") -> UserDefaults {
    Testsuite.defaults(zweck)
}

func testSystem(uhr: TestUhr = TestUhr(), zufall: GlitchZufall = TestZufall([0]), bewegung: TestSystemBewegung = TestSystemBewegung(),
                selbstRiss: Bool = false, staerke: GlitchStaerkeStand? = nil) -> (GlitchSystem, RuhigeDarstellung) {
    let ruhig = RuhigeDarstellung(speicher: testSpeicher(), system: bewegung)
    let stand = staerke ?? GlitchStaerkeStand(speicher: testSpeicher())
    return (GlitchSystem(ruhig: ruhig, uhr: uhr, zufall: zufall, selbstRiss: selbstRiss, staerke: stand), ruhig)
}

/// Events of a window that counts as active; the window's part of the gate has tests of its own.
extension GlitchSystem {
    @discardableResult func ausloesen(_ ereignis: Ereignis) -> Bool { ausloesen(ereignis, fensterLebendig: true) }
    func chatGewechselt() { chatGewechselt(fensterLebendig: true) }
    func gesendet() -> (ankunft: Bool, jitter: Bool) { gesendet(fensterLebendig: true) }
}

/// Output of the prototype's `rng(3917)`, computed with the JavaScript source.
enum GlitchTestReferenz {
    static let erster = 0.6185868042521179
    static let zweiter = 0.1551166889257729
}
