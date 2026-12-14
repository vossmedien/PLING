import Foundation
import Testing
@testable import MNMatrix

@Suite struct SprachwelleTests {
    @Test func hundertWerteZwischenNullUndEins() {
        let samples = (0 ..< 44_100).map { Float($0) / 44_100 * sin(Float($0) / 20) }
        let welle = Sprachwelle.eimer(samples)
        #expect(welle.count == 100)
        #expect(welle.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(welle.max() == 1)
        #expect(welle[10] < welle[90])
    }

    @Test func kurzeAufnahmeBleibtBeiHundertWerten() {
        #expect(Sprachwelle.eimer([0.5, -0.25, 0.1]).count == 100)
    }

    @Test func stilleBleibtFlach() {
        let welle = Sprachwelle.eimer([Float](repeating: 0, count: 1000))
        #expect(welle.count == 100)
        #expect(welle.allSatisfy { $0 == 0 })
    }

    @Test func leereAufnahmeGibtKeineWelle() {
        #expect(Sprachwelle.eimer([]).isEmpty)
        #expect(Sprachwelle.berechne(url: URL(fileURLWithPath: "/nicht/vorhanden.m4a")).isEmpty)
    }
}
