import Testing
@testable import MNIntents

@Suite struct SiriSpendeWacheTests {
    @Test func ohneBerechtigungImmerNoOp() {
        #expect(SiriSpendeWache.urteil(schalterAn: true, berechtigung: false) == .ohneBerechtigung)
        #expect(SiriSpendeWache.urteil(schalterAn: false, berechtigung: false) == .ohneBerechtigung)
    }

    @Test func signiertVerhaeltSichWieBisher() {
        #expect(SiriSpendeWache.urteil(schalterAn: true, berechtigung: true) == .spenden)
        #expect(SiriSpendeWache.urteil(schalterAn: false, berechtigung: true) == .schalterAus)
    }

    @Test func logzeileEnthaeltKeinenInhalt() {
        #expect(!SiriSpendeWache.logZeile.contains("Nachricht"))
        #expect(!SiriSpendeWache.logZeile.contains("raum"))
    }
}
