import Foundation
import Testing
@testable import MNPushAbruf

/// The extension's queue and deadline (review findings 1 and 2). No SDK: a job that cannot be cancelled stands in for
/// the uniffi call.
@Suite(.timeLimit(.minutes(1))) struct ReiheTests {
    /// Finding 1: pushes that arrive at the same moment never work on the store at the same time.
    @Test func gleichzeitigePushesLaufenNacheinander() async {
        let reihe = Reihe()
        let protokoll = Protokoll()
        let jobs = await (0..<4).asyncMap { nummer in
            await reihe.anstellen {
                await protokoll.beginne(nummer)
                try? await Task.sleep(for: .milliseconds(30))
                await protokoll.ende(nummer)
                return nummer
            }
        }
        await withTaskGroup(of: Int.self) { gruppe in
            for job in jobs { gruppe.addTask { await job.value } }
        }
        #expect(await reihe.hoechstGleichzeitig == 1)
        #expect(await protokoll.hoechstGleichzeitig == 1)
        #expect(await protokoll.reihenfolge == [0, 1, 2, 3])
    }

    /// Finding 2: the deadline returns in time although the job ignores cancellation and runs much longer. On
    /// 5c57aa43 the task-group helper waited for the job: 3.2 s for a 1 s budget in the review's reproduction.
    @Test func fristHaeltAuchOhneAbbruch() async {
        let tor = Tor()
        // A deadline that waits for the job ends here after 1 s and fails instead of hanging the run.
        let notausgang = Task { try? await Task.sleep(for: .seconds(1)); await tor.oeffnen() }
        defer { notausgang.cancel() }
        let job = Task<Int?, Never> { await tor.warten(); return 7 }
        let start = ContinuousClock.now
        let ergebnis = await mitFrist(.milliseconds(100), job)
        let dauer = ContinuousClock.now - start
        #expect(ergebnis == nil)
        #expect(dauer < .seconds(1), "Frist gehalten: \(dauer)")
        await tor.oeffnen()
        #expect(await job.value == 7, "der Job lief allein weiter")
    }

    @Test func fristGibtEinFruehesErgebnis() async {
        let job = Task<Int?, Never> { 3 }
        #expect(await mitFrist(.seconds(5), job) == 3)
    }

    /// Findings 1 and 2 together: a push after one that missed its deadline waits for it instead of working beside it.
    @Test func einLiegengebliebenerAbrufHaeltDenNaechstenAuf() async {
        let reihe = Reihe()
        let tor = Tor()
        let notausgang = Task { try? await Task.sleep(for: .seconds(1)); await tor.oeffnen() }
        defer { notausgang.cancel() }
        let erster = await reihe.anstellen { () -> Int? in await tor.warten(); return 1 }
        #expect(await mitFrist(.milliseconds(50), erster) == nil)
        let zweiter = await reihe.anstellen { () -> Int? in 2 }
        #expect(await mitFrist(.milliseconds(50), zweiter) == nil, "wartet hinter dem ersten")
        await tor.oeffnen()
        #expect(await zweiter.value == 2)
        #expect(await reihe.hoechstGleichzeitig == 1)
    }

    /// N3 (Re-Review 6e017560): a job whose deadline passed while it waited does not start, so no client is built for
    /// a push that went out already. A job still within its deadline runs.
    @Test func abgelaufeneAbrufeStartenNicht() async {
        let reihe = Reihe()
        let tor = Tor()
        let protokoll = Protokoll()
        let notausgang = Task { try? await Task.sleep(for: .seconds(1)); await tor.oeffnen() }
        defer { notausgang.cancel() }
        let erster = await reihe.anstellen { () -> Int? in await tor.warten(); return 1 }
        let zweiter = await reihe.anstellen(bis: .now + .milliseconds(50)) { () -> Int? in
            await protokoll.beginne(2)
            return 2
        }
        try? await Task.sleep(for: .milliseconds(150))
        await tor.oeffnen()
        #expect(await erster.value == 1)
        #expect(await zweiter.value == nil)
        #expect(await protokoll.reihenfolge.isEmpty, "der abgelaufene Abruf begann nie")
        let dritter = await reihe.anstellen(bis: .now + .seconds(5)) { () -> Int? in 3 }
        #expect(await dritter.value == 3)
    }

    /// Every client holds the lock under its own name, so a change of client raises the lock's generation.
    @Test func jederClientHaeltUnterEigenemNamen() {
        let eins = VerschluesselterAbruf.erweiterungHalter(), zwei = VerschluesselterAbruf.erweiterungHalter()
        #expect(eins != zwei)
        #expect(eins.hasPrefix("nse-") && eins != VerschluesselterAbruf.appHalter)
    }
}

private actor Protokoll {
    private var laufend = 0
    private(set) var hoechstGleichzeitig = 0
    private(set) var reihenfolge: [Int] = []

    func beginne(_ nummer: Int) {
        laufend += 1
        hoechstGleichzeitig = max(hoechstGleichzeitig, laufend)
        reihenfolge.append(nummer)
    }

    func ende(_ nummer: Int) { laufend -= 1 }
}

/// Blocks until opened and ignores cancellation, like an uniffi future without a cancellation handler.
private actor Tor {
    private var offen = false
    private var wartende: [CheckedContinuation<Void, Never>] = []

    func warten() async {
        if offen { return }
        await withCheckedContinuation { wartende.append($0) }
    }

    func oeffnen() {
        offen = true
        wartende.forEach { $0.resume() }
        wartende = []
    }
}

private extension Sequence where Element: Sendable {
    func asyncMap<T>(_ wandel: (Element) async -> T) async -> [T] {
        var ergebnis: [T] = []
        for element in self { ergebnis.append(await wandel(element)) }
        return ergebnis
    }
}
