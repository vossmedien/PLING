import Foundation
import Testing
@testable import MNCore

/// The one rule that decides when a web account and a bridge login are the same service tile.
@Suite struct DienstPaarungTests {
    private func nativ(_ login: String, _ netzwerk: String = "instagram", name: String? = nil,
                       verknuepft: String? = nil) -> DienstKonto {
        DienstKonto(seite: .nativ, netzwerk: netzwerk, kennung: login, name: name, verknuepft: verknuepft)
    }

    private func web(_ id: String, _ netzwerk: String = "instagram", name: String? = nil,
                     verknuepft: String? = nil) -> DienstKonto {
        DienstKonto(seite: .web, netzwerk: netzwerk, kennung: id, name: name, verknuepft: verknuepft)
    }

    @Test func oneNativeAndOneWebBecomeOneTile() {
        let kacheln = DienstPaarungRegel.kacheln([nativ("login-1"), web("konto-1")], eindeutig: { _ in true })
        #expect(kacheln.count == 1)
        #expect(kacheln[0].hatBeideSeiten)
        #expect(kacheln[0].nativ?.kennung == "login-1")
        #expect(kacheln[0].web?.kennung == "konto-1")
    }

    @Test func oneNativeAndOneWebStayApartWhileTheLoginListIsUnknown() {
        // A login without chats is not in the input: one visible login may be one of two.
        let kacheln = DienstPaarungRegel.kacheln([nativ("login-1"), web("konto-1")], eindeutig: { _ in false })
        #expect(kacheln.count == 2)
    }

    @Test func differentServicesNeverPair() {
        let kacheln = DienstPaarungRegel.kacheln([nativ("login-1", "instagram"), web("konto-1", "slack")])
        #expect(kacheln.count == 2)
        #expect(kacheln.allSatisfy { !$0.hatBeideSeiten })
    }

    @Test func secondAccountKeepsItsOwnTileWhenTheNameDiffers() {
        let kacheln = DienstPaarungRegel.kacheln([
            nativ("arbeit", name: "Arbeit"),
            nativ("privat", name: "Privat"),
            web("web-arbeit", name: "Arbeit"),
        ])
        #expect(kacheln.count == 2)
        let arbeit = kacheln.first { $0.nativ?.kennung == "arbeit" }
        #expect(arbeit?.web?.kennung == "web-arbeit")
        let privat = kacheln.first { $0.nativ?.kennung == "privat" }
        #expect(privat?.web == nil)
    }

    @Test func matchingNamesPairWhenSeveralAccountsExist() {
        let kacheln = DienstPaarungRegel.kacheln([
            nativ("login-a", name: "vossmedien"),
            nativ("login-b", name: "verein"),
            web("konto-a", name: "vossmedien"),
            web("konto-b", name: "verein"),
        ])
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "login-a" }?.web?.kennung == "konto-a")
        #expect(kacheln.first { $0.nativ?.kennung == "login-b" }?.web?.kennung == "konto-b")
    }

    @Test func explicitLinkPairsDifferentNames() {
        let kacheln = DienstPaarungRegel.kacheln([
            nativ("login-a", name: "Privat", verknuepft: "paar-1"),
            nativ("login-b", name: "Arbeit"),
            web("konto-x", name: "Ganz anders", verknuepft: "paar-1"),
        ])
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "login-a" }?.web?.kennung == "konto-x")
        #expect(kacheln.first { $0.nativ?.kennung == "login-b" }?.web == nil)
    }

    @Test func webAccountWithoutNativeStaysItsOwnTile() {
        let kacheln = DienstPaarungRegel.kacheln([web("konto-1", "teams")])
        #expect(kacheln.count == 1)
        #expect(kacheln[0].nativ == nil)
        #expect(kacheln[0].web?.kennung == "konto-1")
    }

    @Test func oneWebAccountPairsWithTheOnlyNamedNativeAmongALegacyEntry() {
        let kacheln = DienstPaarungRegel.kacheln([
            nativ("login-1", name: "vossmedien"),
            nativ("", name: nil),
            web("konto-1"),
        ], eindeutig: { _ in true })
        #expect(kacheln.count == 2)
        #expect(kacheln.first { $0.nativ?.kennung == "login-1" }?.web?.kennung == "konto-1")
        #expect(kacheln.first { $0.nativ?.kennung == "" }?.web == nil)
    }

    @Test func oneWebAccountIsNotGuessedAmongTwoNamedNatives() {
        let kacheln = DienstPaarungRegel.kacheln([
            nativ("login-a", name: "Arbeit"),
            nativ("login-b", name: "Privat"),
            web("konto-1", name: "Ganz anders"),
        ])
        #expect(kacheln.count == 3)
        #expect(kacheln.allSatisfy { !$0.hatBeideSeiten })
    }

    @Test func orderFollowsFirstAppearance() {
        let kacheln = DienstPaarungRegel.kacheln([
            web("konto-teams", "teams"),
            nativ("login-1"),
            web("konto-1"),
            nativ("login-slack", "slack"),
        ], eindeutig: { _ in true })
        #expect(kacheln.map(\.netzwerk) == ["teams", "instagram", "slack"])
    }

    @Test func nameKeyIgnoresCaseSpacesMailDomainAndShortening() {
        #expect(DienstPaarungRegel.kontenSchluessel("  Privat ") == "privat")
        #expect(DienstPaarungRegel.kontenSchluessel("max@example.com") == "max")
        #expect(DienstPaarungRegel.kontenSchluessel("vossmedien.slack.com") == "vossmedien")
        #expect(DienstPaarungRegel.kontenSchluessel("+49 170 1234567") == "4567")
        #expect(DienstPaarungRegel.kontenSchluessel("…4567") == "4567")
        #expect(DienstPaarungRegel.kontenSchluessel("+49 170 1234567")
                == DienstPaarungRegel.kontenSchluessel("…4567"))
        #expect(DienstPaarungRegel.kontenSchluessel(nil) == "")
        #expect(DienstPaarungRegel.kontenSchluessel("!!!") == "")
    }

    @Test func settingKeyNamesTheLoginWhenThereIsOne() {
        #expect(DienstPaarungRegel.einstellungsSchluessel(netzwerk: "instagram") == "instagram")
        #expect(DienstPaarungRegel.einstellungsSchluessel(netzwerk: "instagram", kennung: "login-1")
                == "instagram/login-1")
    }
}
