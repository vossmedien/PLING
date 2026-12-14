import Foundation
import Testing
@testable import MNWeb

@MainActor
@Suite struct WebKontenWeckenTests {
    let a = UUID(), b = UUID(), c = UUID()

    /// What happened in order: "wecke <n>" or "ruhe".
    private func ablauf(gewaehlt: UUID?) async -> [String] {
        var log: [String] = []
        let name = [a: "a", b: "b", c: "c"]
        await WebKontenWecken.wecken([a, b, c], gewaehlt: gewaehlt, warteAufRuhe: { log.append("ruhe") },
                                     wecke: { log.append("wecke \(name[$0]!)") })
        return log
    }

    @Test func gewaehltesKontoWachtSofortDieAnderenNacheinanderNachRuhe() async {
        #expect(await ablauf(gewaehlt: b) == ["wecke b", "ruhe", "wecke a", "ruhe", "wecke c"])
    }

    @Test func ohneGewaehltesKontoWartetJedesAufRuhe() async {
        #expect(await ablauf(gewaehlt: nil) == ["ruhe", "wecke a", "ruhe", "wecke b", "ruhe", "wecke c"])
    }

    @Test func keinKontoWirdZweimalGeweckt() {
        let plan = WebKontenWecken.reihenfolge([a, b, c], gewaehlt: c)
        #expect(plan.sofort == [c])
        #expect(plan.gestaffelt == [a, b])
    }

    @Test func abbruchWecktNichtsMehr() async {
        var geweckt: [UUID] = []
        let aufgabe = Task { @MainActor in
            await WebKontenWecken.wecken([a, b], gewaehlt: nil, warteAufRuhe: { withUnsafeCurrentTask { $0?.cancel() } },
                                         wecke: { geweckt.append($0) })
        }
        await aufgabe.value
        #expect(geweckt.isEmpty)
    }
}
